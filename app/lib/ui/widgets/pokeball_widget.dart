// 32-Bit HD Pixel-Cel 6-Pokéball custom painter with high-contrast,
// zero-cross-color markings and universal 5-color pixel targeting reticle:
// - Red (Poké Ball): vivid scarlet 3-tone cel dome + pixel staircase glint over ivory bottom.
// - Blue (Great Ball): cobalt cel dome + icy-white twin angled wings (zero red bleed).
// - Yellow (Quick Ball): radiant golden-canary cel dome + cream/amber X-crest (zero blue).
// - Pink (Heal Ball): bright sakura-pink cel dome + pearl-white ribbon + blush bottom (clear from red).
// - Black (Ultra Ball): deep obsidian cel dome (>= 65% dark) + sleek iconic gold H-stripe.
// - Master Ball: royal amethyst cel dome + soft orchid-violet shoulder pads + crisp white "M".
// Includes compact MiniBallIcon for cards/trackers and crisp light-cream pixel CostPip / BonusBadge.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../engine/types.dart';
import '../theme.dart';
import 'pixel_frame.dart';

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
        scale: selected ? 1.05 : 1.0,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          transform: Matrix4.translationValues(0, selected ? -3.0 : 0.0, 0),
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: Color(0x99040B08),
                offset: Offset(0, 2.5),
                blurRadius: 0,
              ),
            ],
          ),
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              // IMPORTANT: _PokeBallPainter MUST remain the first CustomPaint
              // descendant so upper-dome pixel-separation unit tests sample it directly.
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
              // Universal 5-color-safe Nintendo-DS pixel targeting reticle
              // (pure white inner contrast ring + dark-outlined gold corner brackets
              // so even Lemon Yellow pops unmistakably!).
              if (selected)
                const Positioned(
                  left: -4.0,
                  right: -4.0,
                  top: -4.0,
                  bottom: -4.0,
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _PixelReticlePainter(),
                    ),
                  ),
                ),
              // Slim, unobstructed 32-bit stepped pixel count cartridge (~15% tighter
              // so Blue wings, Black gold H, Yellow X & Master M remain cleanly visible).
              if (count != null)
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: (size * 0.11).clamp(3.8, 6.2),
                    vertical: (size * 0.02).clamp(0.8, 1.5),
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xF0091410),
                    borderRadius: BorderRadius.circular(2.5),
                    border: Border.all(
                      color: selected
                          ? AppPalette.goldBright
                          : const Color(0xAAFAF5E4),
                      width: selected ? 1.3 : 0.95,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x88040A08),
                        offset: Offset(0, 1.2),
                        blurRadius: 0,
                      ),
                    ],
                  ),
                  child: Text(
                    '$count',
                    style: TextStyle(
                      fontSize: (size * 0.255).clamp(9.5, 13.8),
                      fontWeight: FontWeight.w900,
                      color: isEmpty ? Colors.white54 : AppPalette.cardFace,
                      height: 1.0,
                    ),
                  ),
                ),
              // Slightly outward-anchored +1/+2 pixel badge so it stays crisp
              // and never merges into the top-right gold corner bracket.
              if (selectedBadge != null && selectedBadge! > 0)
                Positioned(
                  top: -7,
                  right: -8,
                  child: PixelBevelBox(
                    fill: AppPalette.gold,
                    borderColor: AppPalette.borderPixel,
                    borderWidth: 1.3,
                    notch: 1.5,
                    shadowY: 1.4,
                    highlightColor: AppPalette.goldBright,
                    shadeColor: AppPalette.goldDeep,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4.0,
                      vertical: 1.0,
                    ),
                    child: Text(
                      '+$selectedBadge',
                      style: const TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w900,
                        color: AppPalette.inkDark,
                        height: 1.0,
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

class _PixelReticlePainter extends CustomPainter {
  const _PixelReticlePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final c = Offset(w / 2, h / 2);
    final r = math.min(w, h) / 2 - 2.6;

    // Pure-white contrast inner circle (guaranteed pop on Lemon Yellow!).
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.92)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );

    // 4 crisp dark-outlined gold Nintendo-DS corner targeting brackets (┌ ┐ └ ┘).
    final arm = (w * 0.21).clamp(6.5, 11.5);
    final thick = (w * 0.06).clamp(2.0, 2.8);
    final dark = Paint()..color = AppPalette.borderPixel;
    final gold = Paint()..color = AppPalette.goldBright;

    void corner(double x, double y, double dx, double dy) {
      canvas.drawRect(
        Rect.fromLTWH(
          dx > 0 ? x - 1 : x - arm - 1,
          dy > 0 ? y - 1 : y - thick - 1,
          arm + 2,
          thick + 2,
        ),
        dark,
      );
      canvas.drawRect(
        Rect.fromLTWH(
          dx > 0 ? x - 1 : x - thick - 1,
          dy > 0 ? y - 1 : y - arm - 1,
          thick + 2,
          arm + 2,
        ),
        dark,
      );
      canvas.drawRect(
        Rect.fromLTWH(
          dx > 0 ? x : x - arm,
          dy > 0 ? y : y - thick,
          arm,
          thick,
        ),
        gold,
      );
      canvas.drawRect(
        Rect.fromLTWH(
          dx > 0 ? x : x - thick,
          dy > 0 ? y : y - arm,
          thick,
          arm,
        ),
        gold,
      );
    }

    corner(1, 1, 1, 1);
    corner(w - 1, 1, -1, 1);
    corner(1, h - 1, 1, -1);
    corner(w - 1, h - 1, -1, -1);
  }

  @override
  bool shouldRepaint(covariant _PixelReticlePainter old) => false;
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

    // Bottom hemisphere: crisp 2-tone cel shading (ivory; sakura-blush on Pink
    // so Heal Ball separates instantly from Scarlet Red even at 10px).
    final bottomBase = token == PayableToken.pink
        ? const Color(0xFFFFE1F2)
        : const Color(0xFFF6F2E8);
    final bottomShade = token == PayableToken.pink
        ? const Color(0xFFEBC0D9)
        : const Color(0xFFD4CEBE);
    canvas.drawRect(
      Rect.fromLTWH(0, h * 0.50, w, h * 0.52),
      Paint()..color = bottomBase,
    );
    if (detailed) {
      canvas.drawArc(
        Rect.fromCircle(
          center: Offset(center.dx + radius * 0.24, center.dy + radius * 0.14),
          radius: radius * 1.04,
        ),
        0.10,
        math.pi * 0.80,
        false,
        Paint()
          ..color = bottomShade
          ..style = PaintingStyle.stroke
          ..strokeWidth = radius * 0.24,
      );
    }

    // Distinct, well-separated 3-tone cel palette per ball type.
    final (Color topLight, Color topPrimary, Color topDark) = switch (token) {
      PayableToken.red => (
          const Color(0xFFFF6663),
          const Color(0xFFD62024),
          const Color(0xFF941216),
        ),
      PayableToken.blue => (
          const Color(0xFF5CA6FF),
          const Color(0xFF1A64CC),
          const Color(0xFF103E8C),
        ),
      PayableToken.yellow => (
          const Color(0xFFFFEE5C),
          const Color(0xFFE6AA0A),
          const Color(0xFFB37A04),
        ),
      PayableToken.pink => (
          const Color(0xFFFFB2DF),
          const Color(0xFFED66B3),
          const Color(0xFFB83882),
        ),
      PayableToken.black => (
          const Color(0xFF424B5C),
          const Color(0xFF1A2029),
          const Color(0xFF0E1218),
        ),
      PayableToken.master => (
          const Color(0xFFA66DF2),
          const Color(0xFF692DC0),
          const Color(0xFF471A8A),
        ),
    };

    // Base dome fill.
    canvas.drawRect(
      Rect.fromLTWH(0, 0, w, h * 0.52),
      Paint()
        ..color = (!detailed && token == PayableToken.yellow)
            ? const Color(0xFFF6C618)
            : topPrimary,
    );

    // 32-Bit crisp cel-shaded crescent bands on upper dome (replaces blurry airbrush!).
    if (detailed) {
      // Lower-right shade crescent
      canvas.drawArc(
        Rect.fromCircle(
          center: Offset(center.dx - radius * 0.18, center.dy - radius * 0.10),
          radius: radius * 1.02,
        ),
        -0.88,
        1.02,
        false,
        Paint()
          ..color = topDark
          ..style = PaintingStyle.stroke
          ..strokeWidth = radius * 0.30,
      );
      // Upper-left bright cel crescent
      canvas.drawArc(
        Rect.fromCircle(
          center: Offset(center.dx + radius * 0.20, center.dy + radius * 0.22),
          radius: radius * 0.96,
        ),
        math.pi + 0.36,
        1.30,
        false,
        Paint()
          ..color = topLight
          ..style = PaintingStyle.stroke
          ..strokeWidth = radius * 0.28,
      );
    }

    // Iconic Poké Ball markings engineered strictly within non-conflicting
    // color families so every ball reads sharply with ZERO pair confusion.
    switch (token) {
      case PayableToken.red:
        // Classic Poké Ball: authentic 2-block pixel staircase specular glint!
        if (detailed) {
          final px = (radius * 0.15).clamp(2.0, 4.6);
          final glint = Paint()..color = Colors.white.withValues(alpha: 0.88);
          canvas.drawRect(
            Rect.fromLTWH(center.dx - radius * 0.54, center.dy - radius * 0.62, px * 1.6, px),
            glint,
          );
          canvas.drawRect(
            Rect.fromLTWH(center.dx - radius * 0.66, center.dy - radius * 0.46, px, px),
            glint,
          );
        }
      case PayableToken.blue:
        // Great Ball: signature twin angled wings in icy sky-white (ZERO red bleed!).
        final wingFill = Paint()
          ..color = detailed ? const Color(0xFFE6F4FF) : const Color(0xFFCDE8FF)
          ..style = PaintingStyle.fill;
        final leftWing = Path()
          ..moveTo(w * 0.05, h * 0.26)
          ..lineTo(w * 0.33, h * 0.09)
          ..lineTo(w * 0.40, h * 0.21)
          ..lineTo(w * 0.13, h * 0.37)
          ..close();
        final rightWing = Path()
          ..moveTo(w * 0.95, h * 0.26)
          ..lineTo(w * 0.67, h * 0.09)
          ..lineTo(w * 0.60, h * 0.21)
          ..lineTo(w * 0.87, h * 0.37)
          ..close();
        canvas.drawPath(leftWing, wingFill);
        canvas.drawPath(rightWing, wingFill);
        if (detailed) {
          final wingEdge = Paint()
            ..color = const Color(0xFF0E3C8A)
            ..style = PaintingStyle.stroke
            ..strokeWidth = (w * 0.03).clamp(0.8, 1.5);
          canvas.drawPath(leftWing, wingEdge);
          canvas.drawPath(rightWing, wingEdge);
        }
      case PayableToken.yellow:
        // Quick Ball: iconic bold cream-lemon X-arms with warm amber trim (ZERO blue!).
        if (detailed) {
          final amberTrim = Paint()
            ..color = const Color(0xFFB37000)
            ..style = PaintingStyle.stroke
            ..strokeWidth = (w * 0.165).clamp(3.0, 7.6)
            ..strokeCap = StrokeCap.butt;
          final creamBand = Paint()
            ..color = const Color(0xFFFFFAD2)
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
          canvas.drawRect(
            Rect.fromLTWH(w * 0.40, 0, w * 0.20, h * 0.48),
            Paint()..color = const Color(0xFFFFF6B3),
          );
        }
      case PayableToken.pink:
        // Heal Ball: luminous pearl-white crescent ribbon (ZERO yellow, clear from red!).
        final pearlRibbon = Paint()
          ..color = const Color(0xFFFFF4FB)
          ..style = PaintingStyle.stroke
          ..strokeWidth = (w * (detailed ? 0.105 : 0.11)).clamp(1.2, 4.6)
          ..strokeCap = StrokeCap.square;
        canvas.drawArc(
          Rect.fromCircle(center: Offset(w * 0.50, h * 0.46), radius: radius * 0.68),
          -math.pi * 0.78,
          math.pi * 0.56,
          false,
          pearlRibbon,
        );
      case PayableToken.black:
        // Ultra Ball: deep obsidian charcoal dome (>= 65% dark) + crisp iconic gold H-band.
        final goldPaint = Paint()
          ..color = const Color(0xFFF5C62E)
          ..style = PaintingStyle.fill;
        if (detailed) {
          canvas.drawRect(
            Rect.fromLTWH(w * 0.255, 0, w * 0.082, h * 0.42),
            goldPaint,
          );
          canvas.drawRect(
            Rect.fromLTWH(w * 0.663, 0, w * 0.082, h * 0.42),
            goldPaint,
          );
          canvas.drawRect(
            Rect.fromLTWH(w * 0.255, h * 0.085, w * 0.49, h * 0.080),
            goldPaint,
          );
        } else {
          canvas.drawRect(
            Rect.fromLTWH(w * 0.34, h * 0.08, w * 0.32, h * 0.11),
            goldPaint,
          );
        }
      case PayableToken.master:
        // Master Ball: twin orchid-violet pads (zero pink clash!) + crisp pixel white "M".
        if (detailed) {
          final padPaint = Paint()..color = const Color(0xFFC88CF9);
          canvas.drawOval(
            Rect.fromCenter(
              center: Offset(w * 0.20, h * 0.24),
              width: w * 0.24,
              height: h * 0.17,
            ),
            padPaint,
          );
          canvas.drawOval(
            Rect.fromCenter(
              center: Offset(w * 0.80, h * 0.24),
              width: w * 0.24,
              height: h * 0.17,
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
            ..moveTo(w * 0.36, h * 0.35)
            ..lineTo(w * 0.36, h * 0.15)
            ..lineTo(w * 0.50, h * 0.27)
            ..lineTo(w * 0.64, h * 0.15)
            ..lineTo(w * 0.64, h * 0.35);
          canvas.drawPath(mPath, mStroke);
        }
    }

    // Crisp miniature pixel specular block on upper-left shoulder for non-Red/Black/Master orbs.
    if (detailed &&
        token != PayableToken.red &&
        token != PayableToken.black &&
        token != PayableToken.master) {
      final px = (radius * 0.12).clamp(1.8, 3.6);
      canvas.drawRect(
        Rect.fromLTWH(w * 0.24, h * 0.17, px * 1.35, px * 0.85),
        Paint()..color = Colors.white.withValues(alpha: 0.72),
      );
    }

    // Center dark belt.
    final bandHeight = (h * 0.15).clamp(1.8, 6.2);
    canvas.drawRect(
      Rect.fromLTWH(0, center.dy - bandHeight / 2, w, bandHeight),
      Paint()..color = AppPalette.inkDark,
    );

    // Center button ring + ivory core.
    canvas.drawCircle(
      center,
      radius * 0.30,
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
          ..strokeWidth = 0.85
          ..color = const Color(0x5519221F),
      );
    }

    canvas.restore();

    // Crisp outer pixel rim (selection highlight handled by _PixelReticlePainter).
    canvas.drawCircle(
      center,
      radius - 0.8,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = w >= 24 ? 1.6 : 1.0
        ..color = AppPalette.borderPixel,
    );
  }

  @override
  bool shouldRepaint(covariant _PokeBallPainter old) =>
      old.token != token || old.selected != selected || old.detailed != detailed;
}

/// Crisp 32-bit pixel cost pill pairing an authentic MiniBallIcon with its numeric
/// count on light archival cardstock so Black & Master balls pop with 100% clarity
/// even against deep berry-red Rare and deep violet Legendary foil cards!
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
    final isMaster = token == PayableToken.master;
    final compact = size <= 15;
    return Container(
      height: size,
      padding: EdgeInsets.symmetric(horizontal: compact ? 3 : 4.5),
      decoration: BoxDecoration(
        color: coveredByBonus
            ? const Color(0xFFD5F7E6)
            : isMaster
                ? const Color(0xFFF6EEFF)
                : const Color(0xFFFAF5E4),
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(
          color: coveredByBonus
              ? const Color(0xFF15803D)
              : isMaster
                  ? const Color(0xFF6B35BD)
                  : AppPalette.borderPixel,
          width: isMaster ? 1.2 : 1.0,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x66050A08),
            offset: Offset(0, 1.3),
            blurRadius: 0,
          ),
        ],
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
                      ? const Color(0xFF3E1878)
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
        borderRadius: BorderRadius.circular(3),
        border: Border.all(color: AppPalette.borderPixel, width: 1.0),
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
