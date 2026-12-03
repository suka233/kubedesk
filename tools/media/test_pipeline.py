import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from compose import Screen, frame_filters, open_template
from encode import (
    GIF_LIMIT, Frames, encode_gif, file_entry, gif_args, new_output, video_args, write_manifest,
)


class EncodingTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)
        self.frames = Frames(self.directory, fps=12, count=36)

    def test_video_formats(self):
        mp4 = video_args(self.frames, self.directory / "demo.mp4")
        self.assertEqual(mp4[mp4.index("-c:v") + 1], "h264_videotoolbox")
        self.assertEqual(mp4[mp4.index("-allow_sw") + 1], "0")
        self.assertEqual(mp4[mp4.index("-movflags") + 1], "+faststart")
        self.assertEqual(mp4[mp4.index("-framerate") + 1], "12")
        self.assertEqual(mp4[mp4.index("-t") + 1], "3.000000000")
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

    @patch("encode.probe", return_value=(1, 1, None))
    @patch("encode.ffmpeg")
    def test_gif_does_not_return_an_oversized_file(self, command, _probe):
        output = self.directory / "demo.gif"
        self.assertEqual(GIF_LIMIT, 3_000_000)
        command.side_effect = lambda *args: output.write_bytes(b"large")
        with self.assertRaisesRegex(ValueError, "cannot meet"):
            encode_gif(Frames(self.directory, fps=1, count=1), output, limit=1)
        self.assertFalse(output.exists())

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


if __name__ == "__main__":
    unittest.main()
