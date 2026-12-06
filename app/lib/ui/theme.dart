// Cohesive GBA/Retro Pokémon tabletop visual system:
// Viridian felt mat, warm archival cardstock, matte-print 6-ball palette,
// crisp pixel-bevel frames, and unified FusionPixel 12px typography.
import 'package:material_ui/material_ui.dart';

import '../engine/types.dart';

class AppPalette {
  // Unified open-source (OFL-1.1) 12px CJK pixel font family.
  static const String fontFamily = 'FusionPixel';

  // Deep Viridian tabletop felt & retro handheld surfaces.
  static const bgDeep = Color(0xFF0D1D18);
  static const bgMid = Color(0xFF142B24);
  static const surface = Color(0xFF1A362D);
  static const surfaceElevated = Color(0xFF23473C);

  // Archival parchment card faces (matching physical tabletop cards).
  static const cardFace = Color(0xFFFAF5E4);
  static const cardFaceTint = Color(0xFFF0E8D2);
  static const inkDark = Color(0xFF19221F);
  static const inkMuted = Color(0xFF53635D);

  // Cohesive Nintendo/GBA accent tokens (restrained, never neon-garish).
  static const gold = Color(0xFFF4C430);
  static const emerald = Color(0xFF38D39F);
  static const cyanEvo = Color(0xFF38CCF5);
  static const rareAccent = Color(0xFFE0569C);
  static const legendaryAccent = Color(0xFF9E6BFF);

  // Typography & crisp retro borders.
  static const textPrimary = Color(0xFFF5F2E6);
  static const textSecondary = Color(0xFF9AB5A8);
  static const borderSubtle = Color(0x55568574);
  static const borderPixel = Color(0xFF091310);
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
    primary: Color(0xFFD9383A),
    light: Color(0xFFF26C6E),
    dark: Color(0xFF991B1D),
    cardTint: Color(0xFFFCEAE6),
    onColor: Colors.white,
    shortZh: '红',
    nameZh: '红球',
    ballTypeZh: '精灵球',
  ),
  PayableToken.blue: BallVisual(
    primary: Color(0xFF2B74C9),
    light: Color(0xFF63A4EE),
    dark: Color(0xFF194B8A),
    cardTint: Color(0xFFE7F1FC),
    onColor: Colors.white,
    shortZh: '蓝',
    nameZh: '蓝球',
    ballTypeZh: '超级球',
  ),
  PayableToken.black: BallVisual(
    primary: Color(0xFF373F4C),
    light: Color(0xFF636F82),
    dark: Color(0xFF181D24),
    cardTint: Color(0xFFECEEF1),
    onColor: Colors.white,
    shortZh: '黑',
    nameZh: '黑球',
    ballTypeZh: '高级球',
  ),
  PayableToken.pink: BallVisual(
    primary: Color(0xFFD65C92),
    light: Color(0xFFEE92BC),
    dark: Color(0xFF993261),
    cardTint: Color(0xFFFCECF4),
    onColor: Colors.white,
    shortZh: '粉',
    nameZh: '粉球',
    ballTypeZh: '治愈球',
  ),
  PayableToken.yellow: BallVisual(
    primary: Color(0xFFDDA017),
    light: Color(0xFFF7D154),
    dark: Color(0xFF996B06),
    cardTint: Color(0xFFFCF4DC),
    onColor: Color(0xFF19221F),
    shortZh: '黄',
    nameZh: '黄球',
    ballTypeZh: '先机球',
  ),
  PayableToken.master: BallVisual(
    primary: Color(0xFF7C44C4),
    light: Color(0xFFB387F0),
    dark: Color(0xFF4F248A),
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
  double radius = 5,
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

/// Viridian tabletop felt mat with subtle 12px retro pixel grid texture.
class RetroFeltBackground extends StatelessWidget {
  final Widget child;

  const RetroFeltBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(0.0, -0.15),
          radius: 1.05,
          colors: [
            Color(0xFF1B3B31),
            AppPalette.bgMid,
            AppPalette.bgDeep,
          ],
          stops: [0.0, 0.55, 1.0],
        ),
      ),
      child: CustomPaint(
        painter: const _FeltGridPainter(),
        child: child,
      ),
    );
  }
}

class _FeltGridPainter extends CustomPainter {
  const _FeltGridPainter();

  @override
  void paint(Canvas canvas, Size size) {
    // Crisp 12px GBA tabletop pixel weave visible consistently on both phones and large tablets.
    const step = 12.0;
    const dotSize = 3.0;
    final dotPaint = Paint()
      ..color = const Color(0x16F5F2E6)
      ..style = PaintingStyle.fill;
    final darkPaint = Paint()
      ..color = const Color(0x1E050C09)
      ..style = PaintingStyle.fill;
    for (double y = 0; y < size.height; y += step) {
      final rowEven = ((y / step).floor()).isEven;
      for (double x = 0; x < size.width; x += step) {
        final colEven = ((x / step).floor()).isEven;
        if (rowEven == colEven) {
          canvas.drawRect(Rect.fromLTWH(x, y, dotSize, dotSize), dotPaint);
        } else {
          canvas.drawRect(Rect.fromLTWH(x, y, dotSize, dotSize), darkPaint);
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _FeltGridPainter oldDelegate) => false;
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
