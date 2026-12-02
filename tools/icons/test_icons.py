"""Checks on the generated icons. Run from the repository root:

    python3 -I -m unittest discover -s tools/icons -p 'test_*.py'
"""

import json
import os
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
    def test_every_master_parses_and_has_the_grids(self):
        folder = os.path.join(gen.HERE, "masters")
        names = [f[:-4] for f in os.listdir(folder) if f.endswith(".txt")]
        self.assertGreaterEqual(len(names), 3)
        for name in names:
            m = gen.load_master(name)
            self.assertEqual(m.size("large"), 32, name)
            self.assertEqual(m.size("notif"), 12, name)
            self.assertIn(16, gen.pixel_grids(m), name)

    def test_grid_choice_prefers_even_cells(self):
        m = gen.load_master(gen.DEFAULT_MASTER)
        sizes = (16, 24, 32, 48, 64, 72, 96, 1024)
        cells = [len(m.grids[gen.grid_for(m, s)]) for s in sizes]
        self.assertEqual(cells, [16, 24, 32, 24, 32, 24, 32, 32])


class ResampleTests(unittest.TestCase):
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

    def test_adaptive_foreground_stays_inside_the_safe_zone(self):
        for density, scale in gen.DENSITIES.items():
            img = px.decode_png(read(f"{gen.ANDROID_RES}/mipmap-{density}/ic_launcher_foreground.png"))
            centre = img.w / 2
            limit = 33 * scale
            far = 0.0
            for y in range(img.h):
                for x in range(img.w):
                    if img.get(x, y)[3]:
                        far = max(far, ((x + 0.5 - centre) ** 2 + (y + 0.5 - centre) ** 2) ** 0.5)
            self.assertLessEqual(far, limit + scale, f"{density}: {far} px from the centre")

    def test_android_xml_is_well_formed_and_linked(self):
        ns = "{http://schemas.android.com/apk/res/android}"
        adaptive = ET.fromstring(read(f"{gen.ANDROID_RES}/mipmap-anydpi-v26/ic_launcher.xml"))
        self.assertEqual(adaptive.tag, "adaptive-icon")
        self.assertEqual(adaptive.find("background").get(ns + "drawable"), "@drawable/ic_launcher_background")
        self.assertEqual(adaptive.find("foreground").get(ns + "drawable"), "@mipmap/ic_launcher_foreground")
        ET.fromstring(read(f"{gen.ANDROID_RES}/drawable/ic_launcher_background.xml"))
        stat = ET.fromstring(read("flutter_packages/kd_texture/android/src/main/res/drawable/ic_stat_kubedesk.xml"))
        self.assertEqual(stat.tag, "vector")
        self.assertTrue(stat.find("path").get(ns + "pathData").startswith("M"))

    def test_favicons_are_crisp_rect_grids(self):
        for rel in gen.FAVICONS:
            svg = ET.fromstring(read(rel))
            self.assertEqual(svg.get("shape-rendering"), "crispEdges")
            self.assertEqual(svg.get("viewBox"), "0 0 16 16")
            rects = svg.findall(".//{http://www.w3.org/2000/svg}rect")
            self.assertGreater(len(rects), 30)

    def test_dart_files_carry_the_grids_of_the_master(self):
        text = read(gen.DART_PIXELS[0]).decode()
        for name, rows in self.master.grids.items():
            if name == "notif":
                continue
            for row in rows:
                self.assertIn(f"'{row}'", text)
        self.assertEqual(read(gen.DART_PIXELS[0]), read(gen.DART_PIXELS[1]))


if __name__ == "__main__":
    unittest.main()
