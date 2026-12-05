// Authentic 6-Pokéball custom painter (Poké / Great / Quick / Heal / Ultra / Master),
// compact MiniBallIcon for cards/trackers, and crisp retro CostPip / BonusBadge widgets.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../engine/types.dart';
import '../theme.dart';

class PokeBallOrb extends StatelessWidget {
  final PayableToken token;
  final double size;
  final int? count;
  final int? selectedBadge;
  final bool selected;
  final bool enabled;
  final VoidCallback? onTap;

  const PokeBallOrb({
    super.key,
    required this.token,
    this.size = 44,
    this.count,
    this.selectedBadge,
    this.selected = false,
    this.enabled = true,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isEmpty = count != null && count! <= 0;
    final opacity = (!enabled || isEmpty) ? 0.36 : 1.0;

    final orb = SizedBox.square(
      dimension: size,
      child: AnimatedScale(
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOutCubic,
        scale: selected ? 1.10 : 1.0,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          transform: Matrix4.translationValues(0, selected ? -7 : 0, 0),
          decoration: BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: [
          if (selected)
            BoxShadow(
              color: AppPalette.gold.withValues(alpha: 0.72),
              blurRadius: 8,
              spreadRadius: 1,
            )
          else
            const BoxShadow(
              color: Color(0x99060E0B),
              offset: Offset(0, 2.5),
              blurRadius: 0,
            ),
        ],
      ),
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          Opacity(
            opacity: opacity,
            child: CustomPaint(
              size: Size.square(size),
              painter: _PokeBallPainter(
                token: token,
                selected: selected,
                detailed: size >= 24,
              ),
            ),
          ),
          if (count != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: const Color(0xEB0B1612),
                borderRadius: BorderRadius.circular(5),
                border: Border.all(
                  color: selected ? AppPalette.gold : const Color(0x99FAF5E4),
                  width: selected ? 1.5 : 0.9,
                ),
              ),
              child: Text(
                '$count',
                style: TextStyle(
                  fontSize: size * 0.28,
                  fontWeight: FontWeight.w800,
                  color: isEmpty ? Colors.white54 : AppPalette.cardFace,
                  height: 1.05,
                ),
              ),
            ),
          if (selectedBadge != null && selectedBadge! > 0)
            Positioned(
              top: -5,
              right: -5,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 1),
                decoration: BoxDecoration(
                  color: AppPalette.gold,
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: AppPalette.borderPixel, width: 1.4),
                ),
                child: Text(
                  '+$selectedBadge',
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    color: AppPalette.inkDark,
                    height: 1.1,
                  ),
                ),
              ),
            ),
        ],
      ),
      ),
      ),
    );

    if (onTap == null) return orb;
    return GestureDetector(
      onTap: enabled && !isEmpty ? onTap : null,
      behavior: HitTestBehavior.opaque,
      child: orb,
    );
  }
}

/// Crisp, zero-margin miniature Pokéball icon for card headers, cost columns,
/// evolution badges, and opponent action callouts.
class MiniBallIcon extends StatelessWidget {
  final PayableToken token;
  final double size;
  final bool withHalo;

  const MiniBallIcon({
    super.key,
    required this.token,
    this.size = 14,
    this.withHalo = false,
  });

  factory MiniBallIcon.fromColor(
    BallColor color, {
    Key? key,
    double size = 14,
    bool withHalo = false,
  }) {
    return MiniBallIcon(
      key: key,
      token: PayableToken.fromBallColor(color),
      size: size,
      withHalo: withHalo,
    );
  }

  @override
  Widget build(BuildContext context) {
    final painted = CustomPaint(
      size: Size.square(size),
      painter: _PokeBallPainter(
        token: token,
        selected: false,
        detailed: size >= 13,
      ),
    );
    if (!withHalo) return painted;
    return Container(
      width: size + 2.5,
      height: size + 2.5,
      alignment: Alignment.center,
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        color: Color(0xEEFAF5E4),
      ),
      child: painted,
    );
  }
}

class _PokeBallPainter extends CustomPainter {
  final PayableToken token;
  final bool selected;
  final bool detailed;

  const _PokeBallPainter({
    required this.token,
    required this.selected,
    required this.detailed,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final center = Offset(w / 2, h / 2);
    final radius = math.min(w, h) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);
    final vis = visualOfToken(token);

    canvas.save();
    canvas.clipPath(Path()..addOval(rect));

    // Bottom hemisphere (ivory parchment for most balls; blush-pink for Heal Ball).
    final bottomColor = token == PayableToken.pink
        ? const Color(0xFFFDE4F0)
        : const Color(0xFFF5F1E6);
    canvas.drawRect(
      Rect.fromLTWH(0, h * 0.50, w, h * 0.52),
      Paint()..color = bottomColor,
    );

    // Top hemisphere base fill with crisp retro shading.
    final topPaint = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.32, -0.45),
        radius: 0.92,
        colors: [vis.light, vis.primary],
      ).createShader(rect);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, w, h * 0.52),
      topPaint,
    );

    // Authentic distinctive markings per Pokéball species (matching physical cards).
    switch (token) {
      case PayableToken.red:
        // Classic Poké Ball: glossy crimson dome + crisp highlight dot.
        break;
      case PayableToken.blue:
        // Great Ball: twin angled crimson wing stripes on left & right shoulders.
        final stripe = Paint()
          ..color = const Color(0xFFE03A3E)
          ..style = PaintingStyle.fill;
        final leftWing = Path()
          ..moveTo(w * 0.04, h * 0.24)
          ..lineTo(w * 0.34, h * 0.08)
          ..lineTo(w * 0.40, h * 0.20)
          ..lineTo(w * 0.12, h * 0.37)
          ..close();
        final rightWing = Path()
          ..moveTo(w * 0.96, h * 0.24)
          ..lineTo(w * 0.66, h * 0.08)
          ..lineTo(w * 0.60, h * 0.20)
          ..lineTo(w * 0.88, h * 0.37)
          ..close();
        canvas.drawPath(leftWing, stripe);
        canvas.drawPath(rightWing, stripe);
      case PayableToken.yellow:
        // Quick Ball: dominant sunny-yellow dome with subtle azure side accents
        // so yellow stays 100% distinct from dark Ultra Ball even at 10px card size.
        if (detailed) {
          final azure = Paint()..color = const Color(0xFF2B7CE9);
          canvas.drawOval(
            Rect.fromCenter(
              center: Offset(w * 0.13, h * 0.35),
              width: w * 0.22,
              height: h * 0.22,
            ),
            azure,
          );
          canvas.drawOval(
            Rect.fromCenter(
              center: Offset(w * 0.87, h * 0.35),
              width: w * 0.22,
              height: h * 0.22,
            ),
            azure,
          );
          canvas.drawRect(
            Rect.fromLTWH(w * 0.38, 0, w * 0.24, h * 0.50),
            Paint()..color = const Color(0xFFFFE14D),
          );
        } else {
          // Ultra-crisp sunny yellow fill for tiny 9–12px cost/evo icons.
          canvas.drawRect(
            Rect.fromLTWH(0, 0, w, h * 0.52),
            Paint()..color = const Color(0xFFF6C61E),
          );
          canvas.drawCircle(
            Offset(w * 0.16, h * 0.34),
            w * 0.10,
            Paint()..color = const Color(0xFF2B7CE9),
          );
          canvas.drawCircle(
            Offset(w * 0.84, h * 0.34),
            w * 0.10,
            Paint()..color = const Color(0xFF2B7CE9),
          );
        }
      case PayableToken.pink:
        // Heal Ball: warm pastel-pink dome with golden-yellow upper crest arc.
        final goldArc = Paint()
          ..color = const Color(0xFFF8D24C)
          ..style = PaintingStyle.stroke
          ..strokeWidth = (w * 0.12).clamp(1.3, 4.8);
        canvas.drawArc(
          Rect.fromCircle(center: Offset(w * 0.5, h * 0.48), radius: radius * 0.72),
          -math.pi * 0.82,
          math.pi * 0.64,
          false,
          goldArc,
        );
      case PayableToken.black:
        // Ultra Ball: deep obsidian charcoal dome with sleek golden U/H arch.
        canvas.drawRect(
          Rect.fromLTWH(0, 0, w, h * 0.52),
          Paint()..color = const Color(0xFF1F252F),
        );
        final goldPaint = Paint()
          ..color = const Color(0xFFF2C220)
          ..style = PaintingStyle.fill;
        if (detailed) {
          canvas.drawRect(
            Rect.fromLTWH(w * 0.24, 0, w * 0.13, h * 0.45),
            goldPaint,
          );
          canvas.drawRect(
            Rect.fromLTWH(w * 0.63, 0, w * 0.13, h * 0.45),
            goldPaint,
          );
          canvas.drawRect(
            Rect.fromLTWH(w * 0.24, h * 0.10, w * 0.52, h * 0.12),
            goldPaint,
          );
        } else {
          // Subtle sleek gold cap at tiny sizes so Ultra Ball reads unmistakably BLACK.
          canvas.drawRect(
            Rect.fromLTWH(w * 0.33, h * 0.08, w * 0.34, h * 0.14),
            goldPaint,
          );
        }
      case PayableToken.master:
        // Master Ball: twin rose-magenta bumps + white pixel "M" on larger orbs.
        final accent = Paint()..color = const Color(0xFFEA5BB8);
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset(w * 0.21, h * 0.24),
            width: w * 0.27,
            height: h * 0.19,
          ),
          accent,
        );
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset(w * 0.79, h * 0.24),
            width: w * 0.27,
            height: h * 0.19,
          ),
          accent,
        );
        if (detailed) {
          final mStroke = Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = (w * 0.075).clamp(1.2, 2.8)
            ..strokeCap = StrokeCap.square
            ..strokeJoin = StrokeJoin.miter;
          final mPath = Path()
            ..moveTo(w * 0.37, h * 0.36)
            ..lineTo(w * 0.37, h * 0.16)
            ..lineTo(w * 0.50, h * 0.28)
            ..lineTo(w * 0.63, h * 0.16)
            ..lineTo(w * 0.63, h * 0.36);
          canvas.drawPath(mPath, mStroke);
        }
    }

    // Subtle crisp pixel specular dot on upper-left shoulder.
    if (detailed) {
      canvas.drawCircle(
        Offset(w * 0.30, h * 0.22),
        (radius * 0.11).clamp(1.0, 3.2),
        Paint()..color = Colors.white.withValues(alpha: 0.42),
      );
    }

    // Center dark belt.
    final bandHeight = (h * 0.15).clamp(1.8, 6.5);
    canvas.drawRect(
      Rect.fromLTWH(0, center.dy - bandHeight / 2, w, bandHeight),
      Paint()..color = AppPalette.inkDark,
    );

    // Center button ring + ivory core.
    canvas.drawCircle(
      center,
      radius * 0.31,
      Paint()..color = AppPalette.inkDark,
    );
    canvas.drawCircle(
      center,
      radius * 0.19,
      Paint()..color = const Color(0xFFFAF7EE),
    );
    if (detailed) {
      canvas.drawCircle(
        center,
        radius * 0.10,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8
          ..color = const Color(0x5519221F),
      );
    }

    canvas.restore();

    // Crisp outer rim.
    canvas.drawCircle(
      center,
      radius - 0.8,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = selected ? 2.4 : (w >= 24 ? 1.5 : 1.0)
        ..color = selected ? AppPalette.gold : AppPalette.borderPixel,
    );
  }

  @override
  bool shouldRepaint(covariant _PokeBallPainter old) =>
      old.token != token || old.selected != selected || old.detailed != detailed;
}

/// Crisp retro cost pill pairing an authentic MiniBallIcon with its numeric count.
class CostPip extends StatelessWidget {
  final PayableToken token;
  final int amount;
  final double size;
  final bool coveredByBonus;

  const CostPip({
    super.key,
    required this.token,
    required this.amount,
    this.size = 16,
    this.coveredByBonus = false,
  });

  @override
  Widget build(BuildContext context) {
    final vis = visualOfToken(token);
    final isMaster = token == PayableToken.master;
    final compact = size <= 15;
    return Container(
      height: size,
      padding: EdgeInsets.symmetric(horizontal: compact ? 3 : 5),
      decoration: BoxDecoration(
        color: coveredByBonus
            ? const Color(0xFFD6F7E8)
            : isMaster
                ? const Color(0xFF3A1D66)
                : const Color(0xF5FAF5E4),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: coveredByBonus
              ? const Color(0xFF1E9B70)
              : isMaster
                  ? AppPalette.legendaryAccent
                  : vis.dark.withValues(alpha: 0.72),
          width: isMaster ? 1.1 : 0.9,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          MiniBallIcon(token: token, size: (size * 0.68).clamp(9.5, 16.0)),
          SizedBox(width: compact ? 2 : 3),
          Text(
            '$amount',
            style: TextStyle(
              fontSize: (size * 0.66).clamp(9.0, 14.0),
              fontWeight: FontWeight.w900,
              color: coveredByBonus
                  ? const Color(0xFF0E684A)
                  : isMaster
                      ? Colors.white
                      : AppPalette.inkDark,
              height: 1.0,
            ),
          ),
        ],
      ),
    );
  }
}

/// Retro permanent-discount badge pairing authentic MiniBallIcon(s) with +amount.
class BonusBadge extends StatelessWidget {
  final BallColor color;
  final int amount;
  final double fontSize;

  const BonusBadge({
    super.key,
    required this.color,
    required this.amount,
    this.fontSize = 10,
  });

  @override
  Widget build(BuildContext context) {
    final vis = visualOfColor(color);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1.5),
      decoration: BoxDecoration(
        color: vis.primary,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: AppPalette.borderPixel, width: 0.9),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          MiniBallIcon.fromColor(
            color,
            size: (fontSize + 1.5).clamp(9.5, 15.0),
            withHalo: true,
          ),
          const SizedBox(width: 2.5),
          Text(
            '+$amount',
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: FontWeight.w900,
              color: vis.onColor,
              height: 1.05,
            ),
          ),
        ],
      ),
    );
  }
}
