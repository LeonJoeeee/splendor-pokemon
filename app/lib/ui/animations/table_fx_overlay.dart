// Non-blocking 60fps/144Hz tabletop animation overlay for Splendor: Pokémon.
//
// Full tabletop animation suite:
// - High-arc comet-trail Pokéball flights (Take 1-3 / Take 2 twin symmetric arcs /
//   Discard / Buy payment / Reserve Master Ball) with exact per-color token anchors,
//   launch/landing shockwave rings, and +1/+2 gain popups.
// - Pokémon Catch starburst ring + 24% card-lift showcase beat + flight + VP & permanent
//   discount popups.
// - Classic Pokémon alternating-flash Evolution burst (12-ray double ring).
// - Deck-slide + 3D Y-axis card-flip refill reveal.
// - Per-seat deduplicated Pokémon RPG Opponent Action Callout bubbles.
// - Non-blocking "Your Turn" retro ribbon + Final Round shockwave + Victory confetti.
//
// Guarantees:
// - Strictly IgnorePointer(ignoring: true): NEVER blocks touch input.
// - Every AnimationController disposes cleanly on completion, clearAll(), and dispose().
// - Governed by the user's explicit in-app switches (`TableFxPrefs.animationsEnabled` and
//   `TableFxPrefs.fancyEffectsEnabled`) with `AnimationBehavior.preserve`, so OS-level
//   window-transition "Remove animations" (e.g. Android/HyperOS tablets) never silently
//   kills tabletop gameplay feedback when the player wants in-game animations on.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../engine/engine.dart';
import '../layout_metrics.dart';
import '../theme.dart';
import '../widgets/pixel_frame.dart';
import '../widgets/pokeball_widget.dart';
import '../widgets/pokemon_sprite.dart';
import 'table_fx_events.dart';

/// Persisted user preference for tabletop FX animations.
class TableFxPrefs {
  TableFxPrefs._();

  static const String _kPrefAnimations = 'pref_table_animations';
  static const String _kPrefFancyEffects = 'pref_table_fancy_effects';
  static final ValueNotifier<bool> animationsEnabled = ValueNotifier<bool>(true);
  static final ValueNotifier<bool> fancyEffectsEnabled =
      ValueNotifier<bool>(true);
  static bool _loaded = false;

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      animationsEnabled.value = prefs.getBool(_kPrefAnimations) ?? true;
      fancyEffectsEnabled.value = prefs.getBool(_kPrefFancyEffects) ?? true;
    } catch (_) {
      animationsEnabled.value = true;
      fancyEffectsEnabled.value = true;
    }
  }

  static Future<void> setEnabled(bool value) async {
    animationsEnabled.value = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kPrefAnimations, value);
    } catch (_) {}
  }

  static Future<void> setFancyEnabled(bool value) async {
    fancyEffectsEnabled.value = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kPrefFancyEffects, value);
    } catch (_) {}
  }

  /// Resets the loaded flag for isolated preference persistence tests.
  static void resetForTest() {
    _loaded = false;
  }
}

/// Maps semantic tabletop anchor IDs to GlobalKeys for accurate screen-space FX trajectories.
/// Caches resolved coordinates per overlay size so anchors that swap out on phase transitions
/// (e.g. `_SupplyBallTray` -> `_DiscardStrip` on an 11-token take) still launch from exact spots.
class TableAnchorRegistry {
  final Map<String, GlobalKey> _keys = {};
  final Map<String, Offset> _lastKnown = {};
  Size? _lastOverlaySize;

  GlobalKey keyFor(String anchorId) =>
      _keys.putIfAbsent(anchorId, () => GlobalKey(debugLabel: 'fx_$anchorId'));

  /// Snapshots currently mounted anchor positions right before a state transition
  /// can swap out transient subtrees (like the supply ball tray).
  void captureSnapshot(RenderBox overlayBox) {
    if (_lastOverlaySize != overlayBox.size) {
      _lastKnown.clear();
      _lastOverlaySize = overlayBox.size;
    }
    for (final entry in _keys.entries) {
      final ctx = entry.value.currentContext;
      if (ctx == null) continue;
      final ro = ctx.findRenderObject();
      if (ro is! RenderBox || !ro.hasSize || !ro.attached) continue;
      final globalCenter = ro.localToGlobal(ro.size.center(Offset.zero));
      _lastKnown[entry.key] = overlayBox.globalToLocal(globalCenter);
    }
  }

  Offset? centerIn(RenderBox overlayBox, String anchorId) {
    if (_lastOverlaySize != overlayBox.size) {
      _lastKnown.clear();
      _lastOverlaySize = overlayBox.size;
    }
    final ctx = _keys[anchorId]?.currentContext;
    if (ctx != null) {
      final ro = ctx.findRenderObject();
      if (ro is RenderBox && ro.hasSize && ro.attached) {
        final globalCenter = ro.localToGlobal(ro.size.center(Offset.zero));
        final local = overlayBox.globalToLocal(globalCenter);
        _lastKnown[anchorId] = local;
        return local;
      }
    }
    return _lastKnown[anchorId];
  }
}

/// Controller connecting `GameScreen` state transitions to `TableFxOverlay`.
class TableFxController {
  void Function(List<TableFxEvent> events, int? viewerIndex)? _onEmit;
  VoidCallback? _onClear;
  VoidCallback? _onCaptureAnchors;

  int activeCountForTest = 0;

  void captureAnchors() {
    _onCaptureAnchors?.call();
  }

  void emit(List<TableFxEvent> events, {required int? viewerIndex}) {
    if (events.isEmpty) return;
    _onEmit?.call(events, viewerIndex);
  }

  void clearAll() {
    _onClear?.call();
  }
}

/// Smooth deck-slide + 3D Y-axis card-flip reveal when a new Pokémon refills a board slot.
class CardRefillReveal extends StatefulWidget {
  final String cardKeyId;
  final bool enabled;
  final Widget child;

  const CardRefillReveal({
    super.key,
    required this.cardKeyId,
    required this.enabled,
    required this.child,
  });

  @override
  State<CardRefillReveal> createState() => _CardRefillRevealState();
}

class _CardRefillRevealState extends State<CardRefillReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  String _lastId = '';

  @override
  void initState() {
    super.initState();
    _lastId = widget.cardKeyId;
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 560),
      value: 1.0,
      animationBehavior: AnimationBehavior.preserve,
    );
  }

  @override
  void didUpdateWidget(covariant CardRefillReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && _ctrl.isAnimating) {
      _ctrl.value = 1.0;
    }
    if (widget.cardKeyId != _lastId) {
      _lastId = widget.cardKeyId;
      if (widget.enabled && widget.cardKeyId.isNotEmpty) {
        _ctrl.forward(from: 0.0);
      } else {
        _ctrl.value = 1.0;
      }
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      child: widget.child,
      builder: (context, child) {
        if (_ctrl.value >= 0.999) return child!;
        final raw = _ctrl.value.clamp(0.0, 1.0);
        final t = Curves.easeOutBack.transform(raw);
        final slideT = Curves.easeOutCubic.transform(raw);
        final angle = (1.0 - t) * (math.pi * 0.44);
        final slideX = (1.0 - slideT) * -22.0;
        return Transform(
          alignment: Alignment.center,
          transformHitTests: false,
          transform: Matrix4.identity()
            ..setEntry(3, 2, 0.0016)
            ..translateByDouble(slideX, 0.0, 0.0, 1.0)
            ..rotateY(angle),
          child: Opacity(
            opacity: raw.clamp(0.18, 1.0),
            child: child,
          ),
        );
      },
    );
  }
}

class _ActiveFxItem {
  final int id;
  final String? slotTag;
  final AnimationController controller;
  final Widget Function(BuildContext context, double t, Size overlaySize)
      builder;

  _ActiveFxItem({
    required this.id,
    this.slotTag,
    required this.controller,
    required this.builder,
  });
}

/// Full-bleed non-blocking overlay rendering flying cards, high-arc comet Pokéballs,
/// catch/landing shockwaves, classic evolution bursts, RPG opponent callouts, and banners.
class TableFxOverlay extends StatefulWidget {
  final TableFxController controller;
  final TableAnchorRegistry anchors;

  const TableFxOverlay({
    super.key,
    required this.controller,
    required this.anchors,
  });

  @override
  State<TableFxOverlay> createState() => _TableFxOverlayState();
}

class _TableFxOverlayState extends State<TableFxOverlay>
    with TickerProviderStateMixin {
  static const int _maxConcurrentFx = 26;

  final GlobalKey _overlayKey = GlobalKey();
  final List<_ActiveFxItem> _items = [];
  final List<AnimationController> _retiring = [];
  bool _retireScheduled = false;
  int _nextId = 1;

  @override
  void initState() {
    super.initState();
    _attachController(widget.controller);
  }

  @override
  void didUpdateWidget(covariant TableFxOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _detachController(oldWidget.controller);
      _attachController(widget.controller);
    }
  }

  void _attachController(TableFxController ctrl) {
    ctrl._onEmit = _handleEvents;
    ctrl._onClear = _clearAll;
    ctrl._onCaptureAnchors = _captureAnchorsNow;
  }

  void _detachController(TableFxController ctrl) {
    if (ctrl._onEmit == _handleEvents) ctrl._onEmit = null;
    if (ctrl._onClear == _clearAll) ctrl._onClear = null;
    if (ctrl._onCaptureAnchors == _captureAnchorsNow) {
      ctrl._onCaptureAnchors = null;
    }
  }

  void _retireController(AnimationController ctrl) {
    ctrl.stop(canceled: true);
    if (!mounted) {
      ctrl.dispose();
      return;
    }
    _retiring.add(ctrl);
    if (!_retireScheduled) {
      _retireScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _retireScheduled = false;
        _drainRetiring();
      });
    }
  }

  void _drainRetiring() {
    if (_retiring.isEmpty) return;
    final batch = List<AnimationController>.of(_retiring);
    _retiring.clear();
    for (final c in batch) {
      c.dispose();
    }
  }

  void _captureAnchorsNow() {
    final ro = _overlayKey.currentContext?.findRenderObject();
    if (ro is RenderBox && ro.hasSize && ro.attached) {
      widget.anchors.captureSnapshot(ro);
    }
  }

  void _clearAll() {
    final removed = List<_ActiveFxItem>.of(_items);
    _items.clear();
    widget.controller.activeCountForTest = 0;
    for (final item in removed) {
      _retireController(item.controller);
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _detachController(widget.controller);
    for (final item in _items) {
      item.controller.dispose();
    }
    _items.clear();
    _drainRetiring();
    widget.controller.activeCountForTest = 0;
    super.dispose();
  }

  void _spawn({
    required Duration duration,
    String? slotTag,
    required Widget Function(BuildContext context, double t, Size overlaySize)
        builder,
  }) {
    if (!mounted) return;
    if (slotTag != null) {
      for (var i = _items.length - 1; i >= 0; i--) {
        if (_items[i].slotTag == slotTag) {
          final replaced = _items.removeAt(i);
          _retireController(replaced.controller);
        }
      }
    }
    while (_items.length >= _maxConcurrentFx) {
      final oldest = _items.removeAt(0);
      _retireController(oldest.controller);
    }
    final id = _nextId++;
    final ctrl = AnimationController(
      vsync: this,
      duration: duration,
      animationBehavior: AnimationBehavior.preserve,
    );
    final item = _ActiveFxItem(
      id: id,
      slotTag: slotTag,
      controller: ctrl,
      builder: builder,
    );
    _items.add(item);
    widget.controller.activeCountForTest = _items.length;

    ctrl.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        final idx = _items.indexWhere((e) => e.id == id);
        if (idx >= 0) {
          _items.removeAt(idx);
        }
        _retireController(ctrl);
        widget.controller.activeCountForTest = _items.length;
        if (mounted) setState(() {});
      }
    });
    setState(() {});
    ctrl.forward();
  }

  Offset _resolveOrFallback(
    RenderBox? box,
    String anchorId,
    Offset fallbackFrac,
    Size size,
  ) {
    if (box != null) {
      final found = widget.anchors.centerIn(box, anchorId);
      if (found != null) return found;
    }
    return Offset(size.width * fallbackFrac.dx, size.height * fallbackFrac.dy);
  }

  Offset _playerCenter(
    RenderBox? box,
    int playerIndex,
    int? viewerIndex,
    Size size,
  ) {
    final fallback = (viewerIndex != null && playerIndex == viewerIndex)
        ? const Offset(0.50, 0.92)
        : const Offset(0.50, 0.08);
    return _resolveOrFallback(box, 'player_$playerIndex', fallback, size);
  }

  /// Resolves the exact per-color token slot inside the local viewer's dock when
  /// available, falling back to the player's HUD card for opponents.
  Offset _playerTokenCenter(
    RenderBox? box,
    int playerIndex,
    int? viewerIndex,
    PayableToken token,
    Size size,
  ) {
    if (viewerIndex != null && playerIndex == viewerIndex && box != null) {
      final exact = widget.anchors.centerIn(box, 'my_token_${token.key}');
      if (exact != null) return exact;
    }
    return _playerCenter(box, playerIndex, viewerIndex, size);
  }

  Offset _playerReserveCenter(
    RenderBox? box,
    int playerIndex,
    int? viewerIndex,
    Size size, {
    String? cardId,
  }) {
    if (viewerIndex != null && playerIndex == viewerIndex && box != null) {
      if (cardId != null) {
        final exactCard =
            widget.anchors.centerIn(box, 'my_reserved_card_$cardId');
        if (exactCard != null) return exactCard;
      }
      final tray = widget.anchors.centerIn(box, 'my_reserved_tray');
      if (tray != null) return tray;
    }
    return _playerCenter(box, playerIndex, viewerIndex, size);
  }

  Offset _bankCenter(RenderBox? box, PayableToken token, Size size) {
    if (box != null) {
      final exact = widget.anchors.centerIn(box, 'bank_${token.key}');
      if (exact != null) return exact;
      final tray = widget.anchors.centerIn(box, 'bank_tray');
      if (tray != null) return tray;
    }
    return Offset(size.width * 0.50, size.height * 0.80);
  }

  bool _isOpponent(int actorIndex, int? viewerIndex) =>
      viewerIndex != null && actorIndex != viewerIndex;

  bool _isViewer(int actorIndex, int? viewerIndex) =>
      viewerIndex != null && actorIndex == viewerIndex;

  String _actorLabel(String rawName, int actorIndex) =>
      rawName.isNotEmpty ? rawName : '玩家${actorIndex + 1}';

  void _handleEvents(List<TableFxEvent> events, int? viewerIndex) {
    if (!mounted) return;
    if (!TableFxPrefs.animationsEnabled.value) return;

    final ro = _overlayKey.currentContext?.findRenderObject();
    final box = (ro is RenderBox && ro.hasSize && ro.attached) ? ro : null;
    final size = box?.size ?? MediaQuery.sizeOf(context);
    if (box != null) {
      widget.anchors.captureSnapshot(box);
    }
    final hasFinalRound = events.any((e) => e is FinalRoundFx);

    for (final ev in events) {
      switch (ev) {
        case BuyCardFx():
          final start = ev.boardSlot != null
              ? _resolveOrFallback(
                  box, ev.boardSlot!.anchorId, const Offset(0.5, 0.45), size)
              : _playerReserveCenter(
                  box,
                  ev.actorIndex,
                  viewerIndex,
                  size,
                  cardId: ev.card.id,
                );
          final end = _playerCenter(box, ev.actorIndex, viewerIndex, size);
          final isSpecial = ev.card.kind == CardKind.rare ||
              ev.card.kind == CardKind.legendary;

          // 1. Poké Ball Catch starburst right at the captured card slot!
          _spawnRingBurst(
            origin: start,
            color: isSpecial ? AppPalette.legendaryAccent : AppPalette.gold,
            secondaryColor:
                isSpecial ? AppPalette.gold : AppPalette.emerald,
            maxRadius: isSpecial ? 76.0 : 56.0,
            withRays: true,
          );

          // 2. Showcase lift & arc flight of captured card.
          _spawnFlyingCard(
            start: start,
            end: end,
            card: ev.card,
            glowColor:
                isSpecial ? AppPalette.legendaryAccent : AppPalette.gold,
            duration: const Duration(milliseconds: 900),
          );

          // 3. Classic Poké Ball wobble-lock + 3 golden stars painted ABOVE the flying card
          //    (gated by user's Fancy Effects preference so minimalist mode stays sleek!).
          if (_isViewer(ev.actorIndex, viewerIndex) &&
              TableFxPrefs.fancyEffectsEnabled.value) {
            final catchBall = isSpecial ||
                    ev.paidTokens.contains(PayableToken.master)
                ? PayableToken.master
                : PayableToken.fromBallColor(ev.card.bonus);
            _spawnClassicCatchSnap(
              origin: start,
              ballToken: catchBall,
              isSpecial: isSpecial,
            );
          }

          // 3. Score + Permanent Discount popups.
          if (ev.pointsGained > 0) {
            _spawnPopup(
              origin: Offset(
                end.dx,
                (end.dy - 26).clamp(48.0, size.height - 68),
              ),
              text: '+${ev.pointsGained} 分',
              color: AppPalette.gold,
            );
          }
          if (_isViewer(ev.actorIndex, viewerIndex)) {
            final bonusVis = visualOfColor(ev.card.bonus);
            _spawnPopup(
              origin: Offset(
                (end.dx + (ev.pointsGained > 0 ? 54 : 0))
                    .clamp(64.0, size.width - 64.0),
                (end.dy - 46).clamp(48.0, size.height - 76),
              ),
              text: '+${ev.card.bonusAmount} ${bonusVis.shortZh}折扣',
              color: bonusVis.light,
            );
          }

          if (_isOpponent(ev.actorIndex, viewerIndex)) {
            _spawnOpponentCallout(
              actorIndex: ev.actorIndex,
              anchor: end,
              accent: AppPalette.gold,
              actorName: _actorLabel(ev.actorName, ev.actorIndex),
              verb: '捕捉 ${ev.card.nameZh}',
              badgeText: ev.pointsGained > 0 ? '+${ev.pointsGained}分' : null,
              spriteCard: ev.card,
            );
          }

          // 4. Paid balls fly back from exact per-color token slots to the supply bank (up to handLimit=10)!
          final masters =
              ev.paidTokens.where((t) => t == PayableToken.master);
          final colored =
              ev.paidTokens.where((t) => t != PayableToken.master);
          final payList = [...masters, ...colored].take(handLimit).toList();
          for (var i = 0; i < payList.length; i++) {
            final tok = payList[i];
            final src = _playerTokenCenter(
              box,
              ev.actorIndex,
              viewerIndex,
              tok,
              size,
            );
            final bankDst = _bankCenter(box, tok, size);
            _spawnFlyingBall(
              start: src,
              end: bankDst,
              token: tok,
              delayFrac: i * 0.08,
              highArc: _isViewer(ev.actorIndex, viewerIndex),
              arcSide: i.isEven ? 1.0 : -1.0,
              showLandingRing: true,
            );
          }

        case ReserveCardFx():
          final start = ev.boardSlot != null
              ? _resolveOrFallback(
                  box, ev.boardSlot!.anchorId, const Offset(0.5, 0.45), size)
              : _resolveOrFallback(
                  box,
                  'deck_${ev.blindDeckStage ?? 1}',
                  const Offset(0.10, 0.48),
                  size,
                );
          final cardEnd =
              _playerReserveCenter(box, ev.actorIndex, viewerIndex, size);
          final playerEnd =
              _playerCenter(box, ev.actorIndex, viewerIndex, size);
          _spawnRingBurst(
            origin: start,
            color: AppPalette.legendaryAccent,
            maxRadius: 48.0,
          );
          _spawnFlyingCard(
            start: start,
            end: cardEnd,
            card: ev.card,
            glowColor: visualOfToken(PayableToken.master).primary,
            duration: const Duration(milliseconds: 840),
          );
          if (ev.gotMasterBall) {
            final mStart = _bankCenter(box, PayableToken.master, size);
            final mEnd = _playerTokenCenter(
              box,
              ev.actorIndex,
              viewerIndex,
              PayableToken.master,
              size,
            );
            _spawnRingBurst(
              origin: mStart,
              color: AppPalette.legendaryAccent,
              maxRadius: 40.0,
            );
            _spawnFlyingBall(
              start: mStart,
              end: mEnd,
              token: PayableToken.master,
              delayFrac: 0.12,
              highArc: _isViewer(ev.actorIndex, viewerIndex),
              arcSide: -1.0,
              showLandingRing: true,
            );
            if (_isViewer(ev.actorIndex, viewerIndex)) {
              _spawnPopup(
                origin: Offset(
                  mEnd.dx,
                  (mEnd.dy - 34).clamp(48.0, size.height - 64),
                ),
                text: '+1 大师球',
                color: AppPalette.legendaryAccent,
              );
            }
          }
          if (_isOpponent(ev.actorIndex, viewerIndex)) {
            _spawnOpponentCallout(
              actorIndex: ev.actorIndex,
              anchor: playerEnd,
              accent: AppPalette.legendaryAccent,
              actorName: _actorLabel(ev.actorName, ev.actorIndex),
              verb: ev.card != null
                  ? '预订 ${ev.card!.nameZh}'
                  : '盲订第${ev.blindDeckStage ?? 1}阶',
              spriteCard: ev.card,
              tokens: ev.gotMasterBall ? const [PayableToken.master] : const [],
            );
          }

        case EvolveCardFx():
          final origin = ev.boardSlot != null
              ? _resolveOrFallback(
                  box, ev.boardSlot!.anchorId, const Offset(0.5, 0.40), size)
              : _playerReserveCenter(box, ev.actorIndex, viewerIndex, size);
          final dest = _playerCenter(box, ev.actorIndex, viewerIndex, size);
          final showTheater = _isViewer(ev.actorIndex, viewerIndex) &&
              TableFxPrefs.fancyEffectsEnabled.value;
          if (showTheater) {
            _spawnClassicEvolutionTheater(
              fromCard: ev.fromCard,
              toCard: ev.toCard,
              vpGain: ev.vpGain,
            );
          } else {
            _spawnEvolutionBurst(
              origin: origin,
              fromCard: ev.fromCard,
              toCard: ev.toCard,
            );
          }
          _spawnFlyingCard(
            start: origin,
            end: dest,
            card: ev.toCard,
            glowColor: AppPalette.cyanEvo,
            duration: const Duration(milliseconds: 960),
          );
          if (!showTheater) {
            _spawnPopup(
              origin: Offset(
                origin.dx,
                (origin.dy - 30).clamp(56.0, size.height - 64),
              ),
              text: ev.vpGain > 0 ? '进化! +${ev.vpGain}分' : '免费进化!',
              color: AppPalette.cyanEvo,
            );
          }
          if (_isOpponent(ev.actorIndex, viewerIndex)) {
            _spawnOpponentCallout(
              actorIndex: ev.actorIndex,
              anchor: dest,
              accent: AppPalette.cyanEvo,
              actorName: _actorLabel(ev.actorName, ev.actorIndex),
              verb: '进化→${ev.toCard.nameZh}',
              badgeText: ev.vpGain > 0 ? '+${ev.vpGain}分' : '免费',
              spriteCard: ev.toCard,
            );
          }

        case TakeTokensFx():
          final list = ev.tokens.take(4).toList();
          final viewerActed = _isViewer(ev.actorIndex, viewerIndex);
          final sameColorTwo = list.length == 2 && list[0] == list[1];
          // Count per color for clean viewer +1 / +2 popups without stacking.
          final counts = <PayableToken, int>{};
          for (final t in list) {
            counts[t] = (counts[t] ?? 0) + 1;
          }

          for (var i = 0; i < list.length; i++) {
            final tok = list[i];
            final start = _bankCenter(box, tok, size);
            final dest = _playerTokenCenter(
              box,
              ev.actorIndex,
              viewerIndex,
              tok,
              size,
            );
            // Launch burst on the supply ball.
            if (!sameColorTwo || i == 0) {
              _spawnRingBurst(
                origin: start,
                color: visualOfToken(tok).light,
                maxRadius: 34.0,
              );
            }
            final arcSide = sameColorTwo
                ? (i == 0 ? -1.4 : 1.4)
                : (i == 0 ? -1.0 : (i == 2 ? 1.0 : 0.25));
            _spawnFlyingBall(
              start: start,
              end: dest,
              token: tok,
              delayFrac: i * 0.11,
              // High dramatic loft when the viewer picks balls right above their dock!
              highArc: viewerActed,
              arcSide: arcSide,
              showLandingRing: true,
            );
          }

          if (viewerActed) {
            for (final entry in counts.entries) {
              final dst = _playerTokenCenter(
                box,
                ev.actorIndex,
                viewerIndex,
                entry.key,
                size,
              );
              final vis = visualOfToken(entry.key);
              _spawnPopup(
                origin: Offset(
                  dst.dx,
                  (dst.dy - 36).clamp(48.0, size.height - 64),
                ),
                text: '+${entry.value} ${vis.shortZh}',
                color: vis.light,
              );
            }
          } else if (_isOpponent(ev.actorIndex, viewerIndex)) {
            final oppCenter =
                _playerCenter(box, ev.actorIndex, viewerIndex, size);
            _spawnOpponentCallout(
              actorIndex: ev.actorIndex,
              anchor: oppCenter,
              accent: AppPalette.emerald,
              actorName: _actorLabel(ev.actorName, ev.actorIndex),
              verb: '拿取',
              tokens: list,
            );
          }

        case DiscardTokensFx():
          final list = ev.tokens.take(4).toList();
          final viewerActed = _isViewer(ev.actorIndex, viewerIndex);
          for (var i = 0; i < list.length; i++) {
            final tok = list[i];
            final src = _playerTokenCenter(
              box,
              ev.actorIndex,
              viewerIndex,
              tok,
              size,
            );
            final dst = _bankCenter(box, tok, size);
            _spawnFlyingBall(
              start: src,
              end: dst,
              token: tok,
              delayFrac: i * 0.10,
              highArc: viewerActed,
              arcSide: i.isEven ? -1.0 : 1.0,
              showLandingRing: true,
            );
          }
          if (_isOpponent(ev.actorIndex, viewerIndex)) {
            final src = _playerCenter(box, ev.actorIndex, viewerIndex, size);
            _spawnOpponentCallout(
              actorIndex: ev.actorIndex,
              anchor: src,
              accent: AppPalette.gold,
              actorName: _actorLabel(ev.actorName, ev.actorIndex),
              verb: '弃回',
              tokens: list,
            );
          }

        case FinalRoundFx():
          _spawnFinalRoundBanner(ev.triggeredByName);

        case TurnSwitchFx():
          if (!hasFinalRound &&
              viewerIndex != null &&
              ev.nextPlayerIndex == viewerIndex) {
            _spawnYourTurnRibbon();
          }

        case VictoryFx():
          break;
      }
    }
  }

  /// Crisp non-blocking retro ribbon notifying the local human player when their turn begins.
  void _spawnYourTurnRibbon() {
    _spawn(
      duration: const Duration(milliseconds: 1050),
      slotTag: 'your_turn_ribbon',
      builder: (_, rawT, size) {
        final isTablet = isLandscapeTabletLayout(size);
        final slideIn = rawT < 0.18
            ? Curves.easeOutBack.transform(rawT / 0.18)
            : rawT > 0.78
                ? 1.0 - Curves.easeInCubic.transform((rawT - 0.78) / 0.22)
                : 1.0;
        final ribbonW = isTablet ? 240.0 : 186.0;
        return Positioned(
          key: const Key('your_turn_ribbon'),
          top: size.height * (isTablet ? 0.12 : 0.18) -
              (1.0 - slideIn.clamp(0.0, 1.0)) * 18.0,
          left: (size.width - ribbonW) / 2,
          width: ribbonW,
          child: Opacity(
            opacity: slideIn.clamp(0.0, 1.0),
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: isTablet ? 16 : 12,
                vertical: isTablet ? 8 : 6,
              ),
              decoration: BoxDecoration(
                color: const Color(0xF2122E24),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppPalette.gold, width: 2.0),
                boxShadow: [
                  const BoxShadow(
                    color: Color(0xBB050C09),
                    offset: Offset(0, 3),
                    blurRadius: 0,
                  ),
                  BoxShadow(
                    color: AppPalette.gold.withValues(alpha: 0.42),
                    blurRadius: 10,
                  ),
                ],
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '▶ 轮到你的回合!',
                    style: TextStyle(
                      fontSize: isTablet ? 15 : 13,
                      fontWeight: FontWeight.w900,
                      color: AppPalette.gold,
                      height: 1.05,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Expanding retro energy ring (launch burst, landing shockwave, or catch starburst).
  void _spawnRingBurst({
    required Offset origin,
    required Color color,
    Color? secondaryColor,
    double maxRadius = 46.0,
    bool withRays = false,
  }) {
    final boxSize = maxRadius * 2.4;
    _spawn(
      duration: Duration(milliseconds: withRays ? 520 : 380),
      builder: (_, rawT, _) {
        final t = Curves.easeOutCubic.transform(rawT);
        final alpha = (1.0 - rawT).clamp(0.0, 1.0);
        return Positioned(
          left: origin.dx - boxSize / 2,
          top: origin.dy - boxSize / 2,
          width: boxSize,
          height: boxSize,
          child: CustomPaint(
            size: Size.square(boxSize),
            painter: _RingBurstPainter(
              progress: t,
              alpha: alpha,
              color: color,
              secondaryColor: secondaryColor,
              maxRadius: maxRadius,
              withRays: withRays,
            ),
          ),
        );
      },
    );
  }

  /// Classic Pokémon RPG double-border speech callout anchored cleanly beneath
  /// the acting opponent's HUD card so human players always see what AI did.
  void _spawnOpponentCallout({
    required int actorIndex,
    required Offset anchor,
    required Color accent,
    required String actorName,
    required String verb,
    String? badgeText,
    CardDef? spriteCard,
    List<PayableToken> tokens = const [],
  }) {
    _spawn(
      duration: const Duration(milliseconds: 1450),
      slotTag: 'callout_seat_$actorIndex',
      builder: (_, rawT, size) {
        final isTablet = isLandscapeTabletLayout(size);
        final enter = rawT < 0.14
            ? Curves.easeOutBack.transform(rawT / 0.14)
            : rawT > 0.84
                ? 1.0 - Curves.easeInCubic.transform((rawT - 0.84) / 0.16)
                : 1.0;
        final maxBubbleW = isTablet ? 256.0 : 210.0;
        // On landscape dual-pane tablets, dock the opponent callout cleanly along
        // the top-right edge of the left card pane so it NEVER obscures the 6
        // clickable balls inside the right-pane PublicSupplyBank!
        final double clampedLeft;
        final double topY;
        if (isTablet) {
          clampedLeft = (size.width * 0.58 - maxBubbleW - 14.0)
              .clamp(12.0, math.max(12.0, size.width - maxBubbleW - 12.0))
              .toDouble();
          topY = 14.0;
        } else {
          final desiredLeft = anchor.dx - maxBubbleW / 2;
          clampedLeft = desiredLeft
              .clamp(8.0, math.max(8.0, size.width - maxBubbleW - 8.0))
              .toDouble();
          topY = (anchor.dy + 34.0)
              .clamp(58.0, size.height * 0.45)
              .toDouble();
        }

        return Positioned(
          key: Key('opp_callout_$actorIndex'),
          left: clampedLeft,
          top: topY - (1.0 - enter.clamp(0.0, 1.0)) * 8.0,
          width: maxBubbleW,
          child: Opacity(
            opacity: enter.clamp(0.0, 1.0),
            child: Center(
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: isTablet ? 12 : 9,
                  vertical: isTablet ? 7 : 5,
                ),
                decoration: BoxDecoration(
                  color: AppPalette.cardFace,
                  borderRadius: BorderRadius.circular(isTablet ? 9 : 7),
                  border: Border.all(color: AppPalette.inkDark, width: 2.0),
                  boxShadow: [
                    const BoxShadow(
                      color: Color(0xB8060E0B),
                      offset: Offset(0, 3),
                      blurRadius: 0,
                    ),
                    BoxShadow(
                      color: accent.withValues(alpha: 0.45),
                      blurRadius: 8,
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 4,
                      height: isTablet ? 22 : 18,
                      decoration: BoxDecoration(
                        color: accent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (spriteCard != null) ...[
                      PokemonSprite(
                        dexId: spriteCard.dexId,
                        nameZh: spriteCard.nameZh,
                        accentColor: spriteCard.bonus,
                        size: isTablet ? 28 : 22,
                      ),
                      const SizedBox(width: 5),
                    ],
                    Flexible(
                      child: Text(
                        '▶ $actorName $verb',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: isTablet ? 13.5 : 11.5,
                          fontWeight: FontWeight.w900,
                          color: AppPalette.inkDark,
                          height: 1.1,
                        ),
                      ),
                    ),
                    if (tokens.isNotEmpty) ...[
                      const SizedBox(width: 5),
                      for (var i = 0; i < tokens.length; i++) ...[
                        if (i > 0) const SizedBox(width: 2.5),
                        MiniBallIcon(
                          token: tokens[i],
                          size: isTablet ? 18 : 15,
                        ),
                      ],
                    ],
                    if (badgeText != null) ...[
                      const SizedBox(width: 5),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: accent,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          badgeText,
                          style: TextStyle(
                            fontSize: isTablet ? 11 : 9.5,
                            fontWeight: FontWeight.w900,
                            color: AppPalette.inkDark,
                            height: 1.05,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _spawnFlyingCard({
    required Offset start,
    required Offset end,
    required CardDef? card,
    required Color glowColor,
    Duration duration = const Duration(milliseconds: 900),
  }) {
    _spawn(
      duration: duration,
      builder: (_, rawT, overlaySize) {
        final isTablet = isLandscapeTabletLayout(overlaySize);
        final cardW = isTablet ? 104.0 : 76.0;
        final cardH = isTablet ? 138.0 : 102.0;
        // Keep mid-air flight control point inside screen bounds so top-row
        // Legendary/Rare cards never clip off the top edge on landscape tablets.
        final mid = Offset(
          ((start.dx + end.dx) * 0.5 + (start.dx < end.dx ? 28.0 : -28.0))
              .clamp(cardW * 0.5, math.max(cardW * 0.5, overlaySize.width - cardW * 0.5))
              .toDouble(),
          (math.min(start.dy, end.dy) - 54.0)
              .clamp(cardH * 0.52, math.max(cardH * 0.52, overlaySize.height - cardH * 0.52))
              .toDouble(),
        );
        // First 24% of flight lifts & showcases the card right at its slot so
        // the player clearly identifies which Pokémon was captured/reserved!
        const liftFrac = 0.24;
        final Offset pos;
        final double scale;
        final double tilt;
        if (rawT < liftFrac) {
          final lt = Curves.easeOutBack.transform(rawT / liftFrac);
          pos = Offset(start.dx, start.dy - 16.0 * lt);
          scale = 0.96 + 0.28 * lt;
          tilt = 0.0;
        } else {
          final ft = Curves.easeInOutCubic.transform(
            ((rawT - liftFrac) / (1.0 - liftFrac)).clamp(0.0, 1.0),
          );
          final liftedStart = Offset(start.dx, start.dy - 16.0);
          pos = _quadBezier(liftedStart, mid, end, ft);
          scale = 1.24 - ft * 0.58;
          tilt = math.sin(ft * math.pi) * (end.dx >= start.dx ? 0.11 : -0.11);
        }
        final opacity = rawT > 0.85 ? (1.0 - (rawT - 0.85) / 0.15) : 1.0;
        return Positioned(
          left: pos.dx - cardW / 2,
          top: pos.dy - cardH / 2,
          child: Opacity(
            opacity: opacity.clamp(0.0, 1.0),
            child: Transform.rotate(
              angle: tilt,
              child: Transform.scale(
                scale: scale,
                child: _MiniFlightCard(
                  card: card,
                  glowColor: glowColor,
                  width: cardW,
                  height: cardH,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// High-visibility Pokéball flight with comet stardust trail and landing shockwave.
  /// When [highArc] is true (viewer taking/paying balls directly above their own dock),
  /// lofts the ball high above the thumb so every single ball is unmistakable!
  void _spawnFlyingBall({
    required Offset start,
    required Offset end,
    required PayableToken token,
    required double delayFrac,
    bool highArc = false,
    double arcSide = 1.0,
    bool showLandingRing = false,
  }) {
    final dist = (end - start).distance;
    final isCrossTable = dist >= 220.0;
    final vis = visualOfToken(token);
    _spawn(
      duration: Duration(milliseconds: highArc ? 920 : 840),
      builder: (_, rawT, overlaySize) {
        if (rawT < delayFrac) {
          return const Positioned.fill(child: SizedBox.shrink());
        }
        final isTablet = isLandscapeTabletLayout(overlaySize);
        final ballSz = isTablet ? 40.0 : 32.0;

        // Long cross-table flights (e.g. Top Public Supply Bank -> Bottom Personal Dock)
        // curve gracefully sideways across the card grid and stay safely inside screen bounds;
        // short adjacent flights (e.g. bank -> top opponent) loft cleanly upward.
        final Offset mid;
        if (isCrossTable) {
          final lateral = arcSide * (highArc ? 56.0 : 40.0);
          final midX = ((start.dx + end.dx) * 0.5 + lateral)
              .clamp(28.0, math.max(28.0, overlaySize.width - 28.0))
              .toDouble();
          final midY = ((start.dy + end.dy) * 0.46)
              .clamp(32.0, math.max(32.0, overlaySize.height - 32.0))
              .toDouble();
          mid = Offset(midX, midY);
        } else {
          final loft = highArc
              ? math.max(115.0, dist * 0.50).clamp(115.0, 175.0)
              : math.max(48.0, dist * 0.26).clamp(48.0, 96.0);
          final midX = ((start.dx + end.dx) * 0.5 + arcSide * (highArc ? 34.0 : 28.0))
              .clamp(24.0, math.max(24.0, overlaySize.width - 24.0))
              .toDouble();
          final midY = (math.min(start.dy, end.dy) - loft)
              .clamp(24.0, math.max(24.0, overlaySize.height - 24.0))
              .toDouble();
          mid = Offset(midX, midY);
        }

        final localT =
            ((rawT - delayFrac) / (1.0 - delayFrac)).clamp(0.0, 1.0);
        // Reserve final 18% of flight for crisp landing shockwave ripple at destination!
        const flyEnd = 0.82;
        final flyT = (localT / flyEnd).clamp(0.0, 1.0);
        final curvedT = Curves.easeInOutCubic.transform(flyT);
        final pos = _quadBezier(start, mid, end, curvedT);
        final scale = highArc
            ? (0.94 + math.sin(flyT * math.pi) * 0.44)
            : (0.88 + math.sin(flyT * math.pi) * 0.36);
        final ballAlpha =
            localT > flyEnd ? (1.0 - (localT - flyEnd) / (1.0 - flyEnd)) : 1.0;

        // Compute 3 glowing comet stardust trail dots behind the flying ball.
        final trailWidgets = <Widget>[];
        if (localT < flyEnd && flyT > 0.04) {
          for (var step = 1; step <= 3; step++) {
            final tTrail = (flyT - step * 0.055).clamp(0.0, 1.0);
            final pTrail =
                _quadBezier(start, mid, end, Curves.easeInOutCubic.transform(tTrail));
            final dotSz = (ballSz * (0.36 - step * 0.07)).clamp(4.5, 13.0);
            final dotAlpha = (0.68 - step * 0.18).clamp(0.0, 1.0) * ballAlpha;
            trailWidgets.add(
              Positioned(
                left: pTrail.dx - dotSz / 2,
                top: pTrail.dy - dotSz / 2,
                child: Container(
                  width: dotSz,
                  height: dotSz,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: vis.light.withValues(alpha: dotAlpha),
                    boxShadow: [
                      BoxShadow(
                        color: vis.primary.withValues(alpha: dotAlpha * 0.8),
                        blurRadius: 6,
                      ),
                    ],
                  ),
                ),
              ),
            );
          }
        }

        // Landing shockwave ripple right as the Pokéball arrives in the target slot!
        Widget? landingRipple;
        if (showLandingRing && localT >= flyEnd - 0.06) {
          final ringT = ((localT - (flyEnd - 0.06)) / (1.0 - (flyEnd - 0.06)))
              .clamp(0.0, 1.0);
          final maxR = isTablet ? 36.0 : 28.0;
          landingRipple = Positioned(
            left: end.dx - maxR,
            top: end.dy - maxR,
            width: maxR * 2,
            height: maxR * 2,
            child: CustomPaint(
              painter: _RingBurstPainter(
                progress: Curves.easeOutCubic.transform(ringT),
                alpha: (1.0 - ringT).clamp(0.0, 1.0),
                color: vis.light,
                secondaryColor: AppPalette.gold,
                maxRadius: maxR,
                withRays: false,
              ),
            ),
          );
        }

        return Positioned.fill(
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              ...trailWidgets,
              ?landingRipple,
              if (ballAlpha > 0.02)
                Positioned(
                  left: pos.dx - ballSz / 2,
                  top: pos.dy - ballSz / 2,
                  child: Opacity(
                    opacity: ballAlpha.clamp(0.0, 1.0),
                    child: Transform.scale(
                      scale: scale,
                      child: Container(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: vis.light.withValues(alpha: 0.78),
                              blurRadius: 10,
                              spreadRadius: 1,
                            ),
                          ],
                        ),
                        child: PokeBallOrb(
                          token: token,
                          size: ballSz,
                          enabled: true,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  /// Classic Pokémon alternating-silhouette flash + 12-ray cyan/gold evolution burst!
  void _spawnEvolutionBurst({
    required Offset origin,
    required CardDef fromCard,
    required CardDef toCard,
  }) {
    _spawn(
      duration: const Duration(milliseconds: 1220),
      builder: (_, rawT, overlaySize) {
        final isTablet = isLandscapeTabletLayout(overlaySize);
        final boxSz = isTablet ? 200.0 : 156.0;
        final ringT = Curves.easeOutQuart.transform(rawT);
        final fade = rawT < 0.78 ? 1.0 : (1.0 - (rawT - 0.78) / 0.22);
        final radius = (isTablet ? 24.0 : 18.0) + ringT * (isTablet ? 76.0 : 60.0);

        // Classic rapid alternating blink between pre-evo and evolved sprite during 0.0..0.48!
        final showToSprite = rawT >= 0.48
            ? true
            : ((rawT * 14).floor().isOdd && rawT > 0.14);
        final flashGlow = rawT >= 0.38 && rawT <= 0.56
            ? math.sin(((rawT - 0.38) / 0.18) * math.pi).clamp(0.0, 1.0)
            : 0.0;
        final spriteScale = rawT < 0.48
            ? (0.92 + 0.18 * math.sin(rawT * math.pi * 6).abs())
            : Curves.elasticOut
                .transform(((rawT - 0.48) / 0.52).clamp(0.0, 1.0));

        return Positioned(
          left: origin.dx - boxSz / 2,
          top: origin.dy - boxSz / 2,
          width: boxSz,
          height: boxSz,
          child: Opacity(
            opacity: fade.clamp(0.0, 1.0),
            child: Stack(
              alignment: Alignment.center,
              children: [
                CustomPaint(
                  size: Size.square(boxSz),
                  painter: _EvoBurstPainter(progress: ringT, radius: radius),
                ),
                if (flashGlow > 0.01)
                  Container(
                    width: (isTablet ? 96 : 72) * (0.8 + flashGlow * 0.4),
                    height: (isTablet ? 96 : 72) * (0.8 + flashGlow * 0.4),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: [
                          Colors.white.withValues(alpha: 0.9 * flashGlow),
                          AppPalette.cyanEvo.withValues(alpha: 0.65 * flashGlow),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                Transform.scale(
                  scale: spriteScale.clamp(0.05, 1.35),
                  child: showToSprite
                      ? PokemonSprite(
                          dexId: toCard.dexId,
                          nameZh: toCard.nameZh,
                          accentColor: toCard.bonus,
                          size: isTablet ? 74 : 54,
                        )
                      : PokemonSprite(
                          dexId: fromCard.dexId,
                          nameZh: fromCard.nameZh,
                          accentColor: fromCard.bonus,
                          size: isTablet ? 60 : 44,
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Classic non-blocking Pokéball wobble-click + 3 golden stars "Gotcha!" snap
  /// played right at the caught card slot when the local player buys a Pokémon.
  void _spawnClassicCatchSnap({
    required Offset origin,
    required PayableToken ballToken,
    required bool isSpecial,
  }) {
    _spawn(
      duration: const Duration(milliseconds: 920),
      slotTag: 'viewer_catch_snap',
      builder: (_, rawT, size) {
        final isTablet = isLandscapeTabletLayout(size);
        final ballSz = isTablet ? 48.0 : 38.0;
        final boxSz = isTablet ? 136.0 : 112.0;

        // 0.00-0.44: Classic Pokéball double wobble (-24° -> +22° -> 0°)
        // 0.44-0.54: Crisp lock-in flash ("咔哒!")
        // 0.54-1.00: 3 iconic golden 4-point stars pop upward in a fan!
        double tilt = 0.0;
        double ballScale = 1.0;
        double lockFlash = 0.0;
        double starT = 0.0;

        if (rawT < 0.14) {
          ballScale = Curves.easeOutBack.transform(rawT / 0.14);
        } else if (rawT < 0.46) {
          final wt = (rawT - 0.14) / 0.32;
          tilt = math.sin(wt * math.pi * 2.5) * 0.42 * (1.0 - wt * 0.25);
        } else if (rawT < 0.56) {
          final lt = (rawT - 0.46) / 0.10;
          ballScale = 1.0 + math.sin(lt * math.pi) * 0.18;
          lockFlash = 1.0 - lt;
        } else {
          starT = ((rawT - 0.52) / 0.48).clamp(0.0, 1.0);
        }

        final opacity = rawT > 0.80 ? (1.0 - (rawT - 0.80) / 0.20) : 1.0;
        final left = (origin.dx - boxSz / 2)
            .clamp(4.0, math.max(4.0, size.width - boxSz - 4.0))
            .toDouble();
        final top = (origin.dy - boxSz / 2)
            .clamp(24.0, math.max(24.0, size.height - boxSz - 24.0))
            .toDouble();

        final starAngles = const [-0.62, 0.0, 0.62];
        final starColor =
            isSpecial ? AppPalette.legendaryAccent : AppPalette.gold;

        return Positioned(
          left: left,
          top: top,
          width: boxSz,
          height: boxSz,
          child: Opacity(
            key: const Key('classic_catch_snap'),
            opacity: opacity.clamp(0.0, 1.0),
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                if (lockFlash > 0)
                  Container(
                    width: ballSz * (1.4 + (1.0 - lockFlash) * 0.9),
                    height: ballSz * (1.4 + (1.0 - lockFlash) * 0.9),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Colors.white.withValues(alpha: lockFlash),
                        width: 2.5,
                      ),
                    ),
                  ),
                Transform.rotate(
                  angle: tilt,
                  child: Transform.scale(
                    scale: ballScale.clamp(0.1, 1.4),
                    child: PokeBallOrb(token: ballToken, size: ballSz),
                  ),
                ),
                if (starT > 0)
                  for (var i = 0; i < 3; i++) ...[
                    Builder(
                      builder: (_) {
                        final ease = Curves.easeOutCubic.transform(starT);
                        final dx = math.sin(starAngles[i]) *
                            (isTablet ? 44.0 : 34.0) *
                            ease;
                        final dy = -(ballSz * 0.55) -
                            math.cos(starAngles[i]) *
                                (isTablet ? 34.0 : 26.0) *
                                ease +
                            14.0 * starT * starT;
                        final sOp = starT > 0.72
                            ? (1.0 - (starT - 0.72) / 0.28)
                            : 1.0;
                        return Transform.translate(
                          offset: Offset(dx, dy),
                          child: Opacity(
                            opacity: sOp.clamp(0.0, 1.0),
                            child: _PixelStar(
                              size: i == 1
                                  ? (isTablet ? 22.0 : 18.0)
                                  : (isTablet ? 16.0 : 13.0),
                              color: i == 1 ? Colors.white : starColor,
                              glowColor: starColor,
                            ),
                          ),
                        );
                      },
                    ),
                  ],
              ],
            ),
          ),
        );
      },
    );
  }

  /// Classic Game Boy / GBA-inspired Evolution Theater overlay (2.15s, non-blocking,
  /// synced 1:1 to `sfx_evolve.wav`) played ONLY when the local player evolves a Pokémon:
  ///   - 0.00-0.12: Retro pixel theater pops in ("什么！？XX的样子……")
  ///   - 0.12-0.56: Accelerating white-silhouette alternating flash (`fromCard` <-> `toCard`)
  ///                + 8 spiraling cyan energy orbs converging inward
  ///   - 0.56-0.66: Pure white radial starburst explosion (12 light beams)
  ///   - 0.66-1.00: Evolved Pokémon bounces in with pixel sparkles ("恭喜！XX进化成了YY！")
  void _spawnClassicEvolutionTheater({
    required CardDef fromCard,
    required CardDef toCard,
    required int vpGain,
  }) {
    _spawn(
      duration: const Duration(milliseconds: 2150),
      slotTag: 'classic_evo_theater',
      builder: (_, rawT, size) {
        final isTablet = isLandscapeTabletLayout(size);
        final stageW =
            math.min(size.width - 28.0, isTablet ? 412.0 : 320.0);
        final stageH = isTablet ? 278.0 : 234.0;

        final enter = rawT < 0.10
            ? Curves.easeOutBack.transform(rawT / 0.10)
            : 1.0;
        final exitAlpha =
            rawT > 0.88 ? (1.0 - (rawT - 0.88) / 0.12) : 1.0;

        // Determine classic evolution phase.
        final bool evolvedRevealed = rawT >= 0.64;
        bool showToSprite = evolvedRevealed;
        double whiteMix = 0.0;
        double spriteScale = 1.0;
        double flashBloom = 0.0;

        if (rawT < 0.12) {
          showToSprite = false;
          spriteScale = 0.96;
        } else if (rawT < 0.56) {
          // Accelerating alternating frequency (t^2 ramp like classic GB/GBA!)
          final p = (rawT - 0.12) / 0.44;
          final cycles = (p * p * 14.0 + p * 3.0).floor();
          showToSprite = cycles.isOdd;
          whiteMix = (0.35 + p * 0.62).clamp(0.0, 0.96);
          spriteScale = 0.94 + 0.12 * math.sin(p * math.pi * 8);
        } else if (rawT < 0.66) {
          final bt = (rawT - 0.56) / 0.10;
          showToSprite = bt >= 0.5;
          whiteMix = 1.0 - bt * 0.6;
          flashBloom = math.sin(bt * math.pi);
          spriteScale = 0.85 + bt * 0.35;
        } else {
          final rt = ((rawT - 0.66) / 0.20).clamp(0.0, 1.0);
          showToSprite = true;
          whiteMix = (1.0 - rt) * 0.30;
          spriteScale = 0.88 + Curves.easeOutBack.transform(rt) * 0.24;
        }

        final activeCard = showToSprite ? toCard : fromCard;
        final spriteSz = isTablet ? 112.0 : 90.0;
        final dialogue = evolvedRevealed
            ? '恭喜！${fromCard.nameZh} 进化成了 ${toCard.nameZh}！'
            : '什么！？${fromCard.nameZh} 的样子……';

        return Positioned.fill(
          child: Opacity(
            key: const Key('classic_evo_theater'),
            opacity: exitAlpha.clamp(0.0, 1.0),
            child: Center(
              child: Transform.scale(
                scale: enter.clamp(0.2, 1.12),
                child: SizedBox(
                  width: stageW,
                  height: stageH,
                  child: PixelBevelBox(
                    fill: const Color(0xF50D2730),
                    fillBottom: const Color(0xF5071418),
                    borderColor:
                        evolvedRevealed ? AppPalette.gold : AppPalette.cyanEvo,
                    borderWidth: 2.2,
                    notch: 4.0,
                    shadowY: 4.0,
                    outerGlow:
                        evolvedRevealed ? AppPalette.gold : AppPalette.cyanEvo,
                    cornerRivets: true,
                    rivetColor: AppPalette.goldBright,
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      children: [
                        // Deluxe 32-bit HeartGold/Emerald starfield evolution stage!
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: Container(
                              decoration: BoxDecoration(
                                gradient: RadialGradient(
                                  colors: evolvedRevealed
                                      ? const [
                                          Color(0xFF153E4A),
                                          Color(0xFF091A22),
                                        ]
                                      : const [
                                          Color(0xFF132F44),
                                          Color(0xFF07101B),
                                        ],
                                ),
                              ),
                              child: Stack(
                                alignment: Alignment.center,
                                children: [
                                  // Restrained low-contrast starburst rays so the evolved Pokémon pops first!
                                  CustomPaint(
                                    size: Size(stageW, stageH),
                                    painter: _EvoStarburstPainter(
                                      progress: rawT,
                                      color: evolvedRevealed
                                          ? AppPalette.cyanEvo
                                          : AppPalette.cyanEvo,
                                    ),
                                  ),
                                  // Top crisp status header badge
                                  Positioned(
                                    top: 6,
                                    child: PixelBevelBox(
                                      fill: const Color(0xFF0F3B4D),
                                      borderColor: evolvedRevealed
                                          ? AppPalette.gold
                                          : AppPalette.cyanEvo,
                                      borderWidth: 1.3,
                                      notch: 2.0,
                                      shadowY: 1.5,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 3,
                                      ),
                                      child: Text(
                                        evolvedRevealed
                                            ? '★ 免费进化完成 ★'
                                            : '★ 正在进化… ★',
                                        style: TextStyle(
                                          fontSize: isTablet ? 11 : 9.5,
                                          fontWeight: FontWeight.w900,
                                          color: AppPalette.goldBright,
                                          height: 1.0,
                                          shadows: const [
                                            AppPalette.pixelTextShadow,
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  // 8 converging energy orbs spiraling in during 0.12-0.56
                                  if (rawT >= 0.12 && rawT < 0.58)
                                    for (var i = 0; i < 8; i++)
                                      Builder(
                                        builder: (_) {
                                          final p = ((rawT - 0.12) / 0.46)
                                              .clamp(0.0, 1.0);
                                          final angle = (i * math.pi / 4.0) +
                                              p * math.pi * 2.4;
                                          final radius =
                                              (isTablet ? 92.0 : 72.0) *
                                                  (1.0 -
                                                      Curves.easeInCubic
                                                          .transform(p));
                                          return Transform.translate(
                                            offset: Offset(
                                              math.cos(angle) * radius,
                                              math.sin(angle) * radius * 0.65,
                                            ),
                                            child: Container(
                                              width: 7,
                                              height: 7,
                                              decoration: const BoxDecoration(
                                                color: Colors.white,
                                                boxShadow: [
                                                  BoxShadow(
                                                    color: AppPalette.cyanEvo,
                                                    blurRadius: 6,
                                                  ),
                                                ],
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                  // Rising celebration pixel stars after reveal!
                                  if (evolvedRevealed)
                                    for (var i = 0; i < 6; i++)
                                      Builder(
                                        builder: (_) {
                                          final st = ((rawT - 0.64) / 0.36)
                                              .clamp(0.0, 1.0);
                                          final dx = (i - 2.5) *
                                              (isTablet ? 48.0 : 36.0);
                                          final dy = 24.0 -
                                              st * (isTablet ? 78.0 : 60.0) -
                                              (i.isEven ? 12.0 : 0.0);
                                          return Transform.translate(
                                            offset: Offset(dx, dy),
                                            child: Opacity(
                                              opacity: (1.0 - st * 0.65)
                                                  .clamp(0.0, 1.0),
                                              child: _PixelStar(
                                                size: i.isEven ? 14.0 : 10.5,
                                                color: i.isEven
                                                    ? AppPalette.goldBright
                                                    : AppPalette.cyanEvo,
                                                glowColor: i.isEven
                                                    ? AppPalette.gold
                                                    : AppPalette.cyanEvo,
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                  // Reveal showcase: crisp `from -> to` transition on stepped pixel energy pedestal!
                                  Padding(
                                    padding: const EdgeInsets.only(top: 16),
                                    child: evolvedRevealed
                                        ? Row(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            crossAxisAlignment:
                                                CrossAxisAlignment.center,
                                            children: [
                                              // Source Pokémon kept clearly visible (0.78 opacity + subtle ground shadow).
                                              Column(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Stack(
                                                    alignment: Alignment.center,
                                                    children: [
                                                      Positioned(
                                                        bottom: 1,
                                                        child: Container(
                                                          width: isTablet
                                                              ? 44
                                                              : 36,
                                                          height: 5,
                                                          color: Colors.black
                                                              .withValues(
                                                            alpha: 0.32,
                                                          ),
                                                        ),
                                                      ),
                                                      Opacity(
                                                        opacity: 0.78,
                                                        child: PokemonSprite(
                                                          dexId: fromCard.dexId,
                                                          nameZh:
                                                              fromCard.nameZh,
                                                          accentColor:
                                                              fromCard.bonus,
                                                          size: isTablet
                                                              ? 58
                                                              : 46,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                  const SizedBox(height: 2),
                                                  Text(
                                                    fromCard.nameZh,
                                                    style: TextStyle(
                                                      fontSize: isTablet
                                                          ? 10.5
                                                          : 9.0,
                                                      color: AppPalette
                                                          .textSecondary,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              SizedBox(
                                                width: isTablet ? 12 : 8,
                                              ),
                                              Text(
                                                '▶▶',
                                                style: TextStyle(
                                                  fontSize:
                                                      isTablet ? 15 : 12.5,
                                                  fontWeight: FontWeight.w900,
                                                  color: AppPalette.cyanEvo
                                                      .withValues(alpha: 0.80),
                                                ),
                                              ),
                                              SizedBox(
                                                width: isTablet ? 12 : 8,
                                              ),
                                              // Evolved hero standing on wide 3-tier stepped pixel energy pedestal!
                                              Stack(
                                                alignment: Alignment.center,
                                                children: [
                                                  Positioned(
                                                    bottom: 2,
                                                    child: CustomPaint(
                                                      size: Size(
                                                        spriteSz * 1.12,
                                                        20,
                                                      ),
                                                      painter:
                                                          const _PixelEnergyPedestalPainter(),
                                                    ),
                                                  ),
                                                  Transform.scale(
                                                    scale: spriteScale.clamp(
                                                      0.1,
                                                      1.28,
                                                    ),
                                                    child: ColorFiltered(
                                                      colorFilter:
                                                          ColorFilter.mode(
                                                        Colors.white.withValues(
                                                          alpha: whiteMix
                                                              .clamp(0.0, 1.0),
                                                        ),
                                                        BlendMode.srcATop,
                                                      ),
                                                      child: PokemonSprite(
                                                        dexId: toCard.dexId,
                                                        nameZh: toCard.nameZh,
                                                        accentColor:
                                                            toCard.bonus,
                                                        size: spriteSz,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ],
                                          )
                                        : Transform.scale(
                                            scale:
                                                spriteScale.clamp(0.1, 1.32),
                                            child: ColorFiltered(
                                              colorFilter: ColorFilter.mode(
                                                Colors.white.withValues(
                                                  alpha: whiteMix.clamp(
                                                    0.0,
                                                    1.0,
                                                  ),
                                                ),
                                                BlendMode.srcATop,
                                              ),
                                              child: PokemonSprite(
                                                dexId: activeCard.dexId,
                                                nameZh: activeCard.nameZh,
                                                accentColor: activeCard.bonus,
                                                size: spriteSz,
                                              ),
                                            ),
                                          ),
                                  ),
                                  // Pure white burst flash bloom at climax (0.56-0.66)
                                  if (flashBloom > 0.01)
                                    Positioned.fill(
                                      child: ColoredBox(
                                        color: Colors.white.withValues(
                                          alpha:
                                              (flashBloom * 0.88).clamp(0.0, 1.0),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        // Ornate double-bevel ivory GBA/DS Pixel RPG Dialog Box!
                        PixelBevelBox(
                          fill: AppPalette.cardFace,
                          fillBottom: const Color(0xFFEDE4CC),
                          borderColor: AppPalette.borderPixel,
                          borderWidth: 2.0,
                          notch: 3.0,
                          shadowY: 2.5,
                          highlightColor: Colors.white,
                          shadeColor: const Color(0x44857350),
                          cornerRivets: true,
                          rivetColor: AppPalette.goldDeep,
                          padding: EdgeInsets.fromLTRB(
                            isTablet ? 17 : 14,
                            isTablet ? 8 : 6,
                            isTablet ? 15 : 12,
                            isTablet ? 8 : 6,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.centerLeft,
                                      child: Text(
                                        dialogue,
                                        maxLines: 1,
                                        style: TextStyle(
                                          fontSize: isTablet ? 14 : 11.8,
                                          fontWeight: FontWeight.w900,
                                          color: AppPalette.inkDark,
                                          height: 1.1,
                                        ),
                                      ),
                                    ),
                                    if (evolvedRevealed) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        '已替换原宝可梦 · 新分数与加成立即生效',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: isTablet ? 10 : 8.5,
                                          fontWeight: FontWeight.w700,
                                          color: AppPalette.inkMuted,
                                          height: 1.05,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              if (evolvedRevealed && vpGain > 0) ...[
                                const SizedBox(width: 8),
                                PixelBevelBox(
                                  fill: AppPalette.gold,
                                  borderColor: AppPalette.borderPixel,
                                  borderWidth: 1.3,
                                  notch: 1.5,
                                  shadowY: 1.2,
                                  highlightColor: AppPalette.goldBright,
                                  shadeColor: AppPalette.goldDeep,
                                  padding: EdgeInsets.symmetric(
                                    horizontal: isTablet ? 7 : 5.5,
                                    vertical: isTablet ? 3.5 : 2.5,
                                  ),
                                  child: Text(
                                    '净+$vpGain分',
                                    style: TextStyle(
                                      fontSize: isTablet ? 12 : 10,
                                      fontWeight: FontWeight.w900,
                                      color: AppPalette.inkDark,
                                      height: 1.0,
                                    ),
                                  ),
                                ),
                              ],
                              const SizedBox(width: 10),
                              Text(
                                '▼',
                                style: TextStyle(
                                  fontSize: isTablet ? 12 : 10,
                                  color: const Color(0xFFD9383A),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _spawnPopup({
    required Offset origin,
    required String text,
    required Color color,
  }) {
    _spawn(
      duration: const Duration(milliseconds: 1320),
      builder: (_, rawT, size) {
        final isTablet = isLandscapeTabletLayout(size);
        final rise = Curves.easeOutCubic.transform(rawT) * (isTablet ? 52.0 : 44.0);
        final opacity = rawT < 0.14
            ? rawT / 0.14
            : rawT > 0.76
                ? (1.0 - (rawT - 0.76) / 0.24)
                : 1.0;
        final popW = isTablet ? 148.0 : 124.0;
        final left = (origin.dx - popW / 2)
            .clamp(8.0, math.max(8.0, size.width - popW - 8.0))
            .toDouble();
        return Positioned(
          left: left,
          top: (origin.dy - rise).clamp(24.0, size.height - 48.0),
          width: popW,
          child: Opacity(
            opacity: opacity.clamp(0.0, 1.0),
            child: Center(
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: isTablet ? 12 : 10,
                  vertical: isTablet ? 5 : 4,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xF00B1814),
                  borderRadius: BorderRadius.circular(7),
                  border: Border.all(color: color, width: 1.6),
                  boxShadow: [
                    const BoxShadow(
                      color: Color(0xAA050C09),
                      offset: Offset(0, 2.5),
                      blurRadius: 0,
                    ),
                    BoxShadow(
                      color: color.withValues(alpha: 0.45),
                      blurRadius: 8,
                    ),
                  ],
                ),
                child: Text(
                  text,
                  style: TextStyle(
                    fontSize: isTablet ? 14.5 : 12.5,
                    fontWeight: FontWeight.w900,
                    color: color,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _spawnFinalRoundBanner(String triggeredByName) {
    _spawn(
      duration: const Duration(milliseconds: 2200),
      slotTag: 'final_round_banner',
      builder: (_, rawT, size) {
        final isTablet = isLandscapeTabletLayout(size);
        final slideIn = rawT < 0.16
            ? Curves.easeOutBack.transform(rawT / 0.16)
            : rawT > 0.84
                ? 1.0 - Curves.easeInCubic.transform((rawT - 0.84) / 0.16)
                : 1.0;
        final pulse = 1.0 + 0.035 * math.sin(rawT * math.pi * 6);
        final hMargin = isTablet ? size.width * 0.22 : 24.0;
        return Positioned(
          top: size.height * 0.24 - (1.0 - slideIn) * 28,
          left: hMargin,
          right: hMargin,
          child: Opacity(
            opacity: slideIn.clamp(0.0, 1.0),
            child: Transform.scale(
              scale: pulse,
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: isTablet ? 22 : 16,
                  vertical: isTablet ? 13 : 10,
                ),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xF2991B1B), Color(0xF2C26D0E)],
                  ),
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: AppPalette.gold, width: 2.0),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0xBB050C09),
                      offset: Offset(0, 4),
                      blurRadius: 0,
                    ),
                  ],
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.bolt_rounded,
                      color: AppPalette.gold,
                      size: isTablet ? 26 : 22,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        '最终轮触发! $triggeredByName 已达 18 分',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: isTablet ? 17 : 14,
                          fontWeight: FontWeight.w900,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  static Offset _quadBezier(Offset p0, Offset p1, Offset p2, double t) {
    final u = 1.0 - t;
    return Offset(
      u * u * p0.dx + 2 * u * t * p1.dx + t * t * p2.dx,
      u * u * p0.dy + 2 * u * t * p1.dy + t * t * p2.dy,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: IgnorePointer(
        key: _overlayKey,
        ignoring: true,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final size = constraints.biggest;
            return Stack(
              clipBehavior: Clip.none,
              children: [
                for (final item in _items)
                  AnimatedBuilder(
                    key: ValueKey(item.id),
                    animation: item.controller,
                    builder: (ctx, _) =>
                        item.builder(ctx, item.controller.value, size),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _RingBurstPainter extends CustomPainter {
  final double progress;
  final double alpha;
  final Color color;
  final Color? secondaryColor;
  final double maxRadius;
  final bool withRays;

  const _RingBurstPainter({
    required this.progress,
    required this.alpha,
    required this.color,
    this.secondaryColor,
    required this.maxRadius,
    required this.withRays,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final r = (maxRadius * (0.22 + 0.78 * progress)).clamp(4.0, maxRadius);

    canvas.drawCircle(
      center,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = (1.0 - progress) * 3.8 + 1.2
        ..color = color.withValues(alpha: (alpha * 0.92).clamp(0.0, 1.0)),
    );

    if (secondaryColor != null) {
      canvas.drawCircle(
        center,
        r * 0.68,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = (1.0 - progress) * 2.4 + 0.8
          ..color =
              secondaryColor!.withValues(alpha: (alpha * 0.75).clamp(0.0, 1.0)),
      );
    }

    if (withRays) {
      final rayPaint = Paint()
        ..strokeCap = StrokeCap.square
        ..strokeWidth = 2.4
        ..color = (secondaryColor ?? color)
            .withValues(alpha: (alpha * 0.85).clamp(0.0, 1.0));
      for (var i = 0; i < 8; i++) {
        final ang = i * (math.pi / 4.0) + progress * 0.35;
        final r0 = r * 0.62;
        final r1 = r * 1.15;
        canvas.drawLine(
          Offset(center.dx + math.cos(ang) * r0, center.dy + math.sin(ang) * r0),
          Offset(center.dx + math.cos(ang) * r1, center.dy + math.sin(ang) * r1),
          rayPaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _RingBurstPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.alpha != alpha;
}

class _MiniFlightCard extends StatelessWidget {
  final CardDef? card;
  final Color glowColor;
  final double width;
  final double height;

  const _MiniFlightCard({
    required this.card,
    required this.glowColor,
    this.width = 76,
    this.height = 102,
  });

  @override
  Widget build(BuildContext context) {
    final c = card;
    final large = width >= 96;
    if (c == null) {
      return Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF1F4E8C), Color(0xFF132D58)],
          ),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: glowColor, width: 2.2),
          boxShadow: [
            const BoxShadow(
              color: Color(0xAA050C09),
              offset: Offset(0, 3),
              blurRadius: 0,
            ),
            BoxShadow(color: glowColor.withValues(alpha: 0.55), blurRadius: 12),
          ],
        ),
        alignment: Alignment.center,
        child: PokeBallOrb(token: PayableToken.red, size: large ? 46 : 34),
      );
    }
    final vis = visualOfColor(c.bonus);
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [AppPalette.cardFace, vis.cardTint],
        ),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: glowColor, width: 2.2),
        boxShadow: [
          const BoxShadow(
            color: Color(0xAA050C09),
            offset: Offset(0, 3),
            blurRadius: 0,
          ),
          BoxShadow(color: glowColor.withValues(alpha: 0.55), blurRadius: 12),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Column(
          children: [
            Container(
              height: large ? 25 : 19,
              padding: const EdgeInsets.symmetric(horizontal: 5),
              color: vis.primary,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    c.points > 0 ? '${c.points}' : '',
                    style: TextStyle(
                      fontSize: large ? 15 : 12,
                      fontWeight: FontWeight.w900,
                      color: Colors.white,
                    ),
                  ),
                  MiniBallIcon.fromColor(
                    c.bonus,
                    size: large ? 16 : 12,
                    withHalo: true,
                  ),
                ],
              ),
            ),
            Expanded(
              child: Center(
                child: PokemonSprite(
                  dexId: c.dexId,
                  nameZh: c.nameZh,
                  accentColor: c.bonus,
                  size: large ? 64 : 46,
                ),
              ),
            ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
              color: AppPalette.cardFace.withValues(alpha: 0.9),
              child: Text(
                c.nameZh,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: large ? 12 : 9.5,
                  fontWeight: FontWeight.w900,
                  color: AppPalette.inkDark,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EvoBurstPainter extends CustomPainter {
  final double progress;
  final double radius;

  const _EvoBurstPainter({required this.progress, required this.radius});

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final outerAlpha = (1.0 - progress * 0.72).clamp(0.0, 1.0);
    final ringPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (1.0 - progress) * 5.2 + 1.5
      ..color = Color.lerp(AppPalette.cyanEvo, AppPalette.gold, progress)!
          .withValues(alpha: outerAlpha);
    canvas.drawCircle(center, radius, ringPaint);

    // Secondary inner energy ring.
    canvas.drawCircle(
      center,
      radius * 0.66,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = (1.0 - progress) * 3.0 + 1.0
        ..color = Colors.white.withValues(alpha: outerAlpha * 0.75),
    );

    final rayPaint = Paint()
      ..strokeCap = StrokeCap.square
      ..strokeWidth = 2.6
      ..color =
          AppPalette.gold.withValues(alpha: (1.0 - progress).clamp(0.0, 1.0));
    for (var i = 0; i < 12; i++) {
      final ang = i * (math.pi / 6.0) + progress * 0.6;
      final r0 = radius * 0.50;
      final r1 = radius * 1.22;
      canvas.drawLine(
        Offset(center.dx + math.cos(ang) * r0, center.dy + math.sin(ang) * r0),
        Offset(center.dx + math.cos(ang) * r1, center.dy + math.sin(ang) * r1),
        rayPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _EvoBurstPainter oldDelegate) =>
      oldDelegate.progress != progress;
}

/// Lightweight celebratory golden confetti rain for `_VictoryOverlay`.
class VictoryConfettiOverlay extends StatefulWidget {
  final bool enabled;

  const VictoryConfettiOverlay({super.key, required this.enabled});

  @override
  State<VictoryConfettiOverlay> createState() => _VictoryConfettiOverlayState();
}

class _VictoryConfettiOverlayState extends State<VictoryConfettiOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final List<_ConfettiPiece> _pieces;

  @override
  void initState() {
    super.initState();
    final rng = math.Random(2026);
    const palette = [
      AppPalette.gold,
      AppPalette.cyanEvo,
      AppPalette.emerald,
      Color(0xFFD9383A),
      Color(0xFFD65C92),
      Color(0xFF9E6BFF),
    ];
    _pieces = List.generate(
      40,
      (i) => _ConfettiPiece(
        xFrac: rng.nextDouble(),
        speed: 0.55 + rng.nextDouble() * 0.75,
        phase: rng.nextDouble(),
        swayAmp: 10.0 + rng.nextDouble() * 18.0,
        size: 5.5 + rng.nextDouble() * 4.5,
        color: palette[i % palette.length],
      ),
    );
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2800),
      animationBehavior: AnimationBehavior.preserve,
    );
    if (widget.enabled) {
      _ctrl.forward();
    }
  }

  @override
  void didUpdateWidget(covariant VictoryConfettiOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.enabled && !_ctrl.isAnimating && _ctrl.value == 0.0) {
      _ctrl.forward();
    } else if (!widget.enabled && _ctrl.isAnimating) {
      _ctrl.stop();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) {
      return const SizedBox.shrink();
    }
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (_, _) => CustomPaint(
          size: Size.infinite,
          painter: _ConfettiPainter(pieces: _pieces, t: _ctrl.value),
        ),
      ),
    );
  }
}

class _ConfettiPiece {
  final double xFrac;
  final double speed;
  final double phase;
  final double swayAmp;
  final double size;
  final Color color;

  const _ConfettiPiece({
    required this.xFrac,
    required this.speed,
    required this.phase,
    required this.swayAmp,
    required this.size,
    required this.color,
  });
}

class _ConfettiPainter extends CustomPainter {
  final List<_ConfettiPiece> pieces;
  final double t;

  const _ConfettiPainter({required this.pieces, required this.t});

  @override
  void paint(Canvas canvas, Size size) {
    final fadeOut = t > 0.78 ? ((1.0 - t) / 0.22).clamp(0.0, 1.0) : 1.0;
    if (fadeOut <= 0.01) return;
    final paint = Paint()..style = PaintingStyle.fill;
    for (final p in pieces) {
      final yNorm = (p.phase * 0.35 + t * p.speed);
      if (yNorm > 1.08) continue;
      final x = p.xFrac * size.width +
          math.sin((t * 2.5 + p.phase) * math.pi * 2) * p.swayAmp;
      final y = yNorm * (size.height + 24) - 18;
      paint.color = p.color.withValues(alpha: 0.90 * fadeOut);
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate((t * 4 + p.phase) * math.pi);
      canvas.drawRect(
        Rect.fromCenter(
          center: Offset.zero,
          width: p.size,
          height: p.size * 0.65,
        ),
        paint,
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _ConfettiPainter oldDelegate) =>
      oldDelegate.t != t;
}

class _EvoStarburstPainter extends CustomPainter {
  final double progress;
  final Color color;

  const _EvoStarburstPainter({required this.progress, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxR = math.max(size.width, size.height) * 0.62;
    final rot = progress * math.pi * 1.4;
    final paint = Paint()
      ..color = color.withValues(alpha: 0.11 + 0.08 * math.sin(progress * math.pi))
      ..style = PaintingStyle.fill;

    const rays = 12;
    const halfSpread = 0.085;
    for (var i = 0; i < rays; i++) {
      final a = rot + i * (2 * math.pi / rays);
      final path = Path()
        ..moveTo(center.dx, center.dy)
        ..lineTo(
          center.dx + math.cos(a - halfSpread) * maxR,
          center.dy + math.sin(a - halfSpread) * maxR,
        )
        ..lineTo(
          center.dx + math.cos(a + halfSpread) * maxR,
          center.dy + math.sin(a + halfSpread) * maxR,
        )
        ..close();
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _EvoStarburstPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.color != color;
}

class _PixelEnergyPedestalPainter extends CustomPainter {
  const _PixelEnergyPedestalPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final outer = Paint()..color = AppPalette.cyanEvo.withValues(alpha: 0.22);
    final mid = Paint()..color = AppPalette.cyanEvo.withValues(alpha: 0.44);
    final core = Paint()..color = const Color(0xBB9BEBFF);
    final rim = Paint()..color = AppPalette.cyanEvo;

    // Wide 3-tier stepped pixel ellipse energy platform beneath evolved Pokémon.
    canvas.drawRect(Rect.fromLTWH(w * 0.04, h * 0.38, w * 0.92, h * 0.34), outer);
    canvas.drawRect(Rect.fromLTWH(w * 0.14, h * 0.24, w * 0.72, h * 0.56), mid);
    canvas.drawRect(Rect.fromLTWH(w * 0.26, h * 0.36, w * 0.48, h * 0.30), core);
    canvas.drawRect(Rect.fromLTWH(w * 0.18, h * 0.18, w * 0.64, 2.2), rim);
    canvas.drawRect(Rect.fromLTWH(w * 0.18, h * 0.80, w * 0.64, 2.2), rim);
  }

  @override
  bool shouldRepaint(covariant _PixelEnergyPedestalPainter old) => false;
}

class _PixelStar extends StatelessWidget {
  final double size;
  final Color color;
  final Color glowColor;

  const _PixelStar({
    required this.size,
    required this.color,
    required this.glowColor,
  });

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(size),
      painter: _PixelStarPainter(color: color, glowColor: glowColor),
    );
  }
}

class _PixelStarPainter extends CustomPainter {
  final Color color;
  final Color glowColor;

  const _PixelStarPainter({required this.color, required this.glowColor});

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final outer = size.width * 0.50;
    final inner = size.width * 0.16;
    final path = Path()
      ..moveTo(cx, cy - outer)
      ..lineTo(cx + inner, cy - inner)
      ..lineTo(cx + outer, cy)
      ..lineTo(cx + inner, cy + inner)
      ..lineTo(cx, cy + outer)
      ..lineTo(cx - inner, cy + inner)
      ..lineTo(cx - outer, cy)
      ..lineTo(cx - inner, cy - inner)
      ..close();
    canvas.drawPath(
      path,
      Paint()
        ..color = glowColor.withValues(alpha: 0.45)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _PixelStarPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.glowColor != glowColor;
}
