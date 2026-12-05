// Responsive layout breakpoints tuned for portrait phones (360-430dp) and
// 3:2 / 16:10 Android tablets (e.g. Xiaomi Pad 9 Pro Max 13.3" 3408x2272 3:2).
import 'package:material_ui/material_ui.dart';

/// Standard Material / Android large-screen tablet threshold (sw600dp).
const double kTabletShortestSideDp = 600.0;

/// True on tablets and unfolded large screens (shortestSide >= 600dp).
bool isTabletViewport(Size size) => size.shortestSide >= kTabletShortestSideDp;

/// True when the viewport is a wide landscape tablet suitable for the dual-pane
/// tabletop layout (Left Board + Right Command Console with inline Reserved hand).
/// Automatically degrades back to portrait layout if the user puts the app in
/// narrow split-screen (< 840dp wide or portrait aspect).
bool isLandscapeTabletLayout(Size size) =>
    size.width >= 840.0 &&
    size.width > size.height &&
    size.shortestSide >= 540.0;

/// True when running on a portrait tablet (e.g. Xiaomi Pad 9 Pro Max held vertically).
bool isPortraitTabletLayout(Size size) =>
    isTabletViewport(size) && size.height >= size.width;
