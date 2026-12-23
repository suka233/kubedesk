import hashlib
import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from build import build, record_frames, render_scene
from compose import Screen, frame_filters, open_template
from encode import (
    DEFAULT_FORMATS, GIF_LIMIT, WEBP_LIMIT, Canvas, Frames, GifSettings, WebpSettings, encode_gif,
    encode_media, encode_webp, ffmpeg, file_entry, gif_args, gif_variants, new_output, video_args,
    webp_frame_args, webp_variants, write_manifest,
)
from export import export_media, export_plan
from scene import discover_scenes


class EncodingTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)
        self.frames = Frames(self.directory, fps=12, count=36)

    def test_video_formats(self):
        mp4 = video_args(self.frames, self.directory / "demo.mp4")
        for option, expected in {
            "-c:v": "libx264", "-preset": "medium", "-crf": "22", "-threads:v": "1",
            "-x264-params": "lookahead-threads=1:sliced-threads=0",
            "-flags:v": "+bitexact", "-fflags": "+bitexact", "-movflags": "+faststart",
            "-map_metadata": "-1", "-framerate": "12", "-t": "3.000000000",
        }.items():
            with self.subTest(option=option):
                self.assertEqual(mp4[mp4.index(option) + 1], expected)
        webm = video_args(self.frames, self.directory / "demo.webm")
        self.assertEqual(webm[webm.index("-c:v") + 1], "libvpx-vp9")
        for args in (mp4, webm):
            self.assertEqual(args[args.index("-pix_fmt") + 1], "yuv420p")

    def test_gif_uses_a_palette(self):
        args = gif_args(self.frames, self.directory / "demo.gif", 12, 640, 480)
        graph = args[args.index("-filter_complex") + 1]
        self.assertIn("palettegen=", graph)
        self.assertIn("paletteuse=", graph)
        self.assertEqual(args[args.index("-loop") + 1], "0")

    def test_gif_width_limit_preserves_declared_ratio_through_retries(self):
        for width, height in ((1920, 1080), (1600, 1000), (1280, 960)):
            variants = list(gif_variants(12, width, height, exact_ratio=True))
            self.assertEqual(variants[0], (12, 960, 960 * height // width))
            for _, candidate_width, candidate_height in variants:
                self.assertLessEqual(candidate_width, 960)
                self.assertEqual(candidate_width * height, candidate_height * width)

    @patch("encode.probe", return_value=(640, 480, None))
    @patch("encode.ffmpeg")
    def test_gif_lowers_fps_then_size(self, command, _probe):
        output = self.directory / "demo.gif"

        def simulated_encode(*args):
            graph = args[args.index("-filter_complex") + 1]
            output.write_bytes(b"X" * (80 if "scale=480:360" in graph else 101))

        command.side_effect = simulated_encode
        result = encode_gif(self.frames, output, limit=100)
        graphs = [call.args[call.args.index("-filter_complex") + 1]
                  for call in command.call_args_list]
        self.assertIn("fps=12:", graphs[0])
        self.assertIn("fps=1:", graphs[-2])
        self.assertIn("scale=640:480", graphs[-2])
        self.assertEqual(result["to"], {"fps": 1, "width": 480, "height": 360})
        self.assertEqual(result["limit_bytes"], 100)
        self.assertLessEqual(output.stat().st_size, 100)

    @patch("encode.ffmpeg")
    def test_gif_resizes_at_the_scene_fps_floor(self, command):
        output = self.directory / "demo.gif"
        frames = Frames(self.directory, fps=30, count=225)

        def simulated_encode(*args):
            graph = args[args.index("-filter_complex") + 1]
            self.assertIn("fps=30:", graph)
            output.write_bytes(b"X" * (80 if "scale=480:300" in graph else 101))

        command.side_effect = simulated_encode
        adjustment = encode_gif(
            frames, output, limit=100, canvas=Canvas(1280, 800, "crop", None),
            max_width=640, min_fps=30,
        )
        self.assertEqual(command.call_count, 2)
        first = command.call_args_list[0].args
        self.assertIn("scale=640:400", first[first.index("-filter_complex") + 1])
        self.assertEqual(adjustment["to"], {"fps": 30, "width": 480, "height": 300})
        self.assertLessEqual(output.stat().st_size, 100)

    def test_gif_cannot_set_a_floor_above_the_recording_rate(self):
        with self.assertRaisesRegex(ValueError, "exceeds the recording"):
            list(gif_variants(15, 640, 480, min_fps=30))

    @patch("encode.probe", return_value=(1, 1, None))
    @patch("encode.ffmpeg")
    def test_gif_does_not_return_an_oversized_file(self, command, _probe):
        output = self.directory / "demo.gif"
        self.assertEqual(GIF_LIMIT, 3_000_000)
        command.side_effect = lambda *args: output.write_bytes(b"large")
        with self.assertRaisesRegex(ValueError, "cannot meet"):
            encode_gif(Frames(self.directory, fps=1, count=1), output, limit=1)
        self.assertFalse(output.exists())

    def test_webp_lowers_quality_then_rate_then_width(self):
        variants = list(webp_variants(60, 1280, 800, 62, exact_ratio=True))
        self.assertEqual(variants[:6], [
            (30, 960, 600, 62), (30, 960, 600, 52), (30, 960, 600, 45),
            (20, 960, 600, 45), (15, 960, 600, 45), (15, 720, 450, 45),
        ])
        self.assertEqual(variants[-1], (15, 8, 5, 45))

    def test_webp_spreads_frame_delays_across_the_original_duration(self):
        frames = Frames(self.directory, fps=30, count=225)
        args = list(webp_frame_args(frames, 30))
        delays = list(map(int, args[1::3]))
        self.assertEqual(delays, [33, 34, 33] * 75)
        self.assertEqual(args[2::3], [frames.frame(i).name for i in range(225)])
        args = list(webp_frame_args(frames, 15))
        self.assertEqual((len(args[1::3]), sum(map(int, args[1::3]))), (113, 7500))

    @patch("encode.probe", return_value=(1, 1, None))
    @patch("encode.subprocess.run")
    def test_webp_does_not_return_an_oversized_file(self, command, _probe):
        output = self.directory / "demo.webp"
        command.side_effect = lambda *args, **kwargs: output.write_bytes(b"large")
        with self.assertRaisesRegex(ValueError, "cannot meet"):
            encode_webp(Frames(self.directory, fps=1, count=1), output, WebpSettings(45, max_bytes=1))
        self.assertFalse(output.exists())

    @patch("encode.probe", return_value=(1, 1, None))
    @patch("encode.subprocess.run")
    def test_webp_stores_key_frames_only_when_asked(self, command, _probe):
        output = self.directory / "demo.webp"
        command.side_effect = lambda *args, **kwargs: output.write_bytes(b"small")
        frames = Frames(self.directory, fps=1, count=1)
        encode_webp(frames, output, WebpSettings())
        self.assertIn("-min_size", command.call_args.args[0])
        encode_webp(frames, output, WebpSettings(keyframes=15))
        args = command.call_args.args[0]
        self.assertNotIn("-min_size", args)
        self.assertEqual(args[args.index("-kmin"):][:4], ["-kmin", "14", "-kmax", "15"])

    @unittest.skipUnless(
        all(shutil.which(tool) for tool in ("ffmpeg", "ffprobe", "img2webp", "webpmux")),
        "FFmpeg and libwebp tools are needed to encode the animation",
    )
    def test_webp_encodes_lossy_png_sequence_and_measures_the_result(self):
        frames = Frames(self.directory, fps=30, count=3)
        for index, color in enumerate(("red", "green", "blue")):
            ffmpeg("-f", "lavfi", "-i", f"color={color}:s=32x16", "-frames:v", "1", str(frames.frame(index)))
        entry, = encode_media(frames, self.directory / "out", self.directory, "demo", ("webp",))
        self.assertEqual((entry["width"], entry["height"], entry["duration_seconds"]), (32, 16, 0.1))
        self.assertLessEqual(entry["bytes"], WEBP_LIMIT)
        self.assertEqual(entry["webp_encoding"], {"fps": 30, "quality": 82, "limit_bytes": WEBP_LIMIT})
        self.assertIn(b"VP8 ", (self.directory / entry["file"]).read_bytes())

    @patch("encode.probe", return_value=(640, 480, 3.0))
    def test_manifest_describes_actual_file_bytes(self, _probe):
        payload = b"sample bytes"
        video = self.directory / "demo.mp4"
        video.write_bytes(payload)
        poster = self.directory / "demo.png"
        poster.write_bytes(payload)
        manifest_file = self.directory / "manifest.json"
        write_manifest(manifest_file, [
            file_entry(poster, self.directory),
            file_entry(video, self.directory),
        ])
        files = json.loads(manifest_file.read_text())["files"]
        self.assertEqual(files[0], {
            "file": "demo.mp4",
            "width": 640,
            "height": 480,
            "duration_seconds": 3.0,
            "bytes": len(payload),
            "sha256": hashlib.sha256(payload).hexdigest(),
        })
        self.assertEqual(files[1]["duration_seconds"], 0)


class CompositionTest(unittest.TestCase):
    @unittest.skipUnless(shutil.which("ffmpeg"), "FFmpeg is needed for the pixel check")
    def test_crop_and_pad_keep_the_center_and_use_the_declared_color(self):
        with tempfile.TemporaryDirectory() as directory:
            source, output = (Path(directory) / name for name in ("input.rgb", "output.rgb"))
            red, green, blue, teal = (bytes.fromhex(value) for value in ("ff0000", "00ff00", "0000ff", "1a7d80"))
            source.write_bytes((red + green + green + blue) * 2)

            def fit(canvas, source_size):
                ffmpeg(
                    "-f", "rawvideo", "-pixel_format", "rgb24", "-video_size", source_size, "-i", str(source),
                    "-vf", canvas.filters(), "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", str(output),
                )
                return output.read_bytes()

            self.assertEqual(fit(Canvas(2, 2, "crop", None), "4x2"), green * 4)
            source.write_bytes(green * 4)
            padded = fit(Canvas(4, 2, "pad", "#1a7d80"), "2x2")
            self.assertEqual(padded, (teal + green + green + teal) * 2)

    def test_screen_coordinates_are_used_in_the_filter(self):
        with tempfile.TemporaryDirectory() as directory:
            template = Path(directory) / "device.json"
            template.write_text(json.dumps({
                "image": "device.png",
                "screen": {"x": 19, "y": 31, "width": 520, "height": 390},
            }))
            image, screen = open_template(template)
            self.assertEqual(image, template.with_name("device.png"))
            filters = frame_filters(screen, 580, 460)
            self.assertIn("scale=520:390:force_original_aspect_ratio=decrease", filters)
            self.assertIn("pad=580:460:19:31:black@0", filters)

    def test_invalid_screen_is_rejected(self):
        for screen in (Screen(-1, 0, 10, 10), Screen(0, 0, 0, 10), Screen(1, 1, 10, 10)):
            with self.subTest(screen=screen), self.assertRaisesRegex(ValueError, "inside"):
                frame_filters(screen, 10, 10)

    def test_failed_composition_leaves_output_ready_for_retry(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "frames"
            with self.assertRaisesRegex(RuntimeError, "render failed"):
                with new_output(output) as staged:
                    (staged / "frame-000000.png").write_bytes(b"frame")
                    raise RuntimeError("render failed")
            self.assertFalse(output.exists())
            with new_output(output) as staged:
                (staged / "frame-000000.png").write_bytes(b"frame")
            self.assertEqual((output / "frame-000000.png").read_bytes(), b"frame")


class SceneTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.scenes = self.root / "scenes"
        self.scenes.mkdir()
        self.source, self.site, self.repo = (self.root / name for name in ("built", "site", "repo"))

    def declare(self, name, **override):
        data = {
            "app": "desktop",
            "variants": [["zh", "light"], ["en", "dark"], ["en", "light"]],
            "formats": ["mp4", "webm", "png", "gif"],
            "website": {"slot": "hero", "ratio": "16:9", "width": 1920, "height": 1080, "fit": "crop"},
            "readme": ["gif"],
        }
        (self.scenes / f"{name}.json").write_text(json.dumps(data | override), encoding="utf-8")

    def test_discovers_new_scene_files_and_runs_an_independent_recorder(self):
        script = self.root / "record.py"
        script.write_text(
            'import os\nfrom pathlib import Path\n'
            'assert (Path(os.environ["KD_MEDIA_ASSETS"]) / "component.png").is_file()\n'
            'out = Path(os.environ["KD_MEDIA_DIR"]) / os.environ["KD_MEDIA_SCENE"]\n'
            'out.mkdir(parents=True)\n'
            '(out / "frames.json").write_text(\'{"fps": 12, "frames": 1, "poster": 0}\')\n'
            '(out / "frame-000000.png").touch()\n',
        )
        self.declare("recorded", app=None, command=[sys.executable, str(script)])
        self.declare("first")
        (self.scenes / "example.md").touch()
        found = discover_scenes(self.scenes, self.root)
        self.assertEqual(list(found), ["first", "recorded"])
        self.source.mkdir()
        (self.source / "component.png").touch()
        frames = record_frames(found["recorded"], "zh", "light", self.root / "font.ttf", self.root, self.source)
        self.assertEqual((frames.fps, frames.count, frames.poster), (12, 1, 0))

    def test_reports_the_declaration_with_invalid_dimensions(self):
        self.declare("bad", website={"slot": "hero", "ratio": "16:9", "width": 1920, "height": 960, "fit": "crop"})
        with self.assertRaisesRegex(ValueError, r"bad\.json: .*matching the declared ratio"):
            discover_scenes(self.scenes, self.root)

    @patch("build.encode_media", return_value=())
    @patch("build.record_frames")
    def test_scene_gif_settings_reach_the_encoder(self, record, encode):
        self.declare("demo", gif={"min_fps": 30, "max_width": 320, "max_bytes": 2_500_000})
        scene = discover_scenes(self.scenes, self.root)["demo"]
        list(render_scene(scene, [("zh", "light")], self.root / "font.ttf", self.root, self.source))
        self.assertEqual(encode.call_args.kwargs["gif"], GifSettings(30, 320, 2_500_000))
        self.assertEqual(encode.call_args.args[0], record.return_value)

    def test_reports_invalid_gif_settings(self):
        self.declare("bad", gif={"min_fps": False})
        with self.assertRaisesRegex(ValueError, r"bad.json: .*positive integers"):
            discover_scenes(self.scenes, self.root)

    @patch("build.encode_media", return_value=())
    @patch("build.record_frames")
    def test_scene_webp_settings_reach_the_encoder_and_defaults_stay_opt_in(self, record, encode):
        self.declare("legacy", formats=DEFAULT_FORMATS)
        self.declare("demo", formats=["png", "webp"], readme=["webp"], webp={"quality": 70})
        data = self.scenes / "legacy.json"
        legacy = json.loads(data.read_text())
        del legacy["formats"]
        data.write_text(json.dumps(legacy))
        catalog = discover_scenes(self.scenes, self.root)
        self.assertEqual(catalog["legacy"].formats, DEFAULT_FORMATS)
        self.assertEqual(catalog["demo"].readme, ("webp",))
        list(render_scene(catalog["demo"], [("zh", "light")], self.root / "font.ttf", self.root, self.source))
        self.assertEqual(encode.call_args.args[0], record.return_value)
        self.assertEqual(encode.call_args.kwargs["webp"], WebpSettings(70))

    def test_reports_invalid_webp_settings(self):
        self.declare("bad", formats=["png", "webp"], readme=["webp"], webp={"quality": 101})
        with self.assertRaisesRegex(ValueError, r"bad.json: .*quality.*0 to 100"):
            discover_scenes(self.scenes, self.root)

    @patch("build.file_entry", side_effect=lambda path, root: {"file": path.relative_to(root).as_posix()})
    @patch("build.encode_media", return_value=())
    @patch("build.subprocess.run")
    @patch("build.capture_browser")
    @patch("build.font_path")
    def test_only_flutter_scene_builds_its_browser_dependencies_first(self, font, capture, run, encode, _file_entry):
        self.declare("clip", variants=[["en", "dark"]], browser_dependencies=["admin-login"])
        self.declare(
            "admin-login", app=None, captures=["login-qr"], still="login-qr.png", readme=[],
            variants=[["zh", "light"]], formats=["png"], website={
                "slot": "admin-login", "ratio": "16:10", "width": 4320, "height": 2700,
                "fit": "crop", "source_only": True,
            },
        )
        relative = Path("admin-login/en-dark/login-qr.png")

        def capture_qr(output, schedule, _font):
            self.assertEqual(schedule, {"en": {"dark": {"admin-login": ("login-qr",)}}})
            image = output / relative
            image.parent.mkdir(parents=True)
            image.write_bytes(b"browser capture")

        def run_flutter(command, **options):
            if command[:2] == ["flutter", "test"]:
                env = options["env"]
                self.assertEqual((Path(env["KD_MEDIA_ASSETS"]) / relative).read_bytes(), b"browser capture")
                frames = Frames(Path(env["KD_MEDIA_DIR"]) / env["KD_MEDIA_SCENE"], fps=30, count=1)
                frames.directory.mkdir(parents=True)
                frames.frame(0).touch()
                frames.write()

        capture.side_effect = capture_qr
        run.side_effect = run_flutter
        font.return_value = self.root / "font.ttf"
        catalog = discover_scenes(self.scenes, self.root)
        with patch.multiple("build", TARGET=self.root, OUTPUT=self.source, LOCK=self.root / ".lock", ROOT=self.root):
            build(catalog, None, None, only="clip")
        capture.assert_called_once()
        encode.assert_called_once()
        self.assertEqual((self.source / relative).read_bytes(), b"browser capture")

    def test_dependencies_must_reference_browser_scenes(self):
        self.declare("clip", browser_dependencies=["input"])
        for input_exists in (False, True):
            if input_exists:
                self.declare("input")
            with self.subTest(input_exists=input_exists), self.assertRaisesRegex(
                ValueError, r"clip.json: 'input' must name a browser capture scene",
            ):
                discover_scenes(self.scenes, self.root)

    @patch("export.probe")
    def test_export_names_and_chooses_one_declared_theme_per_language(self, measure):
        self.declare("sample")
        self.declare(
            "web", app=None, captures=["connect"], still="connect.png", readme=[],
            formats=["png"], website={
                "slot": "platforms", "ratio": "16:10", "width": 1600, "height": 1000, "fit": "pad",
                "pad_color": "#ffffff", "source_only": True,
            },
        )
        scenes = discover_scenes(self.scenes, self.root).values()
        for variant in ("zh-light", "en-dark", "en-light"):
            folder = self.source / "sample" / variant
            folder.mkdir(parents=True)
            for filename in ("sample.mp4", "sample.webm", "poster.png", "sample.gif"):
                (folder / filename).write_text(variant)
        measure.side_effect = lambda path: (960, 540, 0) if path.suffix == ".gif" else (1920, 1080, 0)
        exported = export_media(scenes, self.source, self.site, self.repo)
        self.assertEqual(
            sorted(path.relative_to(self.root).as_posix() for path in exported),
            ["repo/docs/media/hero.en.gif", "repo/docs/media/hero.gif", "site/public/media/hero.en.mp4",
             "site/public/media/hero.en.png", "site/public/media/hero.en.webm", "site/public/media/hero.mp4",
             "site/public/media/hero.png", "site/public/media/hero.webm"],
        )
        self.assertEqual((self.site / "public/media/hero.en.png").read_text(), "en-light")
        self.assertEqual((self.repo / "docs/media/hero.gif").read_text(), "zh-light")

    @patch("export.probe", side_effect=lambda path: (960, 540, 7.5) if path.suffix == ".webp" else (1920, 1080, 0))
    def test_exports_webp_only_for_readme_and_enforces_the_byte_limit(self, _probe):
        self.declare("sample", formats=["png", "webp"], readme=["webp"], variants=[["en", "light"]])
        scenes = discover_scenes(self.scenes, self.root).values()
        folder = self.source / "sample" / "en-light"
        folder.mkdir(parents=True)
        (folder / "poster.png").touch()
        animation = folder / "sample.webp"
        animation.write_bytes(b"animated")
        files = export_media(scenes, self.source, self.site, self.repo)
        self.assertEqual(set(files), {self.site / "public/media/hero.en.png", self.repo / "docs/media/hero.en.webp"})
        with animation.open("wb") as stream:
            stream.truncate(WEBP_LIMIT + 1)
        with self.assertRaisesRegex(ValueError, "README WebP limits"):
            export_media(scenes, self.source, self.site, self.repo)
        self.assertEqual((self.repo / "docs/media/hero.en.webp").read_bytes(), b"animated")
        self.declare(
            "sample", formats=["png", "webp"], readme=["webp"], variants=[["en", "light"]],
            webp={"max_bytes": WEBP_LIMIT + 1},
        )
        export_media(discover_scenes(self.scenes, self.root).values(), self.source, self.site, self.repo)
        self.assertEqual((self.repo / "docs/media/hero.en.webp").stat().st_size, WEBP_LIMIT + 1)

    def test_duplicate_exports_fail_before_copying(self):
        self.declare("one")
        self.declare("two")
        with self.assertRaisesRegex(ValueError, "Multiple scenes export hero"):
            export_plan(discover_scenes(self.scenes, self.root).values(), self.source, self.site, self.repo)
        self.assertFalse(self.site.exists())


if __name__ == "__main__":
    unittest.main()
