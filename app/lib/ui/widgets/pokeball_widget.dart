// Authentic 6-Pokéball custom painter with high-contrast, zero-cross-color markings:
// - Red (Poké Ball): vivid scarlet dome + gloss arc over pure ivory bottom.
// - Blue (Great Ball): cobalt dome + icy-white twin angled wings (zero red bleed).
// - Yellow (Quick Ball): radiant golden-canary dome + cream/amber X-crest (zero blue).
// - Pink (Heal Ball): bright sakura-pink dome + pearl-white ribbons + blush bottom (clear from red).
// - Black (Ultra Ball): deep obsidian dome + sleek iconic gold H-stripe (obsidian dominant).
// - Master Ball: royal amethyst dome + soft orchid-violet shoulder pads + crisp white "M".
// Includes compact MiniBallIcon for cards/trackers and crisp retro CostPip / BonusBadge widgets.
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
        detailed: size >= 20,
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

    canvas.save();
    canvas.clipPath(Path()..addOval(rect));

    // Bottom hemisphere: crisp ivory for most balls; soft sakura-blush for Pink
    // (Heal Ball) to maximize instant visual separation from Scarlet Red even at 10px!
    final bottomColor = token == PayableToken.pink
        ? const Color(0xFFFFE1F2)
        : const Color(0xFFF6F2E8);
    canvas.drawRect(
      Rect.fromLTWH(0, h * 0.50, w, h * 0.52),
      Paint()..color = bottomColor,
    );

    // Distinct, well-separated base hue per ball type.
    final (Color topLight, Color topPrimary) = switch (token) {
      PayableToken.red => (const Color(0xFFFF594F), const Color(0xFFD11B1B)),
      PayableToken.blue => (const Color(0xFF56A4FF), const Color(0xFF1A64CC)),
      PayableToken.yellow => (const Color(0xFFFFEE5C), const Color(0xFFE3A408)),
      PayableToken.pink => (const Color(0xFFFFB5E0), const Color(0xFFF063B3)),
      PayableToken.black => (const Color(0xFF3A4352), const Color(0xFF171C24)),
      PayableToken.master => (const Color(0xFFA268EE), const Color(0xFF662CB8)),
    };

    final topPaint = Paint();
    if (detailed) {
      topPaint.shader = RadialGradient(
        center: const Alignment(-0.32, -0.45),
        radius: 0.92,
        colors: [topLight, topPrimary],
      ).createShader(rect);
    } else {
      topPaint.color = token == PayableToken.yellow
          ? const Color(0xFFF6C618)
          : topPrimary;
    }
    canvas.drawRect(
      Rect.fromLTWH(0, 0, w, h * 0.52),
      topPaint,
    );

    // Sculpted iconic Poké Ball markings engineered strictly within non-conflicting
    // color families so every ball looks rich & authentic with ZERO pair confusion.
    switch (token) {
      case PayableToken.red:
        // Classic Poké Ball: crisp curved specular gloss sheen on deep scarlet dome.
        if (detailed) {
          canvas.drawArc(
            Rect.fromCircle(center: center, radius: radius * 0.72),
            -math.pi * 0.80,
            math.pi * 0.34,
            false,
            Paint()
              ..color = Colors.white.withValues(alpha: 0.28)
              ..style = PaintingStyle.stroke
              ..strokeWidth = (w * 0.065).clamp(1.2, 3.0)
              ..strokeCap = StrokeCap.round,
          );
        }
      case PayableToken.blue:
        // Great Ball: signature twin angled wings in icy sky-white (ZERO red bleed!).
        final wingFill = Paint()
          ..color = detailed ? const Color(0xFFE2F2FF) : const Color(0xFFCDE8FF)
          ..style = PaintingStyle.fill;
        final leftWing = Path()
          ..moveTo(w * 0.05, h * 0.26)
          ..lineTo(w * 0.33, h * 0.10)
          ..lineTo(w * 0.39, h * 0.21)
          ..lineTo(w * 0.13, h * 0.37)
          ..close();
        final rightWing = Path()
          ..moveTo(w * 0.95, h * 0.26)
          ..lineTo(w * 0.67, h * 0.10)
          ..lineTo(w * 0.61, h * 0.21)
          ..lineTo(w * 0.87, h * 0.37)
          ..close();
        canvas.drawPath(leftWing, wingFill);
        canvas.drawPath(rightWing, wingFill);
        if (detailed) {
          final wingEdge = Paint()
            ..color = const Color(0xFF0E418F)
            ..style = PaintingStyle.stroke
            ..strokeWidth = (w * 0.028).clamp(0.8, 1.5);
          canvas.drawPath(leftWing, wingEdge);
          canvas.drawPath(rightWing, wingEdge);
        }
      case PayableToken.yellow:
        // Quick Ball: iconic bold cream-lemon X-arms radiating cleanly from the center
        // button with warm amber trim (ZERO blue pixels!).
        if (detailed) {
          final amberTrim = Paint()
            ..color = const Color(0xFFB87400).withValues(alpha: 0.72)
            ..style = PaintingStyle.stroke
            ..strokeWidth = (w * 0.16).clamp(3.0, 7.6)
            ..strokeCap = StrokeCap.butt;
          final creamBand = Paint()
            ..color = const Color(0xFFFFFAD0)
            ..style = PaintingStyle.stroke
            ..strokeWidth = (w * 0.105).clamp(2.0, 5.2)
            ..strokeCap = StrokeCap.butt;
          final leftDiag = Path()
            ..moveTo(w * 0.12, h * 0.04)
            ..lineTo(w * 0.50, h * 0.48);
          final rightDiag = Path()
            ..moveTo(w * 0.88, h * 0.04)
            ..lineTo(w * 0.50, h * 0.48);
          canvas.drawPath(leftDiag, amberTrim);
          canvas.drawPath(rightDiag, amberTrim);
          canvas.drawPath(leftDiag, creamBand);
          canvas.drawPath(rightDiag, creamBand);
        } else {
          // Clean sunny cream-lemon vertical crest at thumbnail sizes (100% yellow family).
          canvas.drawRect(
            Rect.fromLTWH(w * 0.40, 0, w * 0.20, h * 0.48),
            Paint()..color = const Color(0xFFFFF6B3),
          );
        }
      case PayableToken.pink:
        // Heal Ball: luminous pearlescent-white upper crescent ribbon (ZERO yellow, clear from red!).
        final pearlRibbon = Paint()
          ..color = const Color(0xFFFFF3FB)
          ..style = PaintingStyle.stroke
          ..strokeWidth = (w * (detailed ? 0.105 : 0.11)).clamp(1.2, 4.6)
          ..strokeCap = StrokeCap.round;
        canvas.drawArc(
          Rect.fromCircle(center: Offset(w * 0.50, h * 0.46), radius: radius * 0.68),
          -math.pi * 0.80,
          math.pi * 0.60,
          false,
          pearlRibbon,
        );
        if (detailed) {
          // Subtle inner pastel-lavender highlight dot on top crown.
          canvas.drawCircle(
            Offset(w * 0.50, h * 0.26),
            (radius * 0.10).clamp(1.4, 3.0),
            Paint()..color = const Color(0xFFF3D4FF).withValues(alpha: 0.85),
          );
        }
      case PayableToken.black:
        // Ultra Ball: deep obsidian charcoal dome (>= 65% dark surface) with sleek iconic gold H-band.
        final goldPaint = Paint()
          ..color = const Color(0xFFF4C424)
          ..style = PaintingStyle.fill;
        if (detailed) {
          canvas.drawRect(
            Rect.fromLTWH(w * 0.25, 0, w * 0.088, h * 0.42),
            goldPaint,
          );
          canvas.drawRect(
            Rect.fromLTWH(w * 0.662, 0, w * 0.088, h * 0.42),
            goldPaint,
          );
          canvas.drawRect(
            Rect.fromLTWH(w * 0.25, h * 0.09, w * 0.50, h * 0.085),
            goldPaint,
          );
        } else {
          // Sleek thin gold crown bar at thumbnail sizes so Ultra Ball reads unmistakably BLACK.
          canvas.drawRect(
            Rect.fromLTWH(w * 0.34, h * 0.08, w * 0.32, h * 0.11),
            goldPaint,
          );
        }
      case PayableToken.master:
        // Master Ball: twin orchid-violet shoulder pads (stays purple, zero pink clash!) + crisp white "M".
        if (detailed) {
          final padPaint = Paint()..color = const Color(0xFFC282F6);
          canvas.drawOval(
            Rect.fromCenter(
              center: Offset(w * 0.20, h * 0.24),
              width: w * 0.25,
              height: h * 0.18,
            ),
            padPaint,
          );
          canvas.drawOval(
            Rect.fromCenter(
              center: Offset(w * 0.80, h * 0.24),
              width: w * 0.25,
              height: h * 0.18,
            ),
            padPaint,
          );
        }
        if (w >= 9.0) {
          final mStroke = Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = (w * 0.09).clamp(0.95, 2.8)
            ..strokeCap = StrokeCap.square
            ..strokeJoin = StrokeJoin.miter;
          final mPath = Path()
            ..moveTo(w * 0.36, h * 0.36)
            ..lineTo(w * 0.36, h * 0.16)
            ..lineTo(w * 0.50, h * 0.28)
            ..lineTo(w * 0.64, h * 0.16)
            ..lineTo(w * 0.64, h * 0.36);
          canvas.drawPath(mPath, mStroke);
        }
    }

    // Subtle glossy specular dot on upper-left shoulder (large non-Master orbs only).
    if (detailed && token != PayableToken.master) {
      canvas.drawCircle(
        Offset(w * 0.28, h * 0.20),
        (radius * 0.095).clamp(1.2, 2.8),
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
