"""Exercise acceptance checks with good video and independently broken evidence."""

import json
from pathlib import Path
import tempfile
import unittest

from results import analyze


class AcceptanceTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.directory = Path(self.temporary.name)

    def stream(self, path="direct", frames_per_second=20):
        records = [
            {
                "type": "sample",
                "path": path,
                "received_frames": index * frames_per_second,
                "decoded_frames": index * frames_per_second,
                "dropped_frames": 0,
                "fps": float(frames_per_second),
            }
            for index in range(1, 16)
        ]
        records.append(dict(records[-1], type="summary"))
        return records

    def evaluate(self, records, scenario="cone-cone", returncode=0, baseline=None):
        (self.directory / "connect.jsonl").write_text(
            "\n".join(json.dumps(record) for record in records) + "\n"
        )
        return analyze(scenario, self.directory, returncode, 16, baseline)

    def test_complete_direct_session(self):
        self.assertEqual(self.evaluate(self.stream())["status"], "PASS")

    def test_relay_does_not_satisfy_cone_expectation(self):
        result = self.evaluate(self.stream("relay-quic"))
        self.assertEqual(result["status"], "FAIL")
        self.assertIn("unexpected path", result["reason"])

    def test_direct_does_not_satisfy_symmetric_expectation(self):
        self.assertEqual(self.evaluate(self.stream(), "symmetric-symmetric")["status"], "FAIL")

    def test_ws_requires_websocket(self):
        self.assertEqual(self.evaluate(self.stream("relay-quic"), "ws-only")["status"], "FAIL")
        self.assertEqual(self.evaluate(self.stream("relay-ws"), "ws-only")["status"], "PASS")

    def test_relay_burst_counts_slow_delivery_windows_and_host_target_changes(self):
        (self.directory / "serve.stderr.log").write_text(
            "\n".join(
                f"DEBUG video congestion sample \x1b[3mfps\x1b[0m={fps} bitrate_bps=3000000"
                for fps in (30, 22, 22, 16, 27, 30)
            )
            + "\nINFO video congestion targets fps=19\n"
        )
        records = self.stream("relay-quic")
        records[0]["received_frames"] = 19
        records[-2]["received_frames"] = 298
        records[-1]["received_frames"] = 299
        for final_tick in (True, False):
            with self.subTest(final_tick=final_tick):
                result = self.evaluate(records if final_tick else records[:-2] + records[-1:], "relay-burst")
                self.assertEqual(result["status"], "PASS")
                self.assertEqual(result["below_20_fps_seconds"], 2)
                self.assertEqual(result["below_20_fps_percent"], 13.333)
                self.assertEqual(result["fps_target_changes"], 4)
        self.assertEqual(self.evaluate(self.stream("relay-ws"), "relay-burst")["status"], "FAIL")

    def test_relay_burst_requires_host_target_samples(self):
        (self.directory / "serve.stderr.log").write_text("INFO video congestion targets fps=30\n")
        result = self.evaluate(self.stream("relay-quic"), "relay-burst")
        self.assertEqual(result["status"], "FAIL")
        self.assertIn("missing host congestion samples", result["reason"])

    def test_partial_output_and_failed_exit_fail(self):
        self.assertEqual(self.evaluate(self.stream()[:-1])["status"], "FAIL")
        self.assertEqual(self.evaluate(self.stream(), returncode=1)["status"], "FAIL")
        empty = self.evaluate([], returncode=1)
        self.assertEqual(empty["status"], "FAIL")
        self.assertIsNone(empty["received_frames"])

    def test_video_that_stalls_before_the_end_fails(self):
        records = self.stream()
        for record in records[5:]:
            record["received_frames"] = 100
        result = self.evaluate(records)
        self.assertEqual(result["status"], "FAIL")
        self.assertIn("no video progress", result["reason"])

    def host_bitrates(self, *rates):
        (self.directory / "serve.stderr.log").write_text(
            "\n".join(f"DEBUG video congestion sample fps=30 \x1b[3mbitrate_bps\x1b[0m={rate}" for rate in rates) + "\n"
        )

    def test_lossy_requires_usable_video_and_a_lower_host_bitrate(self):
        baseline = self.evaluate(self.stream())
        self.host_bitrates(4000000, 3000000, 3300000)
        result = self.evaluate(self.stream(), "lossy", baseline=baseline)
        self.assertEqual(result["status"], "PASS")
        self.assertEqual(result["baseline_received_frames"], baseline["received_frames"])
        self.assertEqual(self.evaluate(self.stream(frames_per_second=0), "lossy", baseline=baseline)["status"], "FAIL")
        self.host_bitrates(4000000, 4000000, 4000000)
        result = self.evaluate(self.stream(), "lossy", baseline=baseline)
        self.assertEqual(result["status"], "FAIL")
        self.assertIn("never lowered its bitrate", result["reason"])

    def test_high_latency_requires_at_least_fifteen_frames_per_second(self):
        records = self.stream(frames_per_second=14)
        records[-1]["received_frames"] = 224
        result = self.evaluate(records, "high-latency")
        self.assertEqual(result["status"], "FAIL")
        self.assertIn("below 15 fps", result["reason"])
        records[-1]["received_frames"] = 225
        self.assertEqual(self.evaluate(records, "high-latency")["status"], "PASS")
        self.assertEqual(self.evaluate(self.stream("relay-quic"), "high-latency")["status"], "FAIL")

    def test_malformed_statistics_fail(self):
        for value in (None, "20", -1, True):
            with self.subTest(value=value):
                records = self.stream()
                records[-1]["received_frames"] = value
                self.assertEqual(self.evaluate(records)["status"], "FAIL")
        records = self.stream()
        records[-1]["fps"] = float("nan")
        self.assertEqual(self.evaluate(records)["status"], "FAIL")


if __name__ == "__main__":
    unittest.main()
