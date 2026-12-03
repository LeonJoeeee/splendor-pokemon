// Tactile custom-painted Pokéball orb & compact cost/bonus chip widgets.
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
    final vis = visualOfToken(token);
    final isEmpty = count != null && count! <= 0;
    final opacity = (!enabled || isEmpty) ? 0.36 : 1.0;

    final orb = AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutBack,
      transform: Matrix4.translationValues(0, selected ? -5 : 0, 0),
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: [
          if (selected)
            BoxShadow(
              color: vis.light.withValues(alpha: 0.7),
              blurRadius: 12,
              spreadRadius: 1,
            )
          else
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.4),
              blurRadius: 4,
              offset: const Offset(0, 2),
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
                topColor: vis.primary,
                highlightColor: vis.light,
                isMaster: token == PayableToken.master,
                isUltra: token == PayableToken.black,
                selected: selected,
              ),
            ),
          ),
          if (count != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: const Color(0xDD0F172A),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: selected ? AppPalette.gold : Colors.white24,
                  width: selected ? 1.4 : 0.8,
                ),
              ),
              child: Text(
                '$count',
                style: TextStyle(
                  fontSize: size * 0.28,
                  fontWeight: FontWeight.w800,
                  color: isEmpty ? Colors.white54 : Colors.white,
                  height: 1.05,
                ),
              ),
            ),
          if (selectedBadge != null && selectedBadge! > 0)
            Positioned(
              top: -4,
              right: -4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: AppPalette.gold,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: AppPalette.bgDeep, width: 1.5),
                ),
                child: Text(
                  '+$selectedBadge',
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    color: Color(0xFF0F172A),
                    height: 1.1,
                  ),
                ),
              ),
            ),
        ],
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

class _PokeBallPainter extends CustomPainter {
  final Color topColor;
  final Color highlightColor;
  final bool isMaster;
  final bool isUltra;
  final bool selected;

  const _PokeBallPainter({
    required this.topColor,
    required this.highlightColor,
    required this.isMaster,
    required this.isUltra,
    required this.selected,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.width / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);

    canvas.save();
    canvas.clipPath(Path()..addOval(rect));

    // Top hemisphere.
    final topPaint = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.35, -0.45),
        radius: 0.9,
        colors: [highlightColor, topColor],
      ).createShader(rect);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, size.height * 0.52),
      topPaint,
    );

    // Bottom ivory hemisphere.
    canvas.drawRect(
      Rect.fromLTWH(0, size.height * 0.52, size.width, size.height * 0.5),
      Paint()..color = const Color(0xFFF1F5F9),
    );

    // Master ball twin magenta accents.
    if (isMaster) {
      final accent = Paint()..color = const Color(0xFFE879F9);
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(size.width * 0.23, size.height * 0.25),
          width: size.width * 0.24,
          height: size.height * 0.16,
        ),
        accent,
      );
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(size.width * 0.77, size.height * 0.25),
          width: size.width * 0.24,
          height: size.height * 0.16,
        ),
        accent,
      );
    }

    // Ultra (black) ball gold top stripe.
    if (isUltra) {
      canvas.drawRect(
        Rect.fromLTWH(size.width * 0.36, 0, size.width * 0.28, size.height * 0.42),
        Paint()..color = const Color(0xFFFACC15).withValues(alpha: 0.85),
      );
    }

    // Center dark belt.
    final bandHeight = size.height * 0.13;
    canvas.drawRect(
      Rect.fromLTWH(
        0,
        center.dy - bandHeight / 2,
        size.width,
        bandHeight,
      ),
      Paint()..color = const Color(0xFF0F172A),
    );

    // Center button.
    canvas.drawCircle(
      center,
      radius * 0.29,
      Paint()..color = const Color(0xFF0F172A),
    );
    canvas.drawCircle(
      center,
      radius * 0.18,
      Paint()..color = Colors.white,
    );

    canvas.restore();

    // Outer crisp rim.
    canvas.drawCircle(
      center,
      radius - 1,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = selected ? 2.4 : 1.3
        ..color = selected ? AppPalette.gold : const Color(0xAA0F172A),
    );
  }

  @override
  bool shouldRepaint(covariant _PokeBallPainter old) =>
      old.topColor != topColor || old.selected != selected;
}

/// Compact colored circle cost pip used on cards & sheets.
class CostPip extends StatelessWidget {
  final PayableToken token;
  final int amount;
  final double size;

  const CostPip({
    super.key,
    required this.token,
    required this.amount,
    this.size = 16,
  });

  @override
  Widget build(BuildContext context) {
    final vis = visualOfToken(token);
    final isMaster = token == PayableToken.master;
    return Container(
      width: isMaster ? size + 4 : size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: vis.primary,
        borderRadius: BorderRadius.circular(size / 2),
        border: Border.all(
          color: isMaster
              ? const Color(0xFFF5D0FE)
              : Colors.black.withValues(alpha: 0.25),
          width: isMaster ? 1.2 : 0.8,
        ),
      ),
      child: Text(
        isMaster ? 'M$amount' : '$amount',
        style: TextStyle(
          fontSize: size * 0.62,
          fontWeight: FontWeight.w900,
          color: vis.onColor,
          height: 1,
        ),
      ),
    );
  }
}

/// Square permanent-bonus badge (visually distinct from round token balls).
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
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: Colors.black26, width: 0.7),
      ),
      child: Text(
        '+$amount',
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: FontWeight.w900,
          color: vis.onColor,
          height: 1.05,
        ),
      ),
    );
  }
}
