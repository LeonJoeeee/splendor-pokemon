// Offline Pokémon artwork widget with graceful styled placeholder when sprites
// are not bundled (e.g. headless CI test runs without fetched sprites).
import 'package:material_ui/material_ui.dart';

import '../../engine/types.dart';
import '../theme.dart';

class PokemonSprite extends StatelessWidget {
  final int dexId;
  final String nameZh;
  final BallColor accentColor;
  final double size;

  const PokemonSprite({
    super.key,
    required this.dexId,
    required this.nameZh,
    required this.accentColor,
    this.size = 48,
  });

  @override
  Widget build(BuildContext context) {
    final vis = visualOfColor(accentColor);
    return Image.asset(
      'assets/sprites/$dexId.png',
      width: size,
      height: size,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.none,
      isAntiAlias: false,
      errorBuilder: (context, error, stack) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: vis.primary.withValues(alpha: 0.14),
          border: Border.all(color: vis.primary.withValues(alpha: 0.4)),
        ),
        alignment: Alignment.center,
        child: Text(
          '#${dexId.toString().padLeft(3, '0')}',
          style: TextStyle(
            fontSize: (size * 0.24).clamp(8, 14),
            fontWeight: FontWeight.w800,
            color: vis.dark,
          ),
        ),
      ),
    );
  }
}
