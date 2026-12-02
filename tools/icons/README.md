# App icons

Every icon of the apps is drawn from one pixel master, a text file in
`masters/`. The script `generate.py` turns it into all the image files, using
only the Python standard library (`zlib`, `struct`, `json`).

```sh
python3 -I tools/icons/generate.py                  # write every icon
python3 -I tools/icons/generate.py --check          # list files that differ, write nothing
python3 -I tools/icons/generate.py --master NAME    # draw from masters/NAME.txt instead
python3 -I tools/icons/generate.py preview OUT_DIR  # preview sheets (PNG) into OUT_DIR
python3 -I -m unittest discover -s tools/icons -p 'test_*.py'
```

Running it twice gives byte-identical files. The default master is
`brick-monitor`; the other two are alternative directions with the same grids,
so `--master iso-brick` or `--master window-link` swaps the whole icon set.

## The master

```
name brick-monitor
color B 2f5bea           one character per palette entry
background B             the plate colour behind the pixels
grid large 32            then 32 rows of 32 characters, '.' is transparent
grid medium 24           optional
grid small 16
grid notif 12            silhouette for the status bar; any cell but '.' is opaque
```

The plate is the flat background; the grids hold the brick artwork on top of
it. `large` is the detailed drawing. `medium` and `small` are simplified
redraws for small sizes, so a 16 or 24 pixel icon is drawn cell by cell instead
of being a shrunken copy.

## Scaling

- A size that is a whole multiple of the grid is a plain nearest-neighbour
  enlargement, so every edge stays sharp.
- Any other size is first enlarged by the next whole multiple and then reduced
  by area averaging (in premultiplied alpha, with integer arithmetic).
- From 96 pixels up the `large` grid is used. Below that, the grid whose cells
  come out closest to a whole number of pixels: 16 uses `small`, 24 uses
  `medium`, 32 and 64 use `large` (1x and 2x), 48 and 72 use `medium` (2x, 3x).

## What it writes

| Target | Files |
| --- | --- |
| macOS | `apps/desktop/macos/.../AppIcon.appiconset/app_icon_*.png`, named and sized by its `Contents.json`. From 128 pixels the plate is 13/16 of the canvas (832 of 1024), rounded, with a soft shadow; smaller sizes are edge to edge. |
| iOS | `apps/mobile/ios/.../AppIcon.appiconset/Icon-App-*.png`, named and sized by its `Contents.json`. Full bleed, no alpha channel. |
| Android | `mipmap-*/ic_launcher.png` (48 to 192 px, rounded plate); `mipmap-*/ic_launcher_foreground.png` (108 dp layers, 2 dp per cell, 64 dp across, inside the 66 dp safe zone); `mipmap-anydpi-v26/ic_launcher.xml`; `drawable/ic_launcher_background.xml` (the plate colour); `drawable/ic_stat_kubedesk.xml` (single-colour status bar icon). |
| Windows | `apps/desktop/windows/runner/resources/app_icon.ico` with 16, 24, 32, 48, 64, 128 and 256 pixel images (256 is PNG, the others 32-bit BMP). |
| Web | `apps/web-admin/public/favicon.svg` and `apps/web-client/public/favicon.svg`, the 16 x 16 grid as `<rect>` elements with `shape-rendering="crispEdges"`. |
| In-app mark | `apps/desktop/lib/features/onboarding/brand_mark_pixels.dart` and the same under `apps/mobile`: the palette and the grids as Dart constants, read by `BrandMark`. |

The Android notification icon is only a resource; set it with
`setSmallIcon(R.drawable.ic_stat_kubedesk)` where the notification is built.

## Preview sheets

`preview OUT_DIR` writes `concepts.png` (every master side by side),
`sizes-light.png` and `sizes-dark.png` (all Windows sizes at 1:1, the small ones
zoomed, plus the macOS, iOS and Android legacy looks) and `adaptive-masks.png`
(the Android layers under a circle, a squircle, a rounded square and a square;
the left tile shows the foreground with the 66 dp and 72 dp circles).
