#!/usr/bin/env python3
"""Procedural 32-Bit HD Pixel Emerald Gem & Poké Ball Android launcher icon generator.

Generates:
- Legacy mipmap icons (`mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png`)
- Android 8+ Adaptive Icon (`mipmap-anydpi-v26/ic_launcher.xml`,
  `drawable-nodpi/ic_launcher_foreground.png`, `drawable/ic_launcher_background.xml`)

Design (v2.7.0 32-Bit Modern HD Pixel Tabletop):
- Deep Viridian-emerald tabletop radial background matching the in-app playmat.
- Adaptive-safe (66/108 inner zone) warm golden diamond starburst halo + 2 crisp
  4-point pixel gem sparkles (NO clipped edge frame, NO cluttered dust noise!).
- Crisp 32-Bit cel-shaded Scarlet & Ivory Poké Ball with authentic 2-block pixel
  staircase specular glint and clean grounded emerald contact shadow.
"""

from __future__ import annotations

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


def _draw_pixel_star(rgba: np.ndarray, cx: float, cy: float, arm: float, rgb: tuple[float, float, float]) -> None:
    """Draws a crisp tapered 4-point pixel gem sparkle (✦) cleanly onto the RGBA canvas."""
    h, w, _ = rgba.shape
    core = max(2, int(round(arm * 0.32)))
    mid = max(1, int(round(arm * 0.18)))
    # Center square
    y0, y1 = max(0, int(round(cy - core))), min(h, int(round(cy + core)))
    x0, x1 = max(0, int(round(cx - core))), min(w, int(round(cx + core)))
    rgba[y0:y1, x0:x1, :3] = rgb
    rgba[y0:y1, x0:x1, 3] = 255.0
    # Horizontal & vertical tapered rays
    hy0, hy1 = max(0, int(round(cy - mid))), min(h, int(round(cy + mid)))
    hx0, hx1 = max(0, int(round(cx - arm))), min(w, int(round(cx + arm)))
    rgba[hy0:hy1, hx0:hx1, :3] = rgb
    rgba[hy0:hy1, hx0:hx1, 3] = 255.0

    vx0, vx1 = max(0, int(round(cx - mid))), min(w, int(round(cx + mid)))
    vy0, vy1 = max(0, int(round(cy - arm))), min(h, int(round(cy + arm)))
    rgba[vy0:vy1, vx0:vx1, :3] = rgb
    rgba[vy0:vy1, vx0:vx1, 3] = 255.0


def _render_pokeball_rgba(size: int, ball_radius_frac: float, with_bg: bool) -> Image.Image:
    """Renders a 32-Bit cel-shaded Emerald-Starburst Poké Ball at 4x supersampling."""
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
        # Deep Viridian-emerald radial tabletop background (#245947 -> #122E25 -> #081612)
        r_bg = np.hypot(nx + 0.14, ny + 0.18)
        t1 = np.clip(r_bg / 0.78, 0.0, 1.0)
        t2 = np.clip((r_bg - 0.78) / 0.72, 0.0, 1.0)
        c0 = np.array([36.0, 89.0, 71.0])
        c1 = np.array([18.0, 46.0, 37.0])
        c2 = np.array([8.0, 22.0, 18.0])
        bg = (
            c0[None, None, :] * (1.0 - t1[..., None])
            + c1[None, None, :] * t1[..., None]
        )
        bg = bg * (1.0 - t2[..., None]) + c2[None, None, :] * t2[..., None]
        rgba[..., :3] = bg
        rgba[..., 3] = 255.0

    # Adaptive-safe golden diamond gem aura behind Poké Ball (Splendor × Pokémon DNA!)
    R = ball_radius_frac
    # Soft warm golden diamond glow strictly inside the 66/108 adaptive safe circle
    manhattan = (np.abs(nx) + np.abs(ny)) / (R * 1.32)
    gem_glow = np.clip(1.0 - manhattan, 0.0, 1.0) ** 1.6 * 0.42
    gold_rgb = np.array([255.0, 220.0, 96.0])
    if with_bg:
        rgba[..., :3] = np.clip(rgba[..., :3] + gem_glow[..., None] * gold_rgb[None, None, :], 0, 255)
    else:
        rgba[..., :3] = gold_rgb[None, None, :]
        rgba[..., 3] = np.clip(gem_glow * 255.0, 0, 255)

    # Crisp grounded emerald-black contact shadow directly beneath the Poké Ball
    sh_rx = nx / (R * 0.86)
    sh_ry = (ny - R * 0.92) / (R * 0.22)
    in_shadow = (sh_rx ** 2 + sh_ry ** 2) <= 1.0
    if with_bg:
        rgba[..., :3] = np.where(in_shadow[..., None], rgba[..., :3] * 0.32, rgba[..., :3])
    else:
        rgba[..., :3] = np.where(in_shadow[..., None], np.array([4.0, 11.0, 8.0])[None, None, :], rgba[..., :3])
        rgba[..., 3] = np.where(in_shadow, np.maximum(rgba[..., 3], 150.0), rgba[..., 3])

    # Normalized ball sphere coordinates
    bx = nx / R
    by = ny / R
    br = np.hypot(bx, by)

    in_ball = br <= 1.0
    in_inner = br <= 0.915

    # Crisp 3-tone cel-shaded bands (32-Bit HD Pixel craft!)
    belt_y = 0.0
    is_top = by < belt_y
    is_belt = np.abs(by - belt_y) <= 0.105

    # Upper scarlet dome: upper-left bright cel crescent, vivid scarlet base, deep crimson right rim
    c_light = np.hypot(bx + 0.30, by + 0.34) <= 0.78
    c_shade = np.hypot(bx + 0.30, by + 0.24) >= 0.96
    red_rgb = np.where(
        c_shade[..., None],
        np.array([150.0, 18.0, 24.0])[None, None, :],
        np.where(
            c_light[..., None],
            np.array([255.0, 96.0, 92.0])[None, None, :],
            np.array([218.0, 32.0, 38.0])[None, None, :],
        ),
    )

    # Lower ivory dome: crisp ivory base + lower-right cool parchment cel shade
    w_shade = np.hypot(bx + 0.22, by + 0.16) >= 0.95
    wht_rgb = np.where(
        w_shade[..., None],
        np.array([212.0, 206.0, 190.0])[None, None, :],
        np.array([248.0, 245.0, 234.0])[None, None, :],
    )

    # Authentic 2-block pixel staircase specular glint on upper-left scarlet dome!
    glint1 = (bx >= -0.58) & (bx <= -0.26) & (by >= -0.66) & (by <= -0.49)
    glint2 = (bx >= -0.70) & (bx <= -0.50) & (by >= -0.49) & (by <= -0.34)
    in_glint = (glint1 | glint2) & is_top & in_inner & (~is_belt)
    red_rgb = np.where(in_glint[..., None], np.array([255.0, 250.0, 242.0])[None, None, :], red_rgb)

    dark_ink = np.array([12.0, 20.0, 17.0])

    ball_rgb = np.where(is_top[..., None], red_rgb, wht_rgb)
    ball_rgb = np.where(is_belt[..., None], dark_ink[None, None, :], ball_rgb)
    ball_rgb = np.where(in_inner[..., None], ball_rgb, dark_ink[None, None, :])

    # Crisp cel-shaded center Poké Ball button
    btn_r = np.hypot(bx, by)
    in_btn_outer = btn_r <= 0.30
    in_btn_core = btn_r <= 0.20
    in_btn_ring = (btn_r > 0.10) & (btn_r <= 0.13)

    ball_rgb = np.where(in_btn_outer[..., None], dark_ink[None, None, :], ball_rgb)
    ball_rgb = np.where(in_btn_core[..., None], np.array([250.0, 246.0, 235.0])[None, None, :], ball_rgb)
    ball_rgb = np.where(in_btn_ring[..., None], np.array([140.0, 152.0, 146.0])[None, None, :], ball_rgb)

    # Composite Poké Ball cleanly onto canvas
    rgba[..., :3] = np.where(in_ball[..., None], ball_rgb, rgba[..., :3])
    rgba[..., 3] = np.where(in_ball, 255.0, rgba[..., 3])

    # 2 crisp tapered 4-point golden pixel gem sparkles STRICTLY inside the
    # Android 66/108dp adaptive safe circle (r <= 0.611 in normalized [-1, 1]):
    # With adaptive R=0.45 -> star center at (~0.37, ~0.35), r=0.51, tip <= 0.585 (< 0.611!).
    _draw_pixel_star(
        rgba,
        cx=cx - w * (R * 0.41),
        cy=cy - w * (R * 0.39),
        arm=w * (R * 0.082),
        rgb=(255.0, 232.0, 128.0),
    )
    _draw_pixel_star(
        rgba,
        cx=cx + w * (R * 0.41),
        cy=cy + w * (R * 0.35),
        arm=w * (R * 0.068),
        rgb=(255.0, 232.0, 128.0),
    )

    img = Image.fromarray(np.clip(rgba, 0, 255).astype(np.uint8), mode="RGBA")
    return img.resize((size, size), Image.Resampling.LANCZOS)


def main() -> None:
    # 1. Legacy mipmap icons (safe centered framing at 72% diameter)
    for folder, px in LEGACY_SIZES.items():
        out_path = RES_DIR / folder / "ic_launcher.png"
        out_path.parent.mkdir(parents=True, exist_ok=True)
        img = _render_pokeball_rgba(px, ball_radius_frac=0.72, with_bg=True)
        img.save(out_path, optimize=True)
        print(f"Wrote {out_path.relative_to(RES_DIR.parents[4])} ({px}x{px}, {out_path.stat().st_size:,} B)")

    # 2. Android 8+ Adaptive Icon foreground (432x432 = xxxhdpi 108dp):
    #    R=0.45 keeps ball + shadow + both golden pixel stars 100% inside 66/108dp (r <= 33dp)!
    fg_dir = RES_DIR / "drawable-nodpi"
    fg_dir.mkdir(parents=True, exist_ok=True)
    fg_path = fg_dir / "ic_launcher_foreground.png"
    fg_img = _render_pokeball_rgba(432, ball_radius_frac=0.45, with_bg=False)
    fg_img.save(fg_path, optimize=True)
    print(f"Wrote {fg_path.relative_to(RES_DIR.parents[4])} (432x432, {fg_path.stat().st_size:,} B)")

    # 3. Adaptive icon vector background (deep Viridian-emerald tabletop gradient!)
    bg_xml = RES_DIR / "drawable" / "ic_launcher_background.xml"
    bg_xml.write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android"
    android:shape="rectangle">
    <gradient
        android:type="radial"
        android:gradientRadius="74%p"
        android:centerX="44%"
        android:centerY="42%"
        android:startColor="#245947"
        android:centerColor="#122E25"
        android:endColor="#081612" />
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
