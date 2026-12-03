import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from align import cuts, marker_frames
from build import render_scene
from record import record
from scene import read_scene


class SynchronizationTest(unittest.TestCase):
    def test_detects_held_flashes_and_ignores_a_single_marker_pixel(self):
        dark, magenta = bytes((0, 0, 0)), bytes((243, 3, 246))
        pixels = dark * 2 + magenta * 3 + dark + magenta + dark * 2 + magenta * 4
        self.assertEqual(marker_frames(pixels), [2, 9])

    def test_trims_the_common_lead_with_one_frame_of_jitter(self):
        offsets = [0, 9, 20, 540, 549, 560]
        left = [3, 12, 23, 543, 552, 563]
        right = [23, 31, 43, 563, 571, 583]
        self.assertEqual(cuts(left, right, offsets, 30), (33, 52, 1))

    def test_rejects_missing_pulses_and_timeline_drift(self):
        with self.assertRaisesRegex(ValueError, "synchronization flashes"):
            cuts([3, 12], [23], [0, 9], 30)
        with self.assertRaisesRegex(ValueError, "Unstable recording clocks"):
            cuts([3, 12, 543], [23, 32, 567], [0, 9, 540], 30)


class ContainerEncodingTest(unittest.TestCase):
    def test_standalone_recorder_publishes_encoded_assets_from_its_manifest(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            declaration = root / "live-test.json"
            script = root / "record.py"
            staging, assets = root / "stage", root / "assets"
            entry = {"file": "live-test/en-light/poster.png", "bytes": 4}
            script.write_text(
                "import json, os\nfrom pathlib import Path\n"
                "out = Path(os.environ['KD_MEDIA_ASSETS']) / 'live-test/en-light'\n"
                "out.mkdir(parents=True)\n(out / 'poster.png').write_bytes(b'demo')\n"
                f"(out / 'manifest.json').write_text(json.dumps({{'files': [{entry!r}]}}))\n"
            )
            declaration.write_text(json.dumps({
                "command": [sys.executable, str(script)], "variants": [["en", "light"]],
                "formats": ["png"], "website": {"slot": "live-test", "ratio": "16:9",
                    "width": 1920, "height": 1080, "fit": "crop"},
            }))
            scene = read_scene(declaration, root)
            self.assertEqual(list(render_scene(scene, scene.variants, "", staging, assets)), [entry])


class CaptureRetryTest(unittest.TestCase):
    @patch("record.require_local_docker")
    @patch("record.build_images")
    @patch("record.capture", side_effect=[subprocess.CalledProcessError(os.EX_TEMPFAIL, "docker"), None])
    def test_retries_capture_after_a_sync_failure_without_rebuilding_images(self, capture, build, local):
        record(Path("assets"), "en", "light")
        self.assertEqual(capture.call_count, 2)
        build.assert_called_once_with()
        local.assert_called_once_with()


if __name__ == "__main__":
    unittest.main()
