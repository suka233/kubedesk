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
DEFAULT_MASTER = "brick-monitor"

# From this size on the largest grid is always used; below it the grid whose
# cells come out closest to a whole number of pixels.
LARGE_FROM = 96
# Corner radius of the plate, as a share of its side.
PLATE_RADIUS = 0.225

MAC_SET = "apps/desktop/macos/Runner/Assets.xcassets/AppIcon.appiconset"
IOS_SET = "apps/mobile/ios/Runner/Assets.xcassets/AppIcon.appiconset"
ANDROID_RES = "apps/mobile/android/app/src/main/res"
WINDOWS_ICO = "apps/desktop/windows/runner/resources/app_icon.ico"
FAVICONS = ["apps/web-admin/public/favicon.svg", "apps/web-client/public/favicon.svg"]
DART_PIXELS = [
    "apps/desktop/lib/features/onboarding/brand_mark_pixels.dart",
    "apps/mobile/lib/features/onboarding/brand_mark_pixels.dart",
]
ICO_SIZES = [16, 24, 32, 48, 64, 128, 256]
# Android density -> pixels per dp.
DENSITIES = {"mdpi": 1, "hdpi": 1.5, "xhdpi": 2, "xxhdpi": 3, "xxxhdpi": 4}
# The adaptive layers are 108 dp; one pixel cell of the large grid is 2 dp,
# which is a whole number of pixels at every density.
ADAPTIVE_DP = 108
CELL_DP = 2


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
    sides = pixel_grids(master)
    if size >= LARGE_FROM:
        return sides[max(sides)]
    usable = [n for n in sides if n <= size] or [min(sides)]
    best = min(usable, key=lambda n: (abs(size / n - round(size / n)), -n))
    return sides[best]


def glyph(master, grid):
    """The pixels of a grid on a transparent square."""
    return px.render_grid(master.grids[grid], master.colors)


def tile(master, size):
    """Plate colour with the pixels on it, size x size, fully opaque."""
    grid = master.grids[grid_for(master, size)]
    n = len(grid)
    base = px.Image(n, n)
    base.fill_rect(0, 0, n, n, master.background)
    px.over(base, px.render_grid(grid, master.colors))
    return px.fit(base, size)


def rounded_tile(master, size):
    img = tile(master, size)
    px.apply_mask(img, px.plate_mask(size, PLATE_RADIUS * size))
    return img


def mac_icon(master, size):
    """macOS icon: rounded plate with a margin and a soft shadow.

    From 128 pixels up the plate is 13/16 of the canvas (824 of 1024 in the
    system template, rounded to a whole number of pixel cells). Smaller sizes
    are drawn edge to edge so the pixels stay sharp.
    """
    body = size * 13 // 16 if size >= 128 else size
    out = px.Image(size, size)
    off = (size - body) // 2
    plate = tile(master, body)
    full = px.plate_mask(body, PLATE_RADIUS * body)
    px.apply_mask(plate, full)
    if body < size:
        mask = bytearray(size * size)
        for y in range(body):
            row = (y + off) * size + off
            mask[row : row + body] = full[y * body : (y + 1) * body]
        out = soft_shadow(size, mask)
    px.over(out, plate, off, off)
    return out


def soft_shadow(size, mask):
    """Drop shadow under a body mask. Big canvases are blurred at a lower
    resolution, since a blur has no detail to lose."""
    f = max(1, size // 256)
    n = size // f
    small = bytearray(n * n)
    for y in range(n):
        for x in range(n):
            small[y * n + x] = mask[(y * f) * size + x * f]
    dy = max(1, round(size * 12 / 1024 / f))
    blur = max(1, round(size * 16 / 1024 / f))
    sh = px.shadow(n, small, dy, blur, 77)
    return px.scale_nearest(sh, f) if f > 1 else sh


def ios_icon(master, size):
    return tile(master, size)


def android_legacy(master, size):
    return rounded_tile(master, size)


def adaptive_foreground(master, density):
    """108 dp layer: the large grid, centred, 2 dp per cell (64 dp across, so
    inside the 66 dp safe zone), on a transparent background."""
    cell = int(CELL_DP * DENSITIES[density])
    size = int(ADAPTIVE_DP * DENSITIES[density])
    grid = glyph(master, "large")
    layer = px.Image(size, size)
    px.over(layer, px.scale_nearest(grid, cell), (size - grid.w * cell) // 2, (size - grid.h * cell) // 2)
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
    rows = master.grids[pixel_grids(master)[min(pixel_grids(master))]]
    n = len(rows)
    by_colour = {}
    for ch, x, y, w in runs(rows):
        by_colour.setdefault(ch, []).append((x, y, w))
    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {n} {n}" shape-rendering="crispEdges">',
        f'<rect width="{n}" height="{n}" rx="{PLATE_RADIUS * n:g}" fill="{hex_of(master.background)}"/>',
    ]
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
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<shape xmlns:android="http://schemas.android.com/apk/res/android"\n'
        '    android:shape="rectangle">\n'
        f'    <solid android:color="#FF{hex_of(master.background)[1:].upper()}" />\n'
        "</shape>\n"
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
        "/// The colour of the plate behind the pixels.",
        f"const int kBrandPixelPlate = {argb(master.background)};",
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
    files["flutter_packages/kd_texture/android/src/main/res/drawable/ic_stat_kubedesk.xml"] = stat_vector(master).encode()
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

DIGITS = {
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
    "x": "000101010101000",
    "A": "010101111101101",
    "B": "110101110101110",
    "C": "011100100100011",
}


def draw_text(img, x, y, text, rgba, scale=2):
    for ch in text:
        bits = DIGITS[ch]
        for i, b in enumerate(bits):
            if b == "1":
                cx = x + (i % 3) * scale
                cy = y + (i // 3) * scale
                img.fill_rect(cx, cy, cx + scale, cy + scale, rgba)
        x += 4 * scale
    return x


def text_width(text, scale=2):
    return len(text) * 4 * scale - scale


LIGHT_BG = (243, 244, 247, 255)
DARK_BG = (14, 16, 20, 255)


def sheet(w, h, bg):
    img = px.Image(w, h)
    img.fill_rect(0, 0, w, h, bg)
    return img


def preview_concepts(names):
    """One column per master: the big icon, then 16/24/32/48 and 4x zooms."""
    cols = []
    for name in names:
        m = load_master(name)
        cols.append((name, m))
    colw = 300
    pad = 24
    w = pad + len(cols) * (colw + pad)
    h = 720
    img = sheet(w, h, LIGHT_BG)
    for i, (name, m) in enumerate(cols):
        x = pad + i * (colw + pad)
        draw_text(img, x + 2, 4, "ABC"[i % 3], (60, 66, 80, 255), 3)
        px.over(img, rounded_tile(m, 256), x + 22, pad + 14)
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


def preview_sizes(master, bg, fg):
    """Every Windows size at 1:1, the small ones zoomed 4x, then the macOS,
    iOS and Android legacy looks."""
    sizes = [16, 24, 32, 48, 64, 128, 256]
    pad = 24
    gap = 24
    w = pad * 2 + sum(sizes) + gap * (len(sizes) - 1)
    img = sheet(w, pad + 256 + 40 + 192 + pad + 256 + pad, bg)
    x = pad
    for s in sizes:
        px.over(img, rounded_tile(master, s), x, pad + 256 - s)
        draw_text(img, x, pad + 256 + 10, str(s), fg)
        x += s + gap
    y = pad + 256 + 40
    x = pad
    for s in (16, 24, 32, 48):
        big = px.scale_nearest(rounded_tile(master, s), 4)
        px.over(img, big, x, y)
        x += big.w + gap
    y += 192 + pad
    x = pad
    px.over(img, mac_icon(master, 256), x, y)
    x += 256 + gap
    px.over(img, ios_icon(master, 180), x, y)
    x += 180 + gap
    px.over(img, android_legacy(master, 96), x, y)
    return img


def circle_mask(n):
    m = bytearray(n * n)
    r = n / 2
    for y in range(n):
        for x in range(n):
            if (x + 0.5 - r) ** 2 + (y + 0.5 - r) ** 2 <= r * r:
                m[y * n + x] = 255
    return m


def squircle_mask(n):
    m = bytearray(n * n)
    r = n / 2
    for y in range(n):
        for x in range(n):
            if abs((x + 0.5 - r) / r) ** 4 + abs((y + 0.5 - r) / r) ** 4 <= 1:
                m[y * n + x] = 255
    return m


def preview_adaptive(master):
    """The 108 dp adaptive icon at xhdpi under four launcher masks, and the
    foreground layer alone with the 66 dp safe circle drawn on it."""
    d = DENSITIES["xhdpi"]
    full = int(ADAPTIVE_DP * d)
    visible = int(72 * d)
    bg = px.Image(full, full)
    bg.fill_rect(0, 0, full, full, master.background)
    fg = adaptive_foreground(master, "xhdpi")
    layered = bg.copy()
    px.over(layered, fg)
    crop = px.Image(visible, visible)
    off = (full - visible) // 2
    for y in range(visible):
        i = ((y + off) * full + off) * 4
        crop.px[y * visible * 4 : (y + 1) * visible * 4] = layered.px[i : i + visible * 4]
    masks = [
        ("circle", circle_mask(visible)),
        ("squircle", squircle_mask(visible)),
        ("rounded", px.plate_mask(visible, visible * 0.22)),
        ("square", bytearray(b"\xff" * (visible * visible))),
    ]
    pad = 24
    w = pad + (full + pad) + len(masks) * (visible + pad)
    img = sheet(w, full + 2 * pad, LIGHT_BG)
    # Foreground layer on a checkerboard-free grey with the safe circle.
    layer = px.Image(full, full)
    layer.fill_rect(0, 0, full, full, (200, 204, 214, 255))
    px.over(layer, fg)
    r = 33 * d
    c = full / 2
    for y in range(full):
        for x in range(full):
            dist = ((x + 0.5 - c) ** 2 + (y + 0.5 - c) ** 2) ** 0.5
            if abs(dist - r) < 0.8:
                layer.px[(y * full + x) * 4 : (y * full + x) * 4 + 4] = bytes((220, 40, 60, 255))
            if abs(dist - 36 * d) < 0.8:
                layer.px[(y * full + x) * 4 : (y * full + x) * 4 + 4] = bytes((40, 160, 90, 255))
    px.over(img, layer, pad, pad)
    x = pad + full + pad
    for _, m in masks:
        piece = crop.copy()
        px.apply_mask(piece, m)
        px.over(img, piece, x, pad + (full - visible) // 2)
        x += visible + pad
    return img


def run_preview(out_dir, master_name):
    os.makedirs(out_dir, exist_ok=True)
    names = sorted(
        os.path.splitext(f)[0] for f in os.listdir(os.path.join(HERE, "masters")) if f.endswith(".txt")
    )
    m = load_master(master_name)
    outputs = {
        "concepts.png": preview_concepts(names),
        "sizes-light.png": preview_sizes(m, LIGHT_BG, (60, 66, 80, 255)),
        "sizes-dark.png": preview_sizes(m, DARK_BG, (200, 206, 220, 255)),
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
