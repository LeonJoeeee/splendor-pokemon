// 32-Bit Neo-Retro HD Pixel UI primitives:
// - Stepped octagonal pixel-cut corners (PixelStepClipper)
// - Double top-left highlight / bottom-right shade cartridge bevels (PixelBevelBox)
// - 16-Bit diagonal pixel holographic foil sheen (PixelFoilPainter)
// - Pixel-dashed empty cartridge slot frame (PixelDashedSlot)
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// Stepped pixel-cut octagonal corner path (authentic 16-bit/32-bit UI frame).
Path steppedPixelPath(Size size, double notch) {
  final n = notch.clamp(0.0, math.min(size.width, size.height) * 0.25);
  final w = size.width;
  final h = size.height;
  return Path()
    ..moveTo(n, 0)
    ..lineTo(w - n, 0)
    ..lineTo(w - n, n)
    ..lineTo(w, n)
    ..lineTo(w, h - n)
    ..lineTo(w - n, h - n)
    ..lineTo(w - n, h)
    ..lineTo(n, h)
    ..lineTo(n, h - n)
    ..lineTo(0, h - n)
    ..lineTo(0, n)
    ..lineTo(n, n)
    ..close();
}

class PixelStepClipper extends CustomClipper<Path> {
  final double notch;

  const PixelStepClipper(this.notch);

  @override
  Path getClip(Size size) => steppedPixelPath(size, notch);

  @override
  bool shouldReclip(covariant PixelStepClipper old) => old.notch != notch;
}

/// 32-Bit HD Pixel Frame: stepped pixel corners, hard 0-blur pixel drop shadow,
/// top-left inner highlight + bottom-right inner shade bevel, optional pixel
/// outer glow, and optional ornate corner rivets.
class PixelBevelBox extends StatelessWidget {
  final Widget child;
  final Color fill;
  final Color? fillBottom;
  final Color borderColor;
  final double borderWidth;
  final double notch;
  final double shadowY;
  final Color? highlightColor;
  final Color? shadeColor;
  final Color? outerGlow;
  final bool cornerRivets;
  final Color rivetColor;
  final EdgeInsetsGeometry? padding;

  const PixelBevelBox({
    super.key,
    required this.child,
    required this.fill,
    this.fillBottom,
    this.borderColor = AppPalette.borderMuted,
    this.borderWidth = 1.6,
    this.notch = 3.0,
    this.shadowY = 2.5,
    this.highlightColor,
    this.shadeColor,
    this.outerGlow,
    this.cornerRivets = false,
    this.rivetColor = AppPalette.gold,
    this.padding,
  });

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _PixelBevelBgPainter(
        fill: fill,
        fillBottom: fillBottom,
        borderWidth: borderWidth,
        notch: notch,
        shadowY: shadowY,
        highlightColor: highlightColor ?? Colors.white.withValues(alpha: 0.14),
        shadeColor: shadeColor ?? Colors.black.withValues(alpha: 0.28),
        outerGlow: outerGlow,
      ),
      foregroundPainter: _PixelBevelFgPainter(
        borderColor: borderColor,
        borderWidth: borderWidth,
        notch: notch,
        cornerRivets: cornerRivets,
        rivetColor: rivetColor,
      ),
      child: ClipPath(
        clipper: PixelStepClipper(notch),
        child: padding != null
            ? Padding(padding: padding!, child: child)
            : child,
      ),
    );
  }
}

class _PixelBevelBgPainter extends CustomPainter {
  final Color fill;
  final Color? fillBottom;
  final double borderWidth;
  final double notch;
  final double shadowY;
  final Color highlightColor;
  final Color shadeColor;
  final Color? outerGlow;

  const _PixelBevelBgPainter({
    required this.fill,
    required this.fillBottom,
    required this.borderWidth,
    required this.notch,
    required this.shadowY,
    required this.highlightColor,
    required this.shadeColor,
    required this.outerGlow,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;
    final n = notch.clamp(0.0, math.min(w, h) * 0.25);

    // 1. Optional crisp pixel aura ring (reserved strictly for active/tactical cues).
    if (outerGlow != null) {
      canvas.save();
      canvas.translate(-1.5, -1.5);
      canvas.drawPath(
        steppedPixelPath(Size(w + 3, h + 3), n + 0.8),
        Paint()
          ..color = outerGlow!.withValues(alpha: 0.34)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.8,
      );
      canvas.restore();
    }

    // 2. Hard stepped pixel drop shadow (0-blur authentic 32-bit depth).
    if (shadowY > 0) {
      canvas.save();
      canvas.translate(0, shadowY);
      canvas.drawPath(
        steppedPixelPath(size, n),
        Paint()..color = const Color(0xB8050D0A),
      );
      canvas.restore();
    }

    // 3. Body fill (solid or crisp 2-tone vertical gradient).
    final path = steppedPixelPath(size, n);
    final bodyPaint = Paint()..style = PaintingStyle.fill;
    if (fillBottom != null) {
      bodyPaint.shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [fill, fillBottom!],
      ).createShader(Offset.zero & size);
    } else {
      bodyPaint.color = fill;
    }
    canvas.drawPath(path, bodyPaint);

    // 4. Inner 32-bit top-left highlight bevel + bottom-right shade bevel.
    final b = borderWidth;
    final innerW = math.max(0.0, w - 2 * (n + b));
    final innerH = math.max(0.0, h - 2 * (n + b));
    if (innerW > 2 && innerH > 2) {
      final hl = Paint()..color = highlightColor;
      final sh = Paint()..color = shadeColor;
      canvas.drawRect(Rect.fromLTWH(n + b, b, innerW, 1.8), hl);
      canvas.drawRect(Rect.fromLTWH(b, n + b, 1.6, innerH), hl);
      canvas.drawRect(Rect.fromLTWH(n + b, h - b - 2.0, innerW, 2.0), sh);
      canvas.drawRect(Rect.fromLTWH(w - b - 1.6, n + b, 1.6, innerH), sh);
    }
  }

  @override
  bool shouldRepaint(covariant _PixelBevelBgPainter old) =>
      old.fill != fill ||
      old.fillBottom != fillBottom ||
      old.borderWidth != borderWidth ||
      old.notch != notch ||
      old.shadowY != shadowY ||
      old.highlightColor != highlightColor ||
      old.shadeColor != shadeColor ||
      old.outerGlow != outerGlow;
}

/// Paints the crisp stepped pixel border and optional corner rivets OVER child
/// content so opaque colored card headers never thin or cover action borders.
class _PixelBevelFgPainter extends CustomPainter {
  final Color borderColor;
  final double borderWidth;
  final double notch;
  final bool cornerRivets;
  final Color rivetColor;

  const _PixelBevelFgPainter({
    required this.borderColor,
    required this.borderWidth,
    required this.notch,
    required this.cornerRivets,
    required this.rivetColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;
    final n = notch.clamp(0.0, math.min(w, h) * 0.25);
    final path = steppedPixelPath(size, n);

    canvas.drawPath(
      path,
      Paint()
        ..color = borderColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = borderWidth
        ..strokeJoin = StrokeJoin.miter,
    );

    if (cornerRivets && w >= 48 && h >= 32) {
      final rp = Paint()..color = rivetColor;
      final inset = n + borderWidth + 2.5;
      const rs = 2.4;
      canvas.drawRect(Rect.fromLTWH(inset, inset, rs, rs), rp);
      canvas.drawRect(Rect.fromLTWH(w - inset - rs, inset, rs, rs), rp);
      canvas.drawRect(Rect.fromLTWH(inset, h - inset - rs, rs, rs), rp);
      canvas.drawRect(Rect.fromLTWH(w - inset - rs, h - inset - rs, rs, rs), rp);
    }
  }

  @override
  bool shouldRepaint(covariant _PixelBevelFgPainter old) =>
      old.borderColor != borderColor ||
      old.borderWidth != borderWidth ||
      old.notch != notch ||
      old.cornerRivets != cornerRivets ||
      old.rivetColor != rivetColor;
}

/// Subtle 16-bit stepped diagonal pixel holographic foil sheen for Rare &
/// Legendary cards (keeps bright foil focused on the art side & trims so
/// action badges stay high-contrast!).
class PixelFoilPainter extends CustomPainter {
  final Color tint;
  final bool showCornerStar;

  const PixelFoilPainter({
    required this.tint,
    this.showCornerStar = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const px = 4.0;
    final bandA = Paint()..color = tint.withValues(alpha: 0.11);
    final bandB = Paint()..color = Colors.white.withValues(alpha: 0.065);
    for (double y = 0; y < size.height; y += px) {
      for (double x = 0; x < size.width; x += px) {
        final diag = (x + y * 1.15) % 96.0;
        if (diag >= 24 && diag < 36) {
          canvas.drawRect(Rect.fromLTWH(x, y, px, px), bandA);
        } else if (diag >= 36 && diag < 40) {
          canvas.drawRect(Rect.fromLTWH(x, y, px, px), bandB);
        }
      }
    }
    if (showCornerStar && size.width >= 200) {
      final p = Paint()..color = Colors.white.withValues(alpha: 0.45);
      final sx = size.width * 0.25;
      final sy = size.height * 0.20;
      canvas.drawRect(Rect.fromLTWH(sx, sy - 2, 2, 6), p);
      canvas.drawRect(Rect.fromLTWH(sx - 2, sy, 6, 2), p);
    }
  }

  @override
  bool shouldRepaint(covariant PixelFoilPainter old) =>
      old.tint != tint || old.showCornerStar != showCornerStar;
}

/// Crisp pixel-dashed empty cartridge slot for Tablet inline reserved zone.
class PixelDashedSlot extends StatelessWidget {
  final Widget child;

  const PixelDashedSlot({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: const _PixelDashedSlotPainter(),
      child: child,
    );
  }
}

class _PixelDashedSlotPainter extends CustomPainter {
  const _PixelDashedSlotPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0x55081410),
    );
    final dash = Paint()
      ..color = const Color(0x556E9E8B)
      ..strokeWidth = 1.5;
    const step = 10.0;
    const len = 5.0;
    for (double x = 4; x < size.width - 4; x += step) {
      final endX = math.min(x + len, size.width - 4);
      canvas.drawLine(Offset(x, 2), Offset(endX, 2), dash);
      canvas.drawLine(
        Offset(x, size.height - 2),
        Offset(endX, size.height - 2),
        dash,
      );
    }
    for (double y = 4; y < size.height - 4; y += step) {
      final endY = math.min(y + len, size.height - 4);
      canvas.drawLine(Offset(2, y), Offset(2, endY), dash);
      canvas.drawLine(
        Offset(size.width - 2, y),
        Offset(size.width - 2, endY),
        dash,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _PixelDashedSlotPainter old) => false;
}
