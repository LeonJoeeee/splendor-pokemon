#!/usr/bin/env python3
"""Procedural high-resolution Poké Ball Android launcher icon generator.

Generates:
- Legacy mipmap icons (`mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png`)
- Android 8+ Adaptive Icon (`mipmap-anydpi-v26/ic_launcher.xml`,
  `drawable-nodpi/ic_launcher_foreground.png`, `drawable/ic_launcher_background.xml`)

Rendered at 4x supersampling with Pillow + NumPy for razor-sharp glossy edges and
exact Android adaptive-icon safe-zone framing (66/108 inner circle).
"""

from __future__ import annotations

import math
from pathlib import Path

import numpy as np
from PIL import Image

RES_DIR = Path(__file__).resolve().parents[1] / "android" / "app" / "src" / "main" / "res"

LEGACY_SIZES = {
    "mipmap-mdpi": 48,
    "mipmap-hdpi": 72,
    "mipmap-xhdpi": 96,
    "mipmap-xxhdpi": 144,
    "mipmap-xxxhdpi": 192,
}


def _render_pokeball_rgba(size: int, ball_radius_frac: float, with_bg: bool) -> Image.Image:
    """Renders a glossy, dimensional Poké Ball at 4x supersampling then downsamples."""
    ss = 4
    w = size * ss
    yy, xx = np.mgrid[0:w, 0:w].astype(np.float64)
    cx = (w - 1) * 0.5
    cy = (w - 1) * 0.5
    nx = (xx - cx) / (w * 0.5)  # [-1, 1]
    ny = (yy - cy) / (w * 0.5)  # [-1, 1]
    r = np.hypot(nx, ny)

    rgba = np.zeros((w, w, 4), dtype=np.float64)

    if with_bg:
        # Rich deep twilight indigo radial gradient with subtle golden halo behind ball
        bg_t = np.clip(r / 1.35, 0.0, 1.0)
        rgba[..., 0] = 28.0 * (1.0 - bg_t) + 10.0 * bg_t
        rgba[..., 1] = 48.0 * (1.0 - bg_t) + 17.0 * bg_t
        rgba[..., 2] = 96.0 * (1.0 - bg_t) + 34.0 * bg_t
        rgba[..., 3] = 255.0

        # Subtle warm golden aura ring radiating behind the Poké Ball
        aura = np.exp(-((r - ball_radius_frac * 1.02) / (ball_radius_frac * 0.24)) ** 2) * 0.34
        rgba[..., 0] = np.clip(rgba[..., 0] + aura * 251.0, 0, 255)
        rgba[..., 1] = np.clip(rgba[..., 1] + aura * 191.0, 0, 255)
        rgba[..., 2] = np.clip(rgba[..., 2] + aura * 36.0, 0, 255)

        # Soft drop shadow under the Poké Ball
        r_sh = np.hypot(nx, ny - 0.065 * ball_radius_frac)
        shadow = np.clip(1.0 - (r_sh - ball_radius_frac * 0.90) / (ball_radius_frac * 0.28), 0.0, 1.0)
        shadow = (shadow ** 2) * 0.55
        rgba[..., 0] *= 1.0 - shadow
        rgba[..., 1] *= 1.0 - shadow
        rgba[..., 2] *= 1.0 - shadow

    R = ball_radius_frac
    # Normalized coordinates inside ball sphere
    bx = nx / R
    by = ny / R
    br = np.hypot(bx, by)

    # Outer dark slate rim (border of Poké Ball)
    in_ball = br <= 1.0
    in_inner = br <= 0.935

    # Pseudo-3D spherical lighting vector from top-left (-0.38, -0.44, 0.81)
    bz = np.sqrt(np.clip(1.0 - np.minimum(br, 1.0) ** 2, 0.0, 1.0))
    lx, ly, lz = -0.38, -0.44, 0.81
    diff = np.clip(bx * lx + by * ly + bz * lz, 0.0, 1.0)
    # Specular glossy highlight (upper-left sheen)
    hx, hy, hz = -0.25, -0.34, 0.90
    spec = np.clip(bx * hx + by * hy + bz * hz, 0.0, 1.0) ** 26

    # Top hemisphere (vibrant crimson-red) vs Bottom hemisphere (pearlescent ivory-white)
    # Slight upward curve on the center belt for a dynamic 3D tilt!
    belt_y = 0.045 * (1.0 - bx * bx)
    is_top = by < belt_y
    is_belt = np.abs(by - belt_y) <= 0.095

    ball_rgb = np.zeros((w, w, 3), dtype=np.float64)

    # Red upper shell
    red_base = np.array([232.0, 42.0, 48.0])
    red_shade = 0.48 + 0.58 * diff
    # Warm rim glow on red hemisphere
    red_rgb = np.clip(red_base[None, None, :] * red_shade[..., None] + spec[..., None] * 175.0, 0, 255)

    # Pearlescent white lower shell with cool sky ambient shadow
    wht_base = np.array([245.0, 248.0, 253.0])
    wht_shade = 0.62 + 0.42 * diff
    wht_rgb = np.clip(wht_base[None, None, :] * wht_shade[..., None] + spec[..., None] * 90.0, 0, 255)
    # Cool tint near bottom edge
    cool = np.clip((by - 0.35) / 0.65, 0.0, 1.0) * 0.16
    wht_rgb[..., 0] *= 1.0 - cool * 1.1
    wht_rgb[..., 1] *= 1.0 - cool * 0.6

    # Dark charcoal outer rim & center belt
    dark_rim = np.array([24.0, 30.0, 44.0])
    dark_rgb = np.clip(dark_rim[None, None, :] * (0.75 + 0.45 * diff)[..., None], 0, 255)

    ball_rgb = np.where(is_top[..., None], red_rgb, wht_rgb)
    ball_rgb = np.where(is_belt[..., None], dark_rgb, ball_rgb)
    ball_rgb = np.where(in_inner[..., None], ball_rgb, dark_rgb)

    # Crisp elliptical upper-left cartoon gloss pill (classic Poké Ball shine!)
    gx = (bx + 0.37) * math.cos(-0.55) - (by + 0.43) * math.sin(-0.55)
    gy = (bx + 0.37) * math.sin(-0.55) + (by + 0.43) * math.cos(-0.55)
    gloss = np.exp(-((gx / 0.24) ** 2 + (gy / 0.11) ** 2)) * 0.58 * is_top * in_inner * (~is_belt)
    ball_rgb = np.clip(ball_rgb * (1.0 - gloss[..., None]) + 255.0 * gloss[..., None], 0, 255)

    # Center button assembly (shifted to exact belt center (0, 0.045))
    btn_r = np.hypot(bx, by - 0.045)
    in_btn_outer = btn_r <= 0.305
    in_btn_ring = btn_r <= 0.215
    in_btn_core = btn_r <= 0.140
    in_btn_inner_rim = (btn_r > 0.125) & (btn_r <= 0.145)

    # Dark button housing
    ball_rgb = np.where(in_btn_outer[..., None], dark_rgb, ball_rgb)
    # Bright white button ring
    btn_white = np.clip(np.array([248.0, 250.0, 254.0])[None, None, :] * (0.82 + 0.22 * diff)[..., None], 0, 255)
    ball_rgb = np.where(in_btn_ring[..., None], btn_white, ball_rgb)
    # Subtle slate recessed groove around inner press cap
    ball_rgb = np.where(in_btn_inner_rim[..., None], np.array([150.0, 163.0, 184.0])[None, None, :], ball_rgb)
    # Inner button cap with subtle cyan-white catch glow
    core_glow = np.clip(1.0 - btn_r / 0.14, 0.0, 1.0)
    core_rgb = np.stack(
        [
            235.0 + 20.0 * core_glow,
            246.0 + 9.0 * core_glow,
            255.0 + 0.0 * core_glow,
        ],
        axis=-1,
    )
    ball_rgb = np.where(in_btn_core[..., None], core_rgb, ball_rgb)

    # Composite Poké Ball cleanly onto canvas
    if with_bg:
        rgba[..., :3] = np.where(in_ball[..., None], ball_rgb, rgba[..., :3])
    else:
        # Soft drop shadow on transparent foreground layer for Android adaptive icon depth
        r_sh = np.hypot(nx, ny - 0.055 * R)
        sh_a = np.clip(1.0 - (r_sh - R * 0.90) / (R * 0.22), 0.0, 1.0) ** 2 * 0.42
        rgba[..., 0] = np.where(in_ball, ball_rgb[..., 0], 6.0)
        rgba[..., 1] = np.where(in_ball, ball_rgb[..., 1], 10.0)
        rgba[..., 2] = np.where(in_ball, ball_rgb[..., 2], 22.0)
        rgba[..., 3] = np.where(in_ball, 255.0, sh_a * 255.0)

    img = Image.fromarray(np.clip(rgba, 0, 255).astype(np.uint8), mode="RGBA")
    return img.resize((size, size), Image.Resampling.LANCZOS)


def main() -> None:
    # 1. Legacy mipmap icons (rounded-full safe framing at 78% diameter)
    for folder, px in LEGACY_SIZES.items():
        out_path = RES_DIR / folder / "ic_launcher.png"
        out_path.parent.mkdir(parents=True, exist_ok=True)
        img = _render_pokeball_rgba(px, ball_radius_frac=0.78, with_bg=True)
        img.save(out_path, optimize=True)
        print(f"Wrote {out_path.relative_to(RES_DIR.parents[4])} ({px}x{px}, {out_path.stat().st_size:,} B)")

    # 2. Android 8+ Adaptive Icon foreground (432x432 = xxxhdpi 108dp, ball inside 66/108 safe zone -> R=0.56)
    fg_dir = RES_DIR / "drawable-nodpi"
    fg_dir.mkdir(parents=True, exist_ok=True)
    fg_path = fg_dir / "ic_launcher_foreground.png"
    fg_img = _render_pokeball_rgba(432, ball_radius_frac=0.56, with_bg=False)
    fg_img.save(fg_path, optimize=True)
    print(f"Wrote {fg_path.relative_to(RES_DIR.parents[4])} (432x432, {fg_path.stat().st_size:,} B)")

    # 3. Adaptive icon vector background (deep twilight navy + warm center glow)
    bg_xml = RES_DIR / "drawable" / "ic_launcher_background.xml"
    bg_xml.write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android"
    android:shape="rectangle">
    <gradient
        android:type="radial"
        android:gradientRadius="72%p"
        android:centerX="50%"
        android:centerY="46%"
        android:startColor="#243B6E"
        android:centerColor="#13203E"
        android:endColor="#0A1122" />
</shape>
""",
        encoding="utf-8",
    )
    print(f"Wrote {bg_xml.relative_to(RES_DIR.parents[4])}")

    # 4. Adaptive icon descriptor (`mipmap-anydpi-v26/ic_launcher.xml`)
    anydpi_dir = RES_DIR / "mipmap-anydpi-v26"
    anydpi_dir.mkdir(parents=True, exist_ok=True)
    anydpi_xml = anydpi_dir / "ic_launcher.xml"
    anydpi_xml.write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@drawable/ic_launcher_background" />
    <foreground android:drawable="@drawable/ic_launcher_foreground" />
</adaptive-icon>
""",
        encoding="utf-8",
    )
    print(f"Wrote {anydpi_xml.relative_to(RES_DIR.parents[4])}")


if __name__ == "__main__":
    main()
