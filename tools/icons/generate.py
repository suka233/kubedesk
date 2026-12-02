#!/usr/bin/env python3
"""Rebuilds every app icon from one pixel master.

    python3 -I tools/icons/generate.py                 write all icons
    python3 -I tools/icons/generate.py --check         fail if a file differs
    python3 -I tools/icons/generate.py --master NAME   use masters/NAME.txt
    python3 -I tools/icons/generate.py preview DIR     write preview sheets

Standard library only. See README.md.
"""

import argparse
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import pixels as px  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(HERE))
DEFAULT_MASTER = "aurora"

# From this size on the largest grid is always used; below it the grid whose
# cells come out closest to a whole number of pixels.
LARGE_FROM = 96
# Corner radius of the rounded plate used by Windows, Android legacy and web.
PLATE_RADIUS = 0.225

MAC_SET = "apps/desktop/macos/Runner/Assets.xcassets/AppIcon.appiconset"
IOS_SET = "apps/mobile/ios/Runner/Assets.xcassets/AppIcon.appiconset"
ANDROID_RES = "apps/mobile/android/app/src/main/res"
ANDROID_STAT = "flutter_packages/kd_texture/android/src/main/res/drawable/ic_stat_kubedesk.xml"
WINDOWS_ICO = "apps/desktop/windows/runner/resources/app_icon.ico"
FAVICONS = ["apps/web-admin/public/favicon.svg", "apps/web-client/public/favicon.svg"]
DART_PIXELS = [
    "apps/desktop/lib/features/onboarding/brand_mark_pixels.dart",
    "apps/mobile/lib/features/onboarding/brand_mark_pixels.dart",
]
ICO_SIZES = [16, 24, 32, 48, 64, 128, 256]
# Android density -> pixels per dp.
DENSITIES = {"mdpi": 1, "hdpi": 1.5, "xhdpi": 2, "xxhdpi": 3, "xxxhdpi": 4}
ADAPTIVE_DP = 108
ADAPTIVE_VIEWPORT_DP = 72
ADAPTIVE_SAFE_DP = 66
ADAPTIVE_INSET_DP = (ADAPTIVE_DP - ADAPTIVE_VIEWPORT_DP) // 2
# 2 dp keeps the pixels integral even at 1.5x density.
ADAPTIVE_CELL_DP = 2


# ---------------------------------------------------------------- master ---


def master_path(name):
    return os.path.join(HERE, "masters", name + ".txt")


def load_master(name):
    with open(master_path(name), encoding="utf-8") as f:
        return px.parse_master(f.read())


def hex_of(rgba):
    return "#%02x%02x%02x" % rgba[:3]


# ----------------------------------------------------------------- images ---


def pixel_grids(master):
    """{cells per side: grid name} for the grids that draw the icon."""
    return {len(rows): name for name, rows in master.grids.items() if name != "notif"}


def grid_for(master, size):
    """Name of the grid to draw a size x size icon from."""
    if size >= LARGE_FROM:
        return "large"
    sides = pixel_grids(master)
    usable = [n for n in sides if n <= size] or [min(sides)]
    best = min(usable, key=lambda n: (abs(size / n - round(size / n)), -n))
    return sides[best]


def glyph(master, grid):
    """The pixels of a grid on a transparent square."""
    return px.render_grid(master.grids[grid], master.colors)


def tile(master, size):
    """The opaque plate with the scaled artwork over it."""
    base = px.vertical_gradient(size, size, master.background, master.background_bottom)
    px.over(base, px.fit(glyph(master, grid_for(master, size)), size))
    return base


def rounded_tile(master, size):
    img = tile(master, size)
    px.apply_mask(img, px.plate_mask(size, PLATE_RADIUS * size))
    return img


def mac_icon(master, size):
    """macOS icon with a fifth-power superellipse plate.

    From 128 pixels up the plate is 13/16 of the canvas, with a drop shadow.
    At 1024 pixels this is 832 pixels, or 32 pixels per cell of the 26-cell
    grid. Smaller icon sizes are drawn edge to edge.
    """
    body = size * 13 // 16 if size >= 128 else size
    out = px.Image(size, size)
    off = (size - body) // 2
    plate = tile(master, body)
    coverage = px.superellipse_mask(body, 5)
    px.apply_mask(plate, coverage)
    if body < size:
        mask = bytearray(size * size)
        for y in range(body):
            row = (y + off) * size + off
            mask[row : row + body] = coverage[y * body : (y + 1) * body]
        scale = size / 1024
        out = px.shadow(size, mask, 14 * scale, 16 * scale, 0.3)
    px.over(out, plate, off, off)
    return out


def ios_icon(master, size):
    return tile(master, size)


def android_legacy(master, size):
    return rounded_tile(master, size)


def adaptive_foreground(master, density):
    """Centre the 2 dp cells of the large grid on a transparent 108 dp layer."""
    scale = DENSITIES[density]
    size = int(ADAPTIVE_DP * scale)
    cell = int(ADAPTIVE_CELL_DP * scale)
    grid = glyph(master, "large")
    inset = (size - grid.w * cell) // 2
    layer = px.Image(size, size)
    px.over(layer, px.scale_nearest(grid, cell), inset, inset)
    return layer


def ico_bytes(master):
    return px.encode_ico([rounded_tile(master, s) for s in ICO_SIZES])


# ----------------------------------------------------------------- text ---


def runs(rows):
    """[(char, x, y, width)] of horizontal same-colour runs."""
    out = []
    for y, row in enumerate(rows):
        x = 0
        while x < len(row):
            ch = row[x]
            end = x
            while end < len(row) and row[end] == ch:
                end += 1
            if ch != ".":
                out.append((ch, x, y, end - x))
            x = end
    return out


def favicon_svg(master):
    sides = pixel_grids(master)
    rows = master.grids[sides[min(sides)]]
    n = len(rows)
    by_colour = {}
    for ch, x, y, w in runs(rows):
        by_colour.setdefault(ch, []).append((x, y, w))
    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {n} {n}" shape-rendering="crispEdges">',
    ]
    top, bottom = hex_of(master.background), hex_of(master.background_bottom)
    fill = top
    if top != bottom:
        parts += [
            '<defs>',
            '<linearGradient id="plate" x1="0%" y1="0%" x2="0%" y2="100%">',
            f'<stop offset="0%" stop-color="{top}"/>',
            f'<stop offset="100%" stop-color="{bottom}"/>',
            '</linearGradient>',
            '</defs>',
        ]
        fill = "url(#plate)"
    parts.append(f'<rect width="{n}" height="{n}" rx="{PLATE_RADIUS * n:g}" fill="{fill}"/>')
    for ch in sorted(by_colour):
        parts.append(f'<g fill="{hex_of(master.colors[ch])}">')
        for x, y, w in by_colour[ch]:
            parts.append(f'<rect x="{x}" y="{y}" width="{w}" height="1"/>')
        parts.append("</g>")
    parts.append("</svg>")
    return "\n".join(parts) + "\n"


def stat_vector(master):
    """Single-colour vector for the Android status bar, from the notif grid."""
    rows = ["".join("#" if c != "." else "." for c in r) for r in master.grids["notif"]]
    n = len(rows)
    data = "".join(f"M{x},{y}h{w}v1h-{w}z" for _, x, y, w in runs(rows))
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
        '    android:width="24dp"\n'
        '    android:height="24dp"\n'
        f'    android:viewportWidth="{n}"\n'
        f'    android:viewportHeight="{n}">\n'
        '    <path\n'
        '        android:fillColor="#FFFFFFFF"\n'
        f'        android:pathData="{data}" />\n'
        "</vector>\n"
    )


def adaptive_xml():
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@drawable/ic_launcher_background" />\n'
        '    <foreground android:drawable="@mipmap/ic_launcher_foreground" />\n'
        "</adaptive-icon>\n"
    )


def adaptive_background_xml(master):
    top = "#FF%02X%02X%02X" % master.background[:3]
    bottom = "#FF%02X%02X%02X" % master.background_bottom[:3]
    if top == bottom:
        return (
            '<?xml version="1.0" encoding="utf-8"?>\n'
            '<shape xmlns:android="http://schemas.android.com/apk/res/android"\n'
            '    android:shape="rectangle">\n'
            f'    <solid android:color="{top}" />\n'
            '</shape>\n'
        )
    # Android shows the centre 72 dp of the 108 dp layer. Clamp the stops
    # through the extra padding so the background stays opaque during motion.
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
        '    xmlns:aapt="http://schemas.android.com/aapt"\n'
        f'    android:width="{ADAPTIVE_DP}dp"\n'
        f'    android:height="{ADAPTIVE_DP}dp"\n'
        f'    android:viewportWidth="{ADAPTIVE_DP}"\n'
        f'    android:viewportHeight="{ADAPTIVE_DP}">\n'
        f'    <path android:pathData="M0,0H{ADAPTIVE_DP}V{ADAPTIVE_DP}H0Z">\n'
        '        <aapt:attr name="android:fillColor">\n'
        '            <gradient android:type="linear"\n'
        '                android:tileMode="clamp"\n'
        '                android:startX="0"\n'
        f'                android:startY="{ADAPTIVE_INSET_DP}"\n'
        '                android:endX="0"\n'
        f'                android:endY="{ADAPTIVE_DP - ADAPTIVE_INSET_DP}"\n'
        f'                android:startColor="{top}"\n'
        f'                android:endColor="{bottom}" />\n'
        '        </aapt:attr>\n'
        '    </path>\n'
        '</vector>\n'
    )


def dart_pixels(master):
    def argb(rgba):
        return "0xFF%02X%02X%02X" % rgba[:3]

    lines = [
        "// Generated by tools/icons/generate.py from the pixel master. Do not edit.",
        "",
        "/// Colours of the brand pixel art, by the character the grids use for them.",
        "const Map<String, int> kBrandPixelColors = {",
    ]
    for ch in sorted(master.colors):
        lines.append(f"  '{ch}': {argb(master.colors[ch])},")
    lines += [
        "};",
        "",
        "/// The solid plate colour, taken from the top of the gradient.",
        f"const int kBrandPixelPlate = {argb(master.background)};",
        "",
        "/// The top stop of the plate gradient.",
        "const int kBrandPixelPlateTop = kBrandPixelPlate;",
        "",
        "/// The bottom stop of the plate gradient.",
        f"const int kBrandPixelPlateBottom = {argb(master.background_bottom)};",
    ]
    sides = pixel_grids(master)
    lines += [
        "",
        "/// Pixel grids from the simplest to the most detailed; '.' is transparent.",
        "const List<List<String>> kBrandPixelGrids = [",
    ]
    for n in sorted(sides):
        lines.append("  [")
        lines += [f"    '{r}'," for r in master.grids[sides[n]]]
        lines.append("  ],")
    lines.append("];")
    return "\n".join(lines) + "\n"


# ---------------------------------------------------------------- targets ---


def appiconset_sizes(path):
    """filename -> pixel size, read from an Xcode Contents.json."""
    with open(os.path.join(ROOT, path, "Contents.json"), encoding="utf-8") as f:
        contents = json.load(f)
    sizes = {}
    for item in contents["images"]:
        side = float(item["size"].split("x")[0])
        scale = float(item["scale"].rstrip("x"))
        pixels = round(side * scale)
        name = item["filename"]
        if sizes.setdefault(name, pixels) != pixels:
            raise ValueError(f"{path}: {name} is listed with two sizes")
    return sizes


def build(master):
    """{path relative to the repository root: bytes}"""
    files = {}
    for name, size in appiconset_sizes(MAC_SET).items():
        files[f"{MAC_SET}/{name}"] = px.encode_png(mac_icon(master, size))
    for name, size in appiconset_sizes(IOS_SET).items():
        files[f"{IOS_SET}/{name}"] = px.encode_png(ios_icon(master, size), alpha=False)
    for density, scale in DENSITIES.items():
        legacy = int(48 * scale)
        files[f"{ANDROID_RES}/mipmap-{density}/ic_launcher.png"] = px.encode_png(
            android_legacy(master, legacy)
        )
        files[f"{ANDROID_RES}/mipmap-{density}/ic_launcher_foreground.png"] = px.encode_png(
            adaptive_foreground(master, density)
        )
    files[f"{ANDROID_RES}/mipmap-anydpi-v26/ic_launcher.xml"] = adaptive_xml().encode()
    files[f"{ANDROID_RES}/drawable/ic_launcher_background.xml"] = adaptive_background_xml(master).encode()
    files[ANDROID_STAT] = stat_vector(master).encode()
    files[WINDOWS_ICO] = ico_bytes(master)
    svg = favicon_svg(master).encode()
    for path in FAVICONS:
        files[path] = svg
    dart = dart_pixels(master).encode()
    for path in DART_PIXELS:
        files[path] = dart
    return files


def write_files(files):
    for rel, data in files.items():
        path = os.path.join(ROOT, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as f:
            f.write(data)


def check_files(files):
    stale = []
    for rel, data in files.items():
        path = os.path.join(ROOT, rel)
        try:
            with open(path, "rb") as f:
                same = f.read() == data
        except FileNotFoundError:
            same = False
        if not same:
            stale.append(rel)
    return stale


# ---------------------------------------------------------------- preview ---

PREVIEW_FONT = {
    "0": "111101101101111",
    "1": "010110010010111",
    "2": "111001111100111",
    "3": "111001111001111",
    "4": "101101111001001",
    "5": "111100111001111",
    "6": "111100111101111",
    "7": "111001001001001",
    "8": "111101111101111",
    "9": "111101111001111",
    "A": "010101111101101",
    "C": "011100100100011",
    "D": "110101101101110",
    "I": "111010010010111",
    "L": "100100100100111",
    "M": "101111111101101",
    "N": "101111111111101",
    "O": "111101101101111",
    "R": "110101110101101",
    "S": "011100010001110",
    "W": "101101111111101",
    "x": "000101010101000",
}


def draw_text(img, x, y, text, rgba, scale=2):
    for ch in text:
        bits = PREVIEW_FONT[ch]
        for i, b in enumerate(bits):
            if b == "1":
                cx = x + (i % 3) * scale
                cy = y + (i // 3) * scale
                img.fill_rect(cx, cy, cx + scale, cy + scale, rgba)
        x += 4 * scale
    return x


LIGHT_BG = (243, 244, 247, 255)
DARK_BG = (14, 16, 20, 255)


def sheet(w, h, bg):
    img = px.Image(w, h)
    img.fill_rect(0, 0, w, h, bg)
    return img


def preview_concepts(names):
    """One column per master: the big icon, then 16/24/32/48 and 4x zooms."""
    colw = 312
    pad = 24
    w = pad + len(names) * (colw + pad)
    h = 720
    img = sheet(w, h, LIGHT_BG)
    for i, name in enumerate(names):
        m = load_master(name)
        x = pad + i * (colw + pad)
        px.over(img, rounded_tile(m, 256), x + (colw - 256) // 2, pad)
        y = pad + 256 + 42
        cx = x
        for s in (16, 24, 32, 48):
            px.over(img, rounded_tile(m, s), cx, y)
            cx += s + 12
        y += 48 + 20
        cx = x
        for s in (16, 24, 32):
            big = px.scale_nearest(rounded_tile(m, s), 4)
            px.over(img, big, cx, y)
            cx += big.w + 12
        # The same icon on a dark ground.
        dark = px.Image(colw, 110)
        dark.fill_rect(0, 0, colw, 110, DARK_BG)
        cx = 12
        for s in (16, 24, 32, 48, 64):
            px.over(dark, rounded_tile(m, s), cx, 20)
            cx += s + 12
        px.over(img, dark, x, h - 110 - pad)
    return img


def preview_rows(master):
    """Labelled previews of every size, with large assets shown as thumbnails."""
    targets = (
        ("MACOS", mac_icon, sorted(set(appiconset_sizes(MAC_SET).values()))),
        ("IOS", ios_icon, sorted(set(appiconset_sizes(IOS_SET).values()))),
        ("ANDROID", android_legacy, [int(48 * scale) for scale in DENSITIES.values()]),
        ("WINDOWS", rounded_tile, ICO_SIZES),
    )
    rows = []
    for label, render, sizes in targets:
        images = []
        for size in sizes:
            img = render(master, size)
            if size > 192:
                img = px.area_resize(img, 192, 192)
            images.append((str(size), img))
        rows.append((label, images))
    rows.append(("SMALL", [(f"{s}x4", px.scale_nearest(rounded_tile(master, s), 4)) for s in ICO_SIZES[:4]]))
    return rows


def preview_sizes(rows, bg, fg):
    pad = 24
    gap = 16
    widths = [sum(image.w for _, image in row) + gap * (len(row) - 1) for _, row in rows]
    heights = [max(image.h for _, image in row) for _, row in rows]
    img = sheet(2 * pad + max(widths), pad + sum(height + 52 for height in heights), bg)
    y = pad
    for (label, row), height in zip(rows, heights):
        draw_text(img, pad, y, label, fg)
        baseline = y + 22 + height
        x = pad
        for size, icon in row:
            px.over(img, icon, x, baseline - icon.h)
            draw_text(img, x, baseline + 6, size, fg, scale=1)
            x += icon.w + gap
        y += height + 52
    return img


def preview_adaptive(master):
    """Show the adaptive icon under four launcher masks at xhdpi."""
    density = DENSITIES["xhdpi"]
    full = int(ADAPTIVE_DP * density)
    visible = int(ADAPTIVE_VIEWPORT_DP * density)
    fg = adaptive_foreground(master, "xhdpi")
    off = (full - visible) // 2
    crop = px.vertical_gradient(visible, visible, master.background, master.background_bottom)
    px.over(crop, fg, -off, -off)
    masks = [
        px.superellipse_mask(visible, 2),
        px.superellipse_mask(visible, 4),
        px.plate_mask(visible, visible * 0.22),
    ]
    pieces = []
    for mask in masks:
        piece = crop.copy()
        px.apply_mask(piece, mask)
        pieces.append(piece)
    pieces.append(crop)
    pad = 24
    w = full + 2 * pad + len(pieces) * (visible + pad)
    row_height = full + 2 * pad
    img = sheet(w, 2 * row_height, LIGHT_BG)
    img.fill_rect(0, row_height, w, img.h, DARK_BG)
    # The red and green circles show the safe and visible areas respectively.
    layer = sheet(full, full, (200, 204, 214, 255))
    px.over(layer, fg)
    safe_radius = ADAPTIVE_SAFE_DP * density / 2
    centre = full / 2
    for y in range(full):
        for x in range(full):
            dist = ((x + 0.5 - centre) ** 2 + (y + 0.5 - centre) ** 2) ** 0.5
            if abs(dist - safe_radius) < 0.8:
                layer.px[(y * full + x) * 4 : (y * full + x) * 4 + 4] = bytes((220, 40, 60, 255))
            if abs(dist - visible / 2) < 0.8:
                layer.px[(y * full + x) * 4 : (y * full + x) * 4 + 4] = bytes((40, 160, 90, 255))
    for y in (pad, row_height + pad):
        px.over(img, layer, pad, y)
        x = full + 2 * pad
        for piece in pieces:
            px.over(img, piece, x, y + off)
            x += visible + pad
    return img


def run_preview(out_dir, master_name):
    os.makedirs(out_dir, exist_ok=True)
    names = sorted(
        os.path.splitext(f)[0] for f in os.listdir(os.path.join(HERE, "masters")) if f.endswith(".txt")
    )
    m = load_master(master_name)
    rows = preview_rows(m)
    outputs = {
        "concepts.png": preview_concepts(names),
        "sizes-light.png": preview_sizes(rows, LIGHT_BG, (60, 66, 80, 255)),
        "sizes-dark.png": preview_sizes(rows, DARK_BG, (200, 206, 220, 255)),
        "adaptive-masks.png": preview_adaptive(m),
    }
    for name, img in outputs.items():
        with open(os.path.join(out_dir, name), "wb") as f:
            f.write(px.encode_png(img))
        print("wrote", os.path.join(out_dir, name))


# ------------------------------------------------------------------- main ---


def main(argv):
    parser = argparse.ArgumentParser(description="Rebuild the app icons from the pixel master.")
    parser.add_argument("command", nargs="?", choices=["build", "preview"], default="build")
    parser.add_argument("out", nargs="?", help="folder for the preview sheets")
    parser.add_argument("--master", default=DEFAULT_MASTER, help="masters/NAME.txt to draw from")
    parser.add_argument("--check", action="store_true", help="report files that differ, write nothing")
    args = parser.parse_args(argv)
    if args.command == "preview":
        if not args.out:
            parser.error("preview needs an output folder")
        run_preview(args.out, args.master)
        return 0
    files = build(load_master(args.master))
    if args.check:
        stale = check_files(files)
        for rel in stale:
            print("differs:", rel)
        print(f"{len(files) - len(stale)} of {len(files)} files up to date")
        return 1 if stale else 0
    write_files(files)
    print(f"wrote {len(files)} files")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
