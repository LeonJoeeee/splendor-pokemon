// Non-blocking 60fps tabletop animation overlay for Splendor: Pokémon.
//
// Guarantees:
// - Strictly IgnorePointer(ignoring: true): NEVER blocks thumb input on cards or Pokéballs.
// - Every transient AnimationController disposes immediately on completion, clearAll(), and dispose().
// - Caps concurrent FX items & deduplicates per-seat callout slots so animations never pile up.
// - Deliberate, readable tabletop timings (~1.8-2.0x slower than early prototype) plus
//   classic Pokémon double-border RPG Opponent Action Callout bubbles directly below acting seats.
// - Respects both user animation toggle (`TableFxPrefs.animationsEnabled`) and OS Reduce Motion.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../engine/engine.dart';
import '../theme.dart';
import '../widgets/pokeball_widget.dart';
import '../widgets/pokemon_sprite.dart';
import 'table_fx_events.dart';

/// Persisted user preference for tabletop FX animations.
class TableFxPrefs {
  TableFxPrefs._();

  static const String _kPrefAnimations = 'pref_table_animations';
  static final ValueNotifier<bool> animationsEnabled = ValueNotifier<bool>(true);
  static bool _loaded = false;

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      animationsEnabled.value = prefs.getBool(_kPrefAnimations) ?? true;
    } catch (_) {
      animationsEnabled.value = true;
    }
  }

  static Future<void> setEnabled(bool value) async {
    animationsEnabled.value = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kPrefAnimations, value);
    } catch (_) {}
  }
}

/// Maps semantic tabletop anchor IDs to GlobalKeys for accurate screen-space FX trajectories.
class TableAnchorRegistry {
  final Map<String, GlobalKey> _keys = {};

  GlobalKey keyFor(String anchorId) =>
      _keys.putIfAbsent(anchorId, () => GlobalKey(debugLabel: 'fx_$anchorId'));

  Offset? centerIn(RenderBox overlayBox, String anchorId) {
    final ctx = _keys[anchorId]?.currentContext;
    if (ctx == null) return null;
    final ro = ctx.findRenderObject();
    if (ro is! RenderBox || !ro.hasSize || !ro.attached) return null;
    final globalCenter = ro.localToGlobal(ro.size.center(Offset.zero));
    return overlayBox.globalToLocal(globalCenter);
  }
}

/// Controller connecting `GameScreen` state transitions to `TableFxOverlay`.
class TableFxController {
  void Function(List<TableFxEvent> events, int? viewerIndex)? _onEmit;
  VoidCallback? _onClear;

  int activeCountForTest = 0;

  void emit(List<TableFxEvent> events, {required int? viewerIndex}) {
    if (events.isEmpty) return;
    _onEmit?.call(events, viewerIndex);
  }

  void clearAll() {
    _onClear?.call();
  }
}

/// Smooth, legible 3D Y-axis card-flip reveal when a new Pokémon refills a board slot.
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
      duration: const Duration(milliseconds: 540),
      value: 1.0,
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
        final t = Curves.easeOutBack.transform(_ctrl.value.clamp(0.0, 1.0));
        final angle = (1.0 - t) * (math.pi * 0.44);
        return Transform(
          alignment: Alignment.center,
          transformHitTests: false,
          transform: Matrix4.identity()
            ..setEntry(3, 2, 0.0016)
            ..rotateY(angle),
          child: Opacity(
            opacity: _ctrl.value.clamp(0.18, 1.0),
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

/// Full-bleed non-blocking overlay rendering flying cards, Pokéballs, evolution bursts,
/// retro RPG opponent action callouts, and final-round shockwave banners.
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
  static const int _maxConcurrentFx = 18;

  final GlobalKey _overlayKey = GlobalKey();
  final List<_ActiveFxItem> _items = [];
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
      oldWidget.controller._onEmit = null;
      oldWidget.controller._onClear = null;
      _attachController(widget.controller);
    }
  }

  void _attachController(TableFxController ctrl) {
    ctrl._onEmit = _handleEvents;
    ctrl._onClear = _clearAll;
  }

  void _clearAll() {
    for (final item in _items) {
      item.controller.dispose();
    }
    _items.clear();
    widget.controller.activeCountForTest = 0;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller._onEmit = null;
    widget.controller._onClear = null;
    for (final item in _items) {
      item.controller.dispose();
    }
    _items.clear();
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
    // Deduplicate single-slot animations (e.g. opponent action callout bubbles per seat).
    if (slotTag != null) {
      for (var i = _items.length - 1; i >= 0; i--) {
        if (_items[i].slotTag == slotTag) {
          _items[i].controller.dispose();
          _items.removeAt(i);
        }
      }
    }
    while (_items.length >= _maxConcurrentFx) {
      final oldest = _items.removeAt(0);
      oldest.controller.dispose();
    }
    final id = _nextId++;
    final ctrl = AnimationController(vsync: this, duration: duration);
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
        ctrl.dispose();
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

  String _actorLabel(String rawName, int actorIndex) =>
      rawName.isNotEmpty ? rawName : '玩家${actorIndex + 1}';

  void _handleEvents(List<TableFxEvent> events, int? viewerIndex) {
    if (!mounted) return;
    if (!TableFxPrefs.animationsEnabled.value) return;
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return;

    final ro = _overlayKey.currentContext?.findRenderObject();
    final box = (ro is RenderBox && ro.hasSize && ro.attached) ? ro : null;
    final size = box?.size ?? MediaQuery.sizeOf(context);

    for (final ev in events) {
      switch (ev) {
        case BuyCardFx():
          final start = ev.boardSlot != null
              ? _resolveOrFallback(
                  box, ev.boardSlot!.anchorId, const Offset(0.5, 0.45), size)
              : _playerCenter(box, ev.actorIndex, viewerIndex, size);
          final end = _playerCenter(box, ev.actorIndex, viewerIndex, size);
          _spawnFlyingCard(
            start: start,
            end: end,
            card: ev.card,
            glowColor: AppPalette.gold,
            duration: const Duration(milliseconds: 880),
          );
          if (ev.pointsGained > 0) {
            _spawnPopup(
              origin: Offset(end.dx, (end.dy - 24).clamp(48.0, size.height - 60)),
              text: '+${ev.pointsGained} 分',
              color: AppPalette.gold,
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
          // Prioritize Master Balls first when capping payment orbs to 5.
          final masters =
              ev.paidTokens.where((t) => t == PayableToken.master);
          final colored =
              ev.paidTokens.where((t) => t != PayableToken.master);
          final payList = [...masters, ...colored].take(5).toList();
          for (var i = 0; i < payList.length; i++) {
            final tok = payList[i];
            _spawnFlyingBall(
              start: end,
              end: _bankCenter(box, tok, size),
              token: tok,
              delayFrac: i * 0.09,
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
          final end = _playerCenter(box, ev.actorIndex, viewerIndex, size);
          _spawnFlyingCard(
            start: start,
            end: end,
            card: ev.card,
            glowColor: visualOfToken(PayableToken.master).primary,
            duration: const Duration(milliseconds: 820),
          );
          if (ev.gotMasterBall) {
            _spawnFlyingBall(
              start: _bankCenter(box, PayableToken.master, size),
              end: end,
              token: PayableToken.master,
              delayFrac: 0.14,
            );
          }
          if (_isOpponent(ev.actorIndex, viewerIndex)) {
            _spawnOpponentCallout(
              actorIndex: ev.actorIndex,
              anchor: end,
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
              : _playerCenter(box, ev.actorIndex, viewerIndex, size);
          final dest = _playerCenter(box, ev.actorIndex, viewerIndex, size);
          _spawnEvolutionBurst(
            origin: origin,
            fromCard: ev.fromCard,
            toCard: ev.toCard,
          );
          _spawnFlyingCard(
            start: origin,
            end: dest,
            card: ev.toCard,
            glowColor: AppPalette.cyanEvo,
            duration: const Duration(milliseconds: 920),
          );
          _spawnPopup(
            origin: Offset(origin.dx, (origin.dy - 26).clamp(56.0, size.height - 64)),
            text: ev.vpGain > 0 ? '进化! +${ev.vpGain}分' : '免费进化!',
            color: AppPalette.cyanEvo,
          );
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
          final dest = _playerCenter(box, ev.actorIndex, viewerIndex, size);
          final list = ev.tokens.take(4).toList();
          for (var i = 0; i < list.length; i++) {
            final tok = list[i];
            _spawnFlyingBall(
              start: _bankCenter(box, tok, size),
              end: dest,
              token: tok,
              delayFrac: i * 0.13,
            );
          }
          if (_isOpponent(ev.actorIndex, viewerIndex)) {
            _spawnOpponentCallout(
              actorIndex: ev.actorIndex,
              anchor: dest,
              accent: AppPalette.emerald,
              actorName: _actorLabel(ev.actorName, ev.actorIndex),
              verb: '拿取',
              tokens: list,
            );
          }
        case DiscardTokensFx():
          final src = _playerCenter(box, ev.actorIndex, viewerIndex, size);
          final list = ev.tokens.take(4).toList();
          for (var i = 0; i < list.length; i++) {
            final tok = list[i];
            _spawnFlyingBall(
              start: src,
              end: _bankCenter(box, tok, size),
              token: tok,
              delayFrac: i * 0.12,
            );
          }
          if (_isOpponent(ev.actorIndex, viewerIndex)) {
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
        case VictoryFx():
          break;
      }
    }
  }

  /// Classic Pokémon RPG double-border speech callout anchored cleanly beneath
  /// the acting opponent's top HUD card so human players always see what AI did.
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
        final enter = rawT < 0.14
            ? Curves.easeOutBack.transform(rawT / 0.14)
            : rawT > 0.84
                ? 1.0 - Curves.easeInCubic.transform((rawT - 0.84) / 0.16)
                : 1.0;
        const maxBubbleW = 210.0;
        final desiredLeft = anchor.dx - maxBubbleW / 2;
        final clampedLeft = desiredLeft
            .clamp(8.0, math.max(8.0, size.width - maxBubbleW - 8.0))
            .toDouble();
        final topY = (anchor.dy + 34.0).clamp(58.0, size.height * 0.34).toDouble();

        return Positioned(
          key: Key('opp_callout_$actorIndex'),
          left: clampedLeft,
          top: topY - (1.0 - enter.clamp(0.0, 1.0)) * 8.0,
          width: maxBubbleW,
          child: Opacity(
            opacity: enter.clamp(0.0, 1.0),
            child: Center(
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  color: AppPalette.cardFace,
                  borderRadius: BorderRadius.circular(7),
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
                      height: 18,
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
                        size: 22,
                      ),
                      const SizedBox(width: 5),
                    ],
                    Flexible(
                      child: Text(
                        '▶ $actorName $verb',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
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
                        MiniBallIcon(token: tokens[i], size: 15),
                      ],
                    ],
                    if (badgeText != null) ...[
                      const SizedBox(width: 5),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: accent,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          badgeText,
                          style: const TextStyle(
                            fontSize: 9.5,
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
    Duration duration = const Duration(milliseconds: 880),
  }) {
    final mid = Offset(
      (start.dx + end.dx) * 0.5 + (start.dx < end.dx ? 28.0 : -28.0),
      math.min(start.dy, end.dy) - 48.0,
    );
    _spawn(
      duration: duration,
      builder: (_, rawT, _) {
        // First 22% of flight lifts & showcases the card right at its slot so
        // the player clearly identifies which Pokémon was captured/reserved!
        const liftFrac = 0.22;
        final Offset pos;
        final double scale;
        final double tilt;
        if (rawT < liftFrac) {
          final lt = Curves.easeOutBack.transform(rawT / liftFrac);
          pos = Offset(start.dx, start.dy - 14.0 * lt);
          scale = 0.96 + 0.26 * lt;
          tilt = 0.0;
        } else {
          final ft = Curves.easeInOutCubic
              .transform(((rawT - liftFrac) / (1.0 - liftFrac)).clamp(0.0, 1.0));
          final liftedStart = Offset(start.dx, start.dy - 14.0);
          pos = _quadBezier(liftedStart, mid, end, ft);
          scale = 1.22 - ft * 0.58;
          tilt =
              math.sin(ft * math.pi) * (end.dx >= start.dx ? 0.11 : -0.11);
        }
        final opacity = rawT > 0.84 ? (1.0 - (rawT - 0.84) / 0.16) : 1.0;
        return Positioned(
          left: pos.dx - 38,
          top: pos.dy - 51,
          child: Opacity(
            opacity: opacity.clamp(0.0, 1.0),
            child: Transform.rotate(
              angle: tilt,
              child: Transform.scale(
                scale: scale,
                child: _MiniFlightCard(card: card, glowColor: glowColor),
              ),
            ),
          ),
        );
      },
    );
  }

  void _spawnFlyingBall({
    required Offset start,
    required Offset end,
    required PayableToken token,
    required double delayFrac,
  }) {
    final mid = Offset(
      (start.dx + end.dx) * 0.5 + ((token.index.isEven ? 1 : -1) * 26.0),
      math.min(start.dy, end.dy) - 38.0,
    );
    _spawn(
      duration: const Duration(milliseconds: 800),
      builder: (_, rawT, _) {
        if (rawT < delayFrac) return const SizedBox.shrink();
        final localT = ((rawT - delayFrac) / (1.0 - delayFrac)).clamp(0.0, 1.0);
        final t = Curves.easeOutCubic.transform(localT);
        final pos = _quadBezier(start, mid, end, t);
        final scale = 0.88 + math.sin(t * math.pi) * 0.36;
        final opacity = t > 0.84 ? (1.0 - (t - 0.84) / 0.16) : 1.0;
        return Positioned(
          left: pos.dx - 15,
          top: pos.dy - 15,
          child: Opacity(
            opacity: opacity.clamp(0.0, 1.0),
            child: Transform.scale(
              scale: scale,
              child: Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: visualOfToken(token).primary.withValues(alpha: 0.65),
                      blurRadius: 8,
                    ),
                  ],
                ),
                child: PokeBallOrb(
                  token: token,
                  size: 30,
                  enabled: true,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _spawnEvolutionBurst({
    required Offset origin,
    required CardDef fromCard,
    required CardDef toCard,
  }) {
    _spawn(
      duration: const Duration(milliseconds: 1150),
      builder: (_, rawT, _) {
        final ringT = Curves.easeOutQuart.transform(rawT);
        final fade = rawT < 0.76 ? 1.0 : (1.0 - (rawT - 0.76) / 0.24);
        final radius = 18.0 + ringT * 58.0;
        return Positioned(
          left: origin.dx - 76,
          top: origin.dy - 76,
          width: 152,
          height: 152,
          child: Opacity(
            opacity: fade.clamp(0.0, 1.0),
            child: Stack(
              alignment: Alignment.center,
              children: [
                CustomPaint(
                  size: const Size(152, 152),
                  painter: _EvoBurstPainter(progress: ringT, radius: radius),
                ),
                AnimatedOpacity(
                  opacity: rawT < 0.44 ? 1.0 : 0.0,
                  duration: Duration.zero,
                  child: PokemonSprite(
                    dexId: fromCard.dexId,
                    nameZh: fromCard.nameZh,
                    accentColor: fromCard.bonus,
                    size: 40,
                  ),
                ),
                Transform.scale(
                  scale: rawT < 0.42
                      ? 0.01
                      : Curves.elasticOut
                          .transform(((rawT - 0.42) / 0.58).clamp(0.0, 1.0)),
                  child: PokemonSprite(
                    dexId: toCard.dexId,
                    nameZh: toCard.nameZh,
                    accentColor: toCard.bonus,
                    size: 52,
                  ),
                ),
              ],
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
      duration: const Duration(milliseconds: 1300),
      builder: (_, rawT, size) {
        final rise = Curves.easeOutCubic.transform(rawT) * 44.0;
        final opacity = rawT < 0.14
            ? rawT / 0.14
            : rawT > 0.76
                ? (1.0 - (rawT - 0.76) / 0.24)
                : 1.0;
        final left = (origin.dx - 60).clamp(8.0, size.width - 128.0);
        return Positioned(
          left: left,
          top: (origin.dy - rise).clamp(24.0, size.height - 48.0),
          width: 120,
          child: Opacity(
            opacity: opacity.clamp(0.0, 1.0),
            child: Center(
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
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
                    fontSize: 12.5,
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
      builder: (_, rawT, size) {
        final slideIn = rawT < 0.16
            ? Curves.easeOutBack.transform(rawT / 0.16)
            : rawT > 0.84
                ? 1.0 - Curves.easeInCubic.transform((rawT - 0.84) / 0.16)
                : 1.0;
        final pulse = 1.0 + 0.035 * math.sin(rawT * math.pi * 6);
        return Positioned(
          top: size.height * 0.24 - (1.0 - slideIn) * 28,
          left: 24,
          right: 24,
          child: Opacity(
            opacity: slideIn.clamp(0.0, 1.0),
            child: Transform.scale(
              scale: pulse,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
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
                    const Icon(Icons.bolt_rounded,
                        color: AppPalette.gold, size: 22),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        '最终轮触发! $triggeredByName 已达 18 分',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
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
      key: _overlayKey,
      child: IgnorePointer(
        ignoring: true,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final size = constraints.biggest;
            return Stack(
              clipBehavior: Clip.none,
              children: [
                for (final item in _items)
                  AnimatedBuilder(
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

class _MiniFlightCard extends StatelessWidget {
  final CardDef? card;
  final Color glowColor;

  const _MiniFlightCard({required this.card, required this.glowColor});

  @override
  Widget build(BuildContext context) {
    final c = card;
    if (c == null) {
      // Classic Poké-tabletop card back for opponents' blind deck reserves (zero info leak!).
      return Container(
        width: 76,
        height: 102,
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
        child: const PokeBallOrb(token: PayableToken.red, size: 34),
      );
    }
    final vis = visualOfColor(c.bonus);
    return Container(
      width: 76,
      height: 102,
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
              height: 19,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              color: vis.primary,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    c.points > 0 ? '${c.points}' : '',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      color: Colors.white,
                    ),
                  ),
                  MiniBallIcon.fromColor(c.bonus, size: 12, withHalo: true),
                ],
              ),
            ),
            Expanded(
              child: Center(
                child: PokemonSprite(
                  dexId: c.dexId,
                  nameZh: c.nameZh,
                  accentColor: c.bonus,
                  size: 46,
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
                style: const TextStyle(
                  fontSize: 9.5,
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
    final ringPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (1.0 - progress) * 5.0 + 1.5
      ..color = Color.lerp(AppPalette.cyanEvo, AppPalette.gold, progress)!
          .withValues(alpha: (1.0 - progress * 0.75).clamp(0.0, 1.0));
    canvas.drawCircle(center, radius, ringPaint);

    final rayPaint = Paint()
      ..strokeCap = StrokeCap.square
      ..strokeWidth = 2.6
      ..color =
          AppPalette.gold.withValues(alpha: (1.0 - progress).clamp(0.0, 1.0));
    for (var i = 0; i < 8; i++) {
      final ang = i * (math.pi / 4.0) + progress * 0.5;
      final r0 = radius * 0.55;
      final r1 = radius * 1.18;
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
      34,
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
    if (!widget.enabled ||
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false)) {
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
