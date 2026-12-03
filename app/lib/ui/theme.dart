// Visual theme and authentic Pokéball color metadata for Splendor: Pokémon.
import 'package:material_ui/material_ui.dart';

import '../engine/types.dart';

class AppPalette {
  static const bgDeep = Color(0xFF0D1526);
  static const bgMid = Color(0xFF16223A);
  static const surface = Color(0xFF1E2D4A);
  static const surfaceElevated = Color(0xFF26385B);
  static const cardFace = Color(0xFFFDFBF5);
  static const cardFaceTint = Color(0xFFF3EFE4);
  static const gold = Color(0xFFFBBF24);
  static const emerald = Color(0xFF34D399);
  static const cyanEvo = Color(0xFF38BDF8);
  static const rareAccent = Color(0xFF60A5FA);
  static const legendaryAccent = Color(0xFFC084FC);
  static const textPrimary = Color(0xFFF8FAFC);
  static const textSecondary = Color(0xFF94A3B8);
  static const borderSubtle = Color(0x33CBD5E1);
}

class BallVisual {
  final Color primary;
  final Color light;
  final Color dark;
  final Color onColor;
  final String shortZh;
  final String nameZh;
  final String ballTypeZh;

  const BallVisual({
    required this.primary,
    required this.light,
    required this.dark,
    required this.onColor,
    required this.shortZh,
    required this.nameZh,
    required this.ballTypeZh,
  });
}

const Map<PayableToken, BallVisual> ballVisuals = {
  PayableToken.red: BallVisual(
    primary: Color(0xFFE53935),
    light: Color(0xFFFF6F60),
    dark: Color(0xFFAB000D),
    onColor: Colors.white,
    shortZh: '红',
    nameZh: '红球',
    ballTypeZh: '精灵球',
  ),
  PayableToken.blue: BallVisual(
    primary: Color(0xFF1E88E5),
    light: Color(0xFF6AB7FF),
    dark: Color(0xFF005CB2),
    onColor: Colors.white,
    shortZh: '蓝',
    nameZh: '蓝球',
    ballTypeZh: '超级球',
  ),
  PayableToken.black: BallVisual(
    primary: Color(0xFF334155),
    light: Color(0xFF64748B),
    dark: Color(0xFF0F172A),
    onColor: Colors.white,
    shortZh: '黑',
    nameZh: '黑球',
    ballTypeZh: '高级球',
  ),
  PayableToken.pink: BallVisual(
    primary: Color(0xFFEC4899),
    light: Color(0xFFF472B6),
    dark: Color(0xFFBE185D),
    onColor: Colors.white,
    shortZh: '粉',
    nameZh: '粉球',
    ballTypeZh: '治愈球',
  ),
  PayableToken.yellow: BallVisual(
    primary: Color(0xFFF59E0B),
    light: Color(0xFFFDE047),
    dark: Color(0xFFB45309),
    onColor: Color(0xFF1E293B),
    shortZh: '黄',
    nameZh: '黄球',
    ballTypeZh: '先机球',
  ),
  PayableToken.master: BallVisual(
    primary: Color(0xFF8B5CF6),
    light: Color(0xFFC4B5FD),
    dark: Color(0xFF5B21B6),
    onColor: Colors.white,
    shortZh: '大',
    nameZh: '大师球',
    ballTypeZh: '大师球',
  ),
};

BallVisual visualOfColor(BallColor c) =>
    ballVisuals[PayableToken.fromBallColor(c)]!;

BallVisual visualOfToken(PayableToken t) => ballVisuals[t]!;

ThemeData buildAppTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF38BDF8),
    brightness: Brightness.dark,
    surface: AppPalette.surface,
  );
  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    scaffoldBackgroundColor: AppPalette.bgDeep,
    appBarTheme: const AppBarTheme(
      backgroundColor: AppPalette.bgDeep,
      foregroundColor: AppPalette.textPrimary,
      elevation: 0,
      centerTitle: true,
    ),
    cardTheme: CardThemeData(
      color: AppPalette.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      elevation: 0,
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Color(0xFF17233B),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
  );
}
