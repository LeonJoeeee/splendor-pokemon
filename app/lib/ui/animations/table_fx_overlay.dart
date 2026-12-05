// Non-blocking 60fps tabletop animation overlay for Splendor: Pokémon.
//
// Guarantees:
// - Strictly IgnorePointer(ignoring: true): NEVER blocks thumb input on cards or Pokéballs.
// - Every transient AnimationController disposes immediately on completion, clearAll(), and dispose().
// - Caps concurrent FX items to keep frame times flat even during rapid 4P AI turns.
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

/// Smooth 3D Y-axis card-flip reveal when a new Pokémon refills a board slot.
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
      duration: const Duration(milliseconds: 280),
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
        final angle = (1.0 - t) * (math.pi * 0.42);
        return Transform(
          alignment: Alignment.center,
          transformHitTests: false,
          transform: Matrix4.identity()
            ..setEntry(3, 2, 0.0016)
            ..rotateY(angle),
          child: Opacity(
            opacity: _ctrl.value.clamp(0.15, 1.0),
            child: child,
          ),
        );
      },
    );
  }
}

class _ActiveFxItem {
  final int id;
  final AnimationController controller;
  final Widget Function(BuildContext context, double t, Size overlaySize)
      builder;

  _ActiveFxItem({
    required this.id,
    required this.controller,
    required this.builder,
  });
}

/// Full-bleed non-blocking overlay rendering flying cards, Pokéballs, evolution bursts,
/// and final-round shockwave banners above the tabletop.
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
  static const int _maxConcurrentFx = 16;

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
    required Widget Function(BuildContext context, double t, Size overlaySize)
        builder,
  }) {
    if (!mounted) return;
    while (_items.length >= _maxConcurrentFx) {
      final oldest = _items.removeAt(0);
      oldest.controller.dispose();
    }
    final id = _nextId++;
    final ctrl = AnimationController(vsync: this, duration: duration);
    final item = _ActiveFxItem(id: id, controller: ctrl, builder: builder);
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
          );
          if (ev.pointsGained > 0) {
            _spawnPopup(
              origin: Offset(end.dx, (end.dy - 24).clamp(48.0, size.height - 60)),
              text: '+${ev.pointsGained} 分',
              color: AppPalette.gold,
            );
          }
          // Prioritize Master Balls first when capping payment orbs to 5 so Legendary/Rare Master spends always show!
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
              delayFrac: i * 0.10,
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
            duration: const Duration(milliseconds: 390),
          );
          if (ev.gotMasterBall) {
            _spawnFlyingBall(
              start: _bankCenter(box, PayableToken.master, size),
              end: end,
              token: PayableToken.master,
              delayFrac: 0.14,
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
            duration: const Duration(milliseconds: 460),
          );
          _spawnPopup(
            origin: Offset(origin.dx, (origin.dy - 26).clamp(56.0, size.height - 64)),
            text: ev.vpGain > 0 ? '进化！+${ev.vpGain} 分' : '免费进化！',
            color: AppPalette.cyanEvo,
          );
        case TakeTokensFx():
          final dest = _playerCenter(box, ev.actorIndex, viewerIndex, size);
          final list = ev.tokens.take(4).toList();
          for (var i = 0; i < list.length; i++) {
            final tok = list[i];
            _spawnFlyingBall(
              start: _bankCenter(box, tok, size),
              end: dest,
              token: tok,
              delayFrac: i * 0.14,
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
        case FinalRoundFx():
          _spawnFinalRoundBanner(ev.triggeredByName);
        case TurnSwitchFx():
        case VictoryFx():
          break;
      }
    }
  }

  void _spawnFlyingCard({
    required Offset start,
    required Offset end,
    required CardDef? card,
    required Color glowColor,
    Duration duration = const Duration(milliseconds: 430),
  }) {
    final mid = Offset(
      (start.dx + end.dx) * 0.5 + (start.dx < end.dx ? 26.0 : -26.0),
      math.min(start.dy, end.dy) - 42.0,
    );
    _spawn(
      duration: duration,
      builder: (_, rawT, _) {
        final t = Curves.easeInOutCubic.transform(rawT);
        final pos = _quadBezier(start, mid, end, t);
        final scale = t < 0.35
            ? 0.92 + (t / 0.35) * 0.24
            : 1.16 - ((t - 0.35) / 0.65) * 0.56;
        final opacity = t > 0.80 ? (1.0 - (t - 0.80) / 0.20) : 1.0;
        final tilt = math.sin(t * math.pi) * (end.dx >= start.dx ? 0.12 : -0.12);
        return Positioned(
          left: pos.dx - 32,
          top: pos.dy - 42,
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
      (start.dx + end.dx) * 0.5 + ((token.index.isEven ? 1 : -1) * 24.0),
      math.min(start.dy, end.dy) - 34.0,
    );
    _spawn(
      duration: const Duration(milliseconds: 420),
      builder: (_, rawT, _) {
        if (rawT < delayFrac) return const SizedBox.shrink();
        final localT = ((rawT - delayFrac) / (1.0 - delayFrac)).clamp(0.0, 1.0);
        final t = Curves.easeOutCubic.transform(localT);
        final pos = _quadBezier(start, mid, end, t);
        final scale = 0.85 + math.sin(t * math.pi) * 0.35;
        final opacity = t > 0.82 ? (1.0 - (t - 0.82) / 0.18) : 1.0;
        return Positioned(
          left: pos.dx - 13,
          top: pos.dy - 13,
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
                  size: 26,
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
      duration: const Duration(milliseconds: 580),
      builder: (_, rawT, _) {
        final ringT = Curves.easeOutQuart.transform(rawT);
        final fade = rawT < 0.72 ? 1.0 : (1.0 - (rawT - 0.72) / 0.28);
        final radius = 16.0 + ringT * 52.0;
        return Positioned(
          left: origin.dx - 70,
          top: origin.dy - 70,
          width: 140,
          height: 140,
          child: Opacity(
            opacity: fade.clamp(0.0, 1.0),
            child: Stack(
              alignment: Alignment.center,
              children: [
                CustomPaint(
                  size: const Size(140, 140),
                  painter: _EvoBurstPainter(progress: ringT, radius: radius),
                ),
                AnimatedOpacity(
                  opacity: rawT < 0.45 ? 1.0 : 0.0,
                  duration: Duration.zero,
                  child: PokemonSprite(
                    dexId: fromCard.dexId,
                    nameZh: fromCard.nameZh,
                    accentColor: fromCard.bonus,
                    size: 36,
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
                    size: 46,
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
      duration: const Duration(milliseconds: 760),
      builder: (_, rawT, size) {
        final rise = Curves.easeOutCubic.transform(rawT) * 38.0;
        final opacity = rawT < 0.15
            ? rawT / 0.15
            : rawT > 0.70
                ? (1.0 - (rawT - 0.70) / 0.30)
                : 1.0;
        final left = (origin.dx - 54).clamp(8.0, size.width - 116.0);
        return Positioned(
          left: left,
          top: (origin.dy - rise).clamp(24.0, size.height - 48.0),
          width: 108,
          child: Opacity(
            opacity: opacity.clamp(0.0, 1.0),
            child: Center(
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xE60B1120),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: color, width: 1.4),
                  boxShadow: [
                    BoxShadow(
                      color: color.withValues(alpha: 0.55),
                      blurRadius: 10,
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
      duration: const Duration(milliseconds: 1450),
      builder: (_, rawT, size) {
        final slideIn = rawT < 0.18
            ? Curves.easeOutBack.transform(rawT / 0.18)
            : rawT > 0.82
                ? 1.0 - Curves.easeInCubic.transform((rawT - 0.82) / 0.18)
                : 1.0;
        final pulse = 1.0 + 0.04 * math.sin(rawT * math.pi * 6);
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
                    colors: [Color(0xEE991B1B), Color(0xEED97706)],
                  ),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: AppPalette.gold, width: 1.8),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.deepOrangeAccent.withValues(alpha: 0.6),
                      blurRadius: 18,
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
                        '最终轮触发！$triggeredByName 已达 18 分',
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
      // Metallic card back for opponents' blind deck reserves (zero info leak!)
      return Container(
        width: 64,
        height: 84,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF1E3A8A), Color(0xFF312E81)],
          ),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: glowColor, width: 2),
          boxShadow: [
            BoxShadow(color: glowColor.withValues(alpha: 0.65), blurRadius: 12),
          ],
        ),
        alignment: Alignment.center,
        child: const Icon(Icons.catching_pokemon,
            color: AppPalette.gold, size: 30),
      );
    }
    final vis = visualOfColor(c.bonus);
    return Container(
      width: 64,
      height: 84,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppPalette.cardFace,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: glowColor, width: 2),
        boxShadow: [
          BoxShadow(color: glowColor.withValues(alpha: 0.65), blurRadius: 12),
        ],
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '${c.points}',
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFF0F172A),
                ),
              ),
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: vis.primary,
                ),
              ),
            ],
          ),
          Expanded(
            child: Center(
              child: PokemonSprite(
                dexId: c.dexId,
                nameZh: c.nameZh,
                accentColor: c.bonus,
                size: 38,
              ),
            ),
          ),
          Text(
            c.nameZh,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 8.5,
              fontWeight: FontWeight.w800,
              color: Color(0xFF1E293B),
            ),
          ),
        ],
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
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.4
      ..color = AppPalette.gold.withValues(alpha: (1.0 - progress).clamp(0.0, 1.0));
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
      Color(0xFFEF4444),
      Color(0xFFEC4899),
      Color(0xFFA855F7),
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
      duration: const Duration(milliseconds: 2600),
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
    if (!widget.enabled || (MediaQuery.maybeDisableAnimationsOf(context) ?? false)) {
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
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset.zero, width: p.size, height: p.size * 0.55),
          const Radius.circular(1.5),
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
