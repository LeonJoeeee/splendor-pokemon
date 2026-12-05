// Responsive layout breakpoints tuned for portrait phones (360-430dp) and
// landscape Android tablets (e.g. Xiaomi Pad 9 Pro Max 13.3" 3408x2272 3:2,
// 1280x800 16:10, and 960x540 landscape split windows).
// Tablets lock strictly to landscape; phones lock strictly to portrait.
import 'package:material_ui/material_ui.dart';

/// Standard Material / Android large-screen tablet threshold (sw600dp).
const double kTabletShortestSideDp = 600.0;

/// True on tablets and unfolded large screens (shortestSide >= 600dp).
bool isTabletViewport(Size size) => size.shortestSide >= kTabletShortestSideDp;

/// True when the viewport is a wide landscape tablet suitable for the dual-pane
/// tabletop layout (Left Board + Right Command Console with inline Reserved hand).
/// Automatically degrades back to single-column phone layout in narrow split-screen
/// (< 840dp wide or portrait aspect).
bool isLandscapeTabletLayout(Size size) =>
    size.width >= 840.0 &&
    size.width > size.height &&
    size.shortestSide >= 540.0;
