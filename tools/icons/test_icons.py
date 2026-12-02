"""Checks on the generated icons. Run from the repository root:

    python3 -I -m unittest discover -s tools/icons -p 'test_*.py'
"""

import json
import os
import re
import sys
import unittest
import xml.etree.ElementTree as ET

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import generate as gen  # noqa: E402
import pixels as px  # noqa: E402


def read(rel):
    with open(os.path.join(gen.ROOT, rel), "rb") as f:
        return f.read()


class MasterTests(unittest.TestCase):
    def test_aurora_is_the_default(self):
        master = gen.load_master(gen.DEFAULT_MASTER)
        self.assertEqual(master.name, "aurora")
        self.assertEqual(master.size("large"), 26)
        self.assertEqual(master.size("notif"), 12)
        self.assertEqual(master.background, (10, 31, 61, 255))
        self.assertEqual(master.background_bottom, (20, 80, 115, 255))

    def test_one_background_colour_is_solid(self):
        master = px.parse_master("color T 102030\nbackground T\ngrid large 1\n.\n")
        self.assertEqual(master.background, (16, 32, 48, 255))
        self.assertEqual(master.background_bottom, master.background)
        self.assertEqual(gen.tile(master, 3).px, bytes(master.background) * 9)
        self.assertIn('fill="#102030"', gen.favicon_svg(master))
        self.assertIn('<solid android:color="#FF102030" />', gen.adaptive_background_xml(master))

    def test_invalid_background_stops_are_rejected(self):
        for stops in ("", "Z", "T Z", "T T T"):
            with self.subTest(stops=stops), self.assertRaisesRegex(ValueError, "background"):
                px.parse_master(f"color T 102030\nbackground {stops}\n")

    def test_missing_small_grids_fall_back_to_large(self):
        master = gen.load_master(gen.DEFAULT_MASTER)
        del master.grids["medium"], master.grids["small"]
        for size in (16, 24, 26, 32, 52, 78, 96, 1024):
            self.assertEqual(gen.grid_for(master, size), "large", size)

    def test_aurora_draws_small_sizes_from_their_own_grids(self):
        master = gen.load_master(gen.DEFAULT_MASTER)
        self.assertEqual((master.size("medium"), master.size("small")), (24, 16))
        chosen = {size: gen.grid_for(master, size) for size in (16, 24, 32, 48, 64, 72, 80, 96, 128)}
        self.assertEqual(
            chosen,
            {16: "small", 24: "medium", 32: "small", 48: "medium", 64: "small", 72: "medium", 80: "small", 96: "large", 128: "large"},
        )

    def test_every_art_grid_shows_the_k_and_the_pointer(self):
        master = gen.load_master(gen.DEFAULT_MASTER)
        for name in ("large", "medium", "small"):
            ink = "".join(master.grids[name])
            for key in "ABCDEF":
                self.assertIn(key, ink, f"{name} has no {key}")
            # The pointer is a white body with a dark outline.
            self.assertGreaterEqual(ink.count("W"), 5, name)
            self.assertGreaterEqual(ink.count("O"), 8, name)
            self.assertNotIn("P", ink, name)

    def test_small_art_stays_clear_of_the_rounded_plate_corners(self):
        master = gen.load_master(gen.DEFAULT_MASTER)
        for name, size in (("small", 16), ("medium", 24)):
            plate = gen.rounded_tile(master, size)
            for y, row in enumerate(master.grids[name]):
                for x, ch in enumerate(row):
                    if ch != ".":
                        self.assertEqual(plate.get(x, y)[3], 255, (name, x, y))
                        self.assertEqual(plate.get(x, y)[:3], master.colors[ch][:3], (name, x, y))
            ink = [(x, y) for y, row in enumerate(master.grids[name]) for x, ch in enumerate(row) if ch != "."]
            xs, ys = [x for x, _ in ink], [y for _, y in ink]
            margin = 2 if name == "small" else 3
            self.assertGreaterEqual(min(xs), margin, name)
            self.assertGreaterEqual(min(ys), margin, name)
            self.assertLessEqual(max(xs), size - 1 - margin, name)
            self.assertLessEqual(max(ys), size - 1 - margin, name)

    def test_whole_multiples_of_a_small_grid_have_hard_edges(self):
        master = gen.load_master(gen.DEFAULT_MASTER)
        for size in (16, 32, 48, 64, 72, 80):
            name = gen.grid_for(master, size)
            cells = master.size(name)
            self.assertEqual(size % cells, 0, size)
            scale = size // cells
            img = gen.tile(master, size)
            for y, row in enumerate(master.grids[name]):
                for x, ch in enumerate(row):
                    if ch == ".":
                        continue
                    want = master.colors[ch]
                    for dy, dx in ((0, 0), (scale - 1, 0), (0, scale - 1), (scale - 1, scale - 1)):
                        self.assertEqual(img.get(x * scale + dx, y * scale + dy), want, (size, x, y))

    def test_status_bar_silhouette_is_the_k_and_a_separate_pointer(self):
        master = gen.load_master(gen.DEFAULT_MASTER)
        rows = master.grids["notif"]
        self.assertEqual(master.size("notif"), 12)
        self.assertEqual(len({ch for row in rows for ch in row} - {"."}), 1)
        cells = {(x, y) for y, row in enumerate(rows) for x, ch in enumerate(row) if ch != "."}
        self.assertTrue(all(1 <= x <= 10 and 1 <= y <= 10 for x, y in cells), "keep one cell of padding")
        pieces = []
        todo = set(cells)
        while todo:
            stack = [todo.pop()]
            piece = set(stack)
            while stack:
                x, y = stack.pop()
                for dx in (-1, 0, 1):
                    for dy in (-1, 0, 1):
                        near = (x + dx, y + dy)
                        if near in todo:
                            todo.remove(near)
                            piece.add(near)
                            stack.append(near)
            pieces.append(piece)
        # With no outline colour the pointer is kept apart from the K by empty cells.
        self.assertEqual(len(pieces), 2)
        k, pointer = sorted(pieces, key=len, reverse=True)
        self.assertGreater(len(k), len(pointer))

    def test_grid_choice_prefers_even_cells(self):
        master = gen.load_master(gen.DEFAULT_MASTER)
        master.grids["medium"] = ["." * 24] * 24
        master.grids["small"] = ["." * 16] * 16
        sizes = (16, 24, 26, 32, 48, 52, 72, 78, 96, 1024)
        choices = [gen.grid_for(master, size) for size in sizes]
        self.assertEqual(
            choices,
            ["small", "medium", "large", "small", "medium", "large", "medium", "large", "large", "large"],
        )


class ResampleTests(unittest.TestCase):
    def test_gradient_spans_the_output_instead_of_stepping_by_grid_cell(self):
        master = px.parse_master(
            "color T 000810\ncolor B 804010\ncolor R ff0000\nbackground T B\ngrid large 2\nR.\n..\n"
        )
        img = gen.tile(master, 5)
        self.assertEqual([img.get(4, y) for y in range(img.h)], [
            (0, 8, 16, 255), (32, 22, 16, 255), (64, 36, 16, 255), (96, 50, 16, 255), (128, 64, 16, 255),
        ])
        self.assertEqual(img.get(0, 0), (255, 0, 0, 255))

    def test_whole_multiples_are_nearest_neighbour(self):
        img = px.render_grid(["R.", ".R"], {"R": (255, 0, 0, 255)})
        big = px.fit(img, 8)
        self.assertEqual(big.get(0, 0), (255, 0, 0, 255))
        self.assertEqual(big.get(3, 3), (255, 0, 0, 255))
        self.assertEqual(big.get(4, 0), (0, 0, 0, 0))
        self.assertEqual(big.get(4, 4), (255, 0, 0, 255))

    def test_other_sizes_are_area_averages(self):
        img = px.render_grid(["R.", ".R"], {"R": (200, 0, 0, 255)})
        out = px.fit(img, 3)
        self.assertEqual((out.w, out.h), (3, 3))
        # The centre pixel covers a quarter of each of the four cells.
        r, g, b, a = out.get(1, 1)
        self.assertEqual((r, g, b), (200, 0, 0))
        self.assertEqual(a, 128)

    def test_png_round_trip(self):
        img = px.render_grid(["R.", ".R"], {"R": (1, 2, 3, 255)})
        back = px.decode_png(px.encode_png(img))
        self.assertEqual(bytes(back.px), bytes(img.px))


class ShapeTests(unittest.TestCase):
    def test_fifth_power_superellipse_covers_the_expected_subpixels(self):
        size = 13
        mask = px.superellipse_mask(size, 5)
        for y in range(size):
            for x in range(size):
                covered = 0
                for j in range(4):
                    for i in range(4):
                        dx = 2 * (x + (i + 0.5) / 4) / size - 1
                        dy = 2 * (y + (j + 0.5) / 4) / size - 1
                        covered += abs(dx) ** 5 + abs(dy) ** 5 <= 1
                self.assertEqual(mask[y * size + x], (covered * 255 + 8) // 16)

    def test_gaussian_shadow_is_offset_and_fades_on_both_sides(self):
        size = 41
        mask = bytearray(size * size)
        for y in range(10, 31):
            mask[y * size + 10 : y * size + 31] = b"\xff" * 21
        img = px.shadow(size, mask, 3, 2, 0.3)
        self.assertEqual(img.get(20, 23), (0, 0, 0, 77))
        self.assertEqual(img.get(20, 12), img.get(20, 34))
        self.assertGreater(img.get(20, 13)[3], img.get(20, 12)[3])
        self.assertGreater(img.get(20, 12)[3], img.get(20, 11)[3])


class OutputTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.master = gen.load_master(gen.DEFAULT_MASTER)
        cls.files = gen.build(cls.master)

    def test_files_on_disk_are_up_to_date(self):
        self.assertEqual(gen.check_files(self.files), [])

    def test_a_second_run_gives_the_same_bytes(self):
        again = gen.build(self.master)
        self.assertEqual(again, self.files)

    def test_appiconset_pngs_match_contents_json(self):
        for folder in (gen.MAC_SET, gen.IOS_SET):
            contents = json.loads(read(f"{folder}/Contents.json"))
            for item in contents["images"]:
                want = round(float(item["size"].split("x")[0]) * float(item["scale"].rstrip("x")))
                w, h, _ = px.png_info(read(f"{folder}/{item['filename']}"))
                self.assertEqual((w, h), (want, want), item["filename"])

    def test_ios_icons_have_no_alpha_channel(self):
        contents = json.loads(read(f"{gen.IOS_SET}/Contents.json"))
        for item in contents["images"]:
            _, _, colour_type = px.png_info(read(f"{gen.IOS_SET}/{item['filename']}"))
            self.assertEqual(colour_type, 2, item["filename"])

    def test_mac_icons_leave_a_margin_from_128_up(self):
        for size in (128, 256, 512, 1024):
            img = px.decode_png(read(f"{gen.MAC_SET}/app_icon_{size}.png"))
            self.assertEqual(img.get(0, 0)[3], 0, size)
            self.assertEqual(img.get(size // 2, size // 2 - size // 3)[3] > 0, True, size)
            body = size * 13 // 16
            margin = (size - body) // 2
            self.assertEqual(img.get(size // 2, margin + 2)[3], 255, size)
            self.assertLess(img.get(size // 2, margin - 3)[3], 100, size)
            self.assertEqual(img.get(size // 2, margin), self.master.background, size)
            self.assertEqual(img.get(size // 2, margin + body - 1), self.master.background_bottom, size)
            # All four larger sizes are multiples of the 26-cell plate.
            cell = body // self.master.size("large")
            self.assertEqual(body, 26 * cell, size)
            for y, row in enumerate(self.master.grids["large"]):
                for x, ch in enumerate(row):
                    if ch == ".":
                        continue
                    left, top = margin + cell * x, margin + cell * y
                    want = self.master.colors[ch]
                    self.assertEqual(img.get(left, top), want, (size, x, y))
                    self.assertEqual(img.get(left + cell - 1, top + cell - 1), want, (size, x, y))

    def test_full_bleed_and_rounded_rasters_use_the_ends_of_the_gradient(self):
        images = (
            px.decode_png(read(f"{gen.IOS_SET}/Icon-App-60x60@3x.png")),
            px.decode_png(read(f"{gen.ANDROID_RES}/mipmap-mdpi/ic_launcher.png")),
            gen.rounded_tile(self.master, 16),
        )
        for img in images:
            self.assertEqual(img.get(img.w // 2, 0), self.master.background)
            self.assertEqual(img.get(img.w // 2, img.h - 1), self.master.background_bottom)

    def test_ico_holds_the_seven_windows_sizes(self):
        entries = px.parse_ico(read(gen.WINDOWS_ICO))
        self.assertEqual([(w, h) for w, h, _, _ in entries], [(s, s) for s in (16, 24, 32, 48, 64, 128, 256)])
        self.assertTrue(all(bits == 32 for _, _, bits, _ in entries))
        self.assertEqual([png for *_, png in entries], [False] * 6 + [True])

    def test_android_launcher_sizes(self):
        for density, scale in gen.DENSITIES.items():
            res = f"{gen.ANDROID_RES}/mipmap-{density}"
            legacy = int(48 * scale)
            self.assertEqual(px.png_info(read(f"{res}/ic_launcher.png"))[:2], (legacy, legacy))
            layer = int(108 * scale)
            self.assertEqual(px.png_info(read(f"{res}/ic_launcher_foreground.png"))[:2], (layer, layer))

    def test_adaptive_foreground_uses_whole_cells_inside_the_safe_circle(self):
        grid = self.master.grids["large"]
        for density, scale in gen.DENSITIES.items():
            img = px.decode_png(read(f"{gen.ANDROID_RES}/mipmap-{density}/ic_launcher_foreground.png"))
            centre = img.w / 2
            limit = 33 * scale
            cell = int(2 * scale)
            inset = (img.w - 26 * cell) // 2
            ink_cells = 0
            for y, row in enumerate(grid):
                for x, ch in enumerate(row):
                    if ch == ".":
                        continue
                    ink_cells += 1
                    left, top = inset + x * cell, inset + y * cell
                    dx = max(abs(left - centre), abs(left + cell - centre))
                    dy = max(abs(top - centre), abs(top + cell - centre))
                    self.assertLessEqual(dx * dx + dy * dy, limit * limit, (density, x, y))
                    want = bytes(self.master.colors[ch]) * cell
                    for line in range(top, top + cell):
                        start = (line * img.w + left) * 4
                        self.assertEqual(img.px[start : start + 4 * cell], want, (density, x, y))
            self.assertEqual(sum(img.px[3::4]), ink_cells * cell * cell * 255, density)

    def test_android_xml_is_well_formed_and_linked(self):
        ns = "{http://schemas.android.com/apk/res/android}"
        adaptive = ET.fromstring(read(f"{gen.ANDROID_RES}/mipmap-anydpi-v26/ic_launcher.xml"))
        self.assertEqual(adaptive.tag, "adaptive-icon")
        self.assertEqual(adaptive.find("background").get(ns + "drawable"), "@drawable/ic_launcher_background")
        self.assertEqual(adaptive.find("foreground").get(ns + "drawable"), "@mipmap/ic_launcher_foreground")
        bg = ET.fromstring(read(f"{gen.ANDROID_RES}/drawable/ic_launcher_background.xml"))
        self.assertEqual(bg.get(ns + "viewportHeight"), "108")
        gradient = bg.find(".//gradient")
        self.assertEqual(gradient.get(ns + "type"), "linear")
        self.assertEqual(gradient.get(ns + "tileMode"), "clamp")
        self.assertEqual(gradient.get(ns + "startY"), "18")
        self.assertEqual(gradient.get(ns + "endY"), "90")
        self.assertEqual(gradient.get(ns + "startColor"), "#FF0A1F3D")
        self.assertEqual(gradient.get(ns + "endColor"), "#FF145073")
        stat = ET.fromstring(read(gen.ANDROID_STAT))
        self.assertEqual(stat.tag, "vector")
        self.assertEqual((stat.get(ns + "viewportWidth"), stat.get(ns + "viewportHeight")), ("12", "12"))
        path = stat.find("path").get(ns + "pathData")
        self.assertTrue(path.startswith("M"))
        # One one-cell-high run per row segment, taken from the notif grid.
        runs = [(int(x), int(y), int(w)) for x, y, w in re.findall(r"M(\d+),(\d+)h(\d+)v1h-\d+z", path)]
        self.assertEqual(runs, [(x, y, w) for _, x, y, w in gen.runs(self.master.grids["notif"])])

    def test_favicons_are_crisp_rect_grids_with_a_vertical_gradient(self):
        ns = "{http://www.w3.org/2000/svg}"
        for rel in gen.FAVICONS:
            svg = ET.fromstring(read(rel))
            self.assertEqual(svg.get("shape-rendering"), "crispEdges")
            # Favicons are drawn from the smallest art grid, 16 cells.
            self.assertEqual(svg.get("viewBox"), "0 0 16 16")
            rects = svg.findall(f".//{ns}rect")
            self.assertGreater(len(rects), 30)
            self.assertEqual(rects[0].get("fill"), "url(#plate)")
            gradient = svg.find(f".//{ns}linearGradient")
            self.assertEqual(gradient.get("x1"), gradient.get("x2"))
            self.assertEqual((gradient.get("y1"), gradient.get("y2")), ("0%", "100%"))
            stops = gradient.findall(f"{ns}stop")
            self.assertEqual([stop.get("stop-color") for stop in stops], ["#0a1f3d", "#145073"])

    def test_dart_files_carry_the_grids_of_the_master(self):
        text = read(gen.DART_PIXELS[0]).decode()
        for name, rows in self.master.grids.items():
            if name == "notif":
                continue
            for row in rows:
                self.assertIn(f"'{row}'", text)
        self.assertIn("const int kBrandPixelPlate = 0xFF0A1F3D;", text)
        self.assertIn("const int kBrandPixelPlateTop = kBrandPixelPlate;", text)
        self.assertIn("const int kBrandPixelPlateBottom = 0xFF145073;", text)
        self.assertEqual(read(gen.DART_PIXELS[0]), read(gen.DART_PIXELS[1]))


if __name__ == "__main__":
    unittest.main()
