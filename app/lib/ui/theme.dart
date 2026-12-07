// Cohesive 32-Bit Neo-Retro HD Pixel Pokémon tabletop visual system:
// Woven Viridian felt mat, warm archival cardstock, matte-print 6-ball palette,
// stepped 32-bit pixel-bevel frames, and unified FusionPixel 12px typography.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../engine/types.dart';

class AppPalette {
  // Unified open-source (OFL-1.1) 12px CJK pixel font family.
  static const String fontFamily = 'FusionPixel';

  // Deep Viridian tabletop felt & 32-bit retro handheld surfaces.
  static const bgDeep = Color(0xFF0A1713);
  static const bgMid = Color(0xFF132B23);
  static const surface = Color(0xFF17342B);
  static const surfaceElevated = Color(0xFF21453A);

  // Archival parchment card faces (matching physical tabletop cards).
  static const cardFace = Color(0xFFFAF5E4);
  static const cardFaceTint = Color(0xFFF0E8D2);
  static const inkDark = Color(0xFF141E1B);
  static const inkMuted = Color(0xFF53635D);

  // Cohesive Nintendo/GBA accent tokens (restrained, never neon-garish).
  static const gold = Color(0xFFF4C430);
  static const goldBright = Color(0xFFFFE37A);
  static const goldDeep = Color(0xFFB37B12);
  static const emerald = Color(0xFF34D399);
  static const cyanEvo = Color(0xFF38CCF5);
  static const rareAccent = Color(0xFFE86DA8);
  static const legendaryAccent = Color(0xFFA778FF);

  // Typography & three-tier retro pixel border hierarchy:
  // Tier 1 (quiet structural panels): borderMuted / borderSubtle
  // Tier 2 (card & cartridge ink): borderPixel
  // Tier 3 (tactical/active signals): gold / emerald / cyanEvo
  static const textPrimary = Color(0xFFF5F2E6);
  static const textSecondary = Color(0xFF9EBAA9);
  static const borderSubtle = Color(0x664A7968);
  static const borderMuted = Color(0xFF34594B);
  static const borderPixel = Color(0xFF091310);

  static const pixelTextShadow = Shadow(
    color: Color(0xBB060E0B),
    offset: Offset(1.0, 1.4),
    blurRadius: 0,
  );
  static const titleTextShadow = Shadow(
    color: Color(0xDD050C09),
    offset: Offset(2.0, 2.5),
    blurRadius: 0,
  );
}

class BallVisual {
  final Color primary;
  final Color light;
  final Color dark;
  final Color cardTint;
  final Color onColor;
  final String shortZh;
  final String nameZh;
  final String ballTypeZh;

  const BallVisual({
    required this.primary,
    required this.light,
    required this.dark,
    required this.cardTint,
    required this.onColor,
    required this.shortZh,
    required this.nameZh,
    required this.ballTypeZh,
  });
}

const Map<PayableToken, BallVisual> ballVisuals = {
  PayableToken.red: BallVisual(
    primary: Color(0xFFD62424),
    light: Color(0xFFF04E49),
    dark: Color(0xFF941212),
    cardTint: Color(0xFFFCE9E6),
    onColor: Colors.white,
    shortZh: '红',
    nameZh: '红球',
    ballTypeZh: '精灵球',
  ),
  PayableToken.blue: BallVisual(
    primary: Color(0xFF1F6CD4),
    light: Color(0xFF5CA3FA),
    dark: Color(0xFF14468E),
    cardTint: Color(0xFFE7F1FC),
    onColor: Colors.white,
    shortZh: '蓝',
    nameZh: '蓝球',
    ballTypeZh: '超级球',
  ),
  PayableToken.black: BallVisual(
    primary: Color(0xFF2D3542),
    light: Color(0xFF515D70),
    dark: Color(0xFF141820),
    cardTint: Color(0xFFECEEF1),
    onColor: Colors.white,
    shortZh: '黑',
    nameZh: '黑球',
    ballTypeZh: '高级球',
  ),
  PayableToken.pink: BallVisual(
    primary: Color(0xFFED6AB5),
    light: Color(0xFFFFA8DC),
    dark: Color(0xFFB53B82),
    cardTint: Color(0xFFFFEEF8),
    onColor: Color(0xFF141E1B),
    shortZh: '粉',
    nameZh: '粉球',
    ballTypeZh: '治愈球',
  ),
  PayableToken.yellow: BallVisual(
    primary: Color(0xFFE2A40E),
    light: Color(0xFFFFDA4A),
    dark: Color(0xFF9C6D04),
    cardTint: Color(0xFFFCF4DC),
    onColor: Color(0xFF19221F),
    shortZh: '黄',
    nameZh: '黄球',
    ballTypeZh: '先机球',
  ),
  PayableToken.master: BallVisual(
    primary: Color(0xFF7B3ED0),
    light: Color(0xFFB380F4),
    dark: Color(0xFF4D1E92),
    cardTint: Color(0xFFF1E9FC),
    onColor: Colors.white,
    shortZh: '大',
    nameZh: '大师球',
    ballTypeZh: '大师球',
  ),
};

BallVisual visualOfColor(BallColor c) =>
    ballVisuals[PayableToken.fromBallColor(c)]!;

BallVisual visualOfToken(PayableToken t) => ballVisuals[t]!;

/// Crisp retro tabletop box decoration with hard pixel shadow and clean bevel border.
BoxDecoration retroPanelDecoration({
  Color color = AppPalette.surface,
  Color borderColor = AppPalette.borderSubtle,
  double borderWidth = 1.4,
  double radius = 7,
  Color? glowColor,
  double hardShadowOffset = 2.0,
}) {
  return BoxDecoration(
    color: color,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: borderColor, width: borderWidth),
    boxShadow: [
      if (hardShadowOffset > 0)
        BoxShadow(
          color: const Color(0x99060E0B),
          offset: Offset(0, hardShadowOffset),
          blurRadius: 0,
        ),
      if (glowColor != null)
        BoxShadow(
          color: glowColor.withValues(alpha: 0.34),
          blurRadius: 6,
          spreadRadius: 0.5,
        ),
    ],
  );
}

/// Viridian 32-bit woven pixel felt playmat:
/// Replaces coarse sparse dots with fine 2x2 woven pixel cross-stitch grain,
/// optional subtle pixel-stepped center Poké Ball emblem (for Home/ceremonial
/// views), and optional gold-moss double-stitched playmat rim.
class RetroFeltBackground extends StatelessWidget {
  final Widget child;
  final bool showCenterEmblem;
  final bool showMatBorder;

  const RetroFeltBackground({
    super.key,
    required this.child,
    this.showCenterEmblem = false,
    this.showMatBorder = false,
  });

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0.0, -0.15),
            radius: 1.12,
            colors: [
              Color(0xFF1D4337),
              AppPalette.bgMid,
              AppPalette.bgDeep,
            ],
            stops: [0.0, 0.56, 1.0],
          ),
        ),
        child: CustomPaint(
          painter: _FeltGridPainter(
            showCenterEmblem: showCenterEmblem,
            showMatBorder: showMatBorder,
          ),
          child: child,
        ),
      ),
    );
  }
}

class _FeltGridPainter extends CustomPainter {
  final bool showCenterEmblem;
  final bool showMatBorder;

  const _FeltGridPainter({
    required this.showCenterEmblem,
    required this.showMatBorder,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // Fine 2x2 woven pixel felt cross-stitch (clean tactile grain, zero moiré).
    const step = 12.0;
    final weaveLight = Paint()
      ..color = const Color(0x0B8CF5C9)
      ..style = PaintingStyle.fill;
    final weaveDark = Paint()
      ..color = const Color(0x0E030A07)
      ..style = PaintingStyle.fill;
    for (double y = 0; y < size.height; y += step) {
      final oddRow = ((y / step).floor()).isOdd;
      for (double x = oddRow ? 6.0 : 0.0; x < size.width; x += step) {
        canvas.drawRect(Rect.fromLTWH(x, y, 2.0, 2.0), weaveLight);
        canvas.drawRect(Rect.fromLTWH(x + 2.0, y + 2.0, 2.0, 2.0), weaveDark);
      }
    }

    // Optional stepped pixel-grid Poké Ball stadium center emblem (HomeScreen).
    if (showCenterEmblem) {
      final cx = size.width * 0.5;
      final cy = size.height * 0.34;
      final r = math.min(size.width, size.height) * 0.32;
      final px = (r / 24.0).clamp(2.0, 4.5);
      final ep = Paint()..color = const Color(0x10F5EED8);

      void drawPixelCircle(double radius) {
        final steps = (radius * 2 * math.pi / px).round().clamp(24, 220);
        for (var i = 0; i < steps; i++) {
          final a = (i / steps) * 2 * math.pi;
          final x = ((cx + math.cos(a) * radius) / px).round() * px;
          final y = ((cy + math.sin(a) * radius) / px).round() * px;
          canvas.drawRect(Rect.fromLTWH(x, y, px, px), ep);
        }
      }

      drawPixelCircle(r);
      drawPixelCircle(r * 0.28);
      final ySnap = (cy / px).round() * px;
      for (double dx = r * 0.28; dx <= r; dx += px) {
        canvas.drawRect(
          Rect.fromLTWH(((cx - dx) / px).round() * px, ySnap, px, px),
          ep,
        );
        canvas.drawRect(
          Rect.fromLTWH(((cx + dx) / px).round() * px, ySnap, px, px),
          ep,
        );
      }
    }

    // Optional stitched gold-moss playmat border with subtle corner pixel clasps.
    if (showMatBorder && size.width >= 200 && size.height >= 160) {
      const m = 4.0;
      canvas.drawRect(
        Rect.fromLTWH(m, m, size.width - m * 2, size.height - m * 2),
        Paint()
          ..color = const Color(0x24D8B86A)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4,
      );
      final clasp = Paint()..color = const Color(0x42F5C63B);
      for (final pt in [
        Offset(m + 2, m + 2),
        Offset(size.width - m - 6, m + 2),
        Offset(m + 2, size.height - m - 6),
        Offset(size.width - m - 6, size.height - m - 6),
      ]) {
        canvas.drawRect(Rect.fromLTWH(pt.dx, pt.dy, 4, 4), clasp);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _FeltGridPainter oldDelegate) =>
      oldDelegate.showCenterEmblem != showCenterEmblem ||
      oldDelegate.showMatBorder != showMatBorder;
}

ThemeData buildAppTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: AppPalette.emerald,
    brightness: Brightness.dark,
    surface: AppPalette.surface,
    primary: AppPalette.gold,
    secondary: AppPalette.emerald,
  );
  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    fontFamily: AppPalette.fontFamily,
    colorScheme: scheme,
    scaffoldBackgroundColor: AppPalette.bgDeep,
    appBarTheme: const AppBarTheme(
      backgroundColor: AppPalette.bgDeep,
      foregroundColor: AppPalette.textPrimary,
      elevation: 0,
      centerTitle: true,
      titleTextStyle: TextStyle(
        fontFamily: AppPalette.fontFamily,
        fontSize: 17,
        fontWeight: FontWeight.w700,
        color: AppPalette.textPrimary,
      ),
    ),
    cardTheme: CardThemeData(
      color: AppPalette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(5),
        side: const BorderSide(color: AppPalette.borderSubtle, width: 1.4),
      ),
      elevation: 0,
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Color(0xFF142A23),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(8)),
        side: BorderSide(color: AppPalette.borderSubtle, width: 1.4),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
        side: const BorderSide(color: AppPalette.borderSubtle, width: 1.4),
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
        ),
      ),
    ),
  );
}
