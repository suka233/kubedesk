# App icons

The launcher icons, favicons, Android notification icon and in-app mark data
come from one pixel master in `masters/`. `generate.py` uses only the Python
standard library.

```sh
python3 -I tools/icons/generate.py                  # write every icon
python3 -I tools/icons/generate.py --check          # list files that differ, write nothing
python3 -I tools/icons/generate.py --master NAME    # draw from masters/NAME.txt instead
python3 -I tools/icons/generate.py preview OUT_DIR  # preview sheets (PNG) into OUT_DIR
python3 -I -m unittest discover -s tools/icons -p 'test_*.py'
```

The default master is `aurora`. Running the generator twice gives byte-identical
files.

## The master

```
name aurora
color O 0a1f3d
color P 145073
background O P
grid large 26
```

`background` takes one palette key for a solid plate or two for a vertical
gradient, with the top stop first. Each `grid` line is followed by that many
square-grid rows. `.` leaves the plate visible and every other character is a
palette key. `large` holds the detailed drawing and `notif` holds a monochrome
silhouette for the Android status bar. The optional `medium` and `small` grids
can supply redraws for small sizes. Aurora has a hand-drawn `medium` (24) and
`small` (16) grid, so icons of 16, 24, 32, 48, 64, 72 and 80 pixels are whole
multiples of a grid and keep hard edges. Its `notif` silhouette keeps the pointer
apart from the K with empty cells, because there is no outline colour.

## Scaling

- A size that is a whole multiple of the grid is a plain nearest-neighbour
  enlargement, so every edge stays sharp.
- Other sizes average the source area covered by each destination pixel, using
  premultiplied alpha and integer arithmetic.
- From 96 pixels up the `large` grid is used. At smaller sizes the generator
  selects the fitting grid with a scale closest to a whole number of pixels
  per cell, or the smallest grid if none fits.
- The plate gradient is drawn at the output resolution and covers the full
  height of the visible plate.

## What it writes

| Target | Files |
| --- | --- |
| macOS | `apps/desktop/macos/.../AppIcon.appiconset/app_icon_*.png`, named and sized by `Contents.json`. The plate is a fifth-power superellipse. From 128 pixels it spans 13/16 of the canvas, with a black shadow at 30% opacity. At 1024 pixels the plate spans 832 pixels and the shadow has a 14-pixel downward offset and 16-pixel Gaussian standard deviation. Smaller icons have a full-width plate. |
| iOS | `apps/mobile/ios/.../AppIcon.appiconset/Icon-App-*.png`, named and sized by its `Contents.json`. Full bleed, no alpha channel. |
| Android | `mipmap-*/ic_launcher.png` (48 to 192 px, rounded plate), `mipmap-*/ic_launcher_foreground.png` (108 dp layers with 2 dp cells and a centred 52 dp grid), `mipmap-anydpi-v26/ic_launcher.xml` and `drawable/ic_launcher_background.xml` (gradient across the visible 72 dp with padded ends). The `kd_texture` plugin has the single-colour `drawable/ic_stat_kubedesk.xml`. |
| Windows | `apps/desktop/windows/runner/resources/app_icon.ico` with 16, 24, 32, 48, 64, 128 and 256 pixel images (256 is PNG, the others 32-bit BMP). |
| Web | `apps/web-admin/public/favicon.svg` and `apps/web-client/public/favicon.svg`, with a `linearGradient` and crisp-edged `<rect>` elements from the smallest available art grid. |
| In-app mark | `apps/desktop/lib/features/onboarding/brand_mark_pixels.dart` and the same under `apps/mobile` export the palette, art grids and plate stops as Dart constants. `kBrandPixelPlate` holds the top colour for solid fills. `kBrandPixelPlateTop` and `kBrandPixelPlateBottom` provide both stops. |

The screen capture service uses the Android notification icon via
`setSmallIcon(R.drawable.ic_stat_kubedesk)`.

## Preview sheets

`preview OUT_DIR` writes `concepts.png` for the masters and `sizes-light.png`
and `sizes-dark.png` for every macOS, iOS, Android legacy and Windows size.
Images up to 192 pixels are shown at their original size and larger images as
thumbnails. The sheets include a 4x view of the smallest Windows sizes.
`adaptive-masks.png` shows the foreground with the 66 dp and 72 dp circles,
then the combined icon under a circle, squircle, rounded square and square on
both backgrounds.
