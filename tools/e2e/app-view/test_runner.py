"""Offline checks using synthetic logs, PNGs and process records."""

from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
import json
import struct
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import zlib

from pixels import check_frame, latency_quality
from runner import (
    AppProcess, Host, ProductionGuard, check_input, check_multi_app, check_seamless, check_shared_stage, check_single_frame,
    controller_command, popup_timings, scenario, startup_numbers,
)


def png_chunk(kind, payload):
    return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload))


def fixture_png(path, *, defects=False, corners=False):
    width, height = 200, 160
    rows = bytearray()
    for y in range(height):
        # Use the PNG Sub filter to exercise unfiltering. Input PNGs from the
        # controller may use a different filter for each row.
        rows.append(1)
        left = (0, 0, 0, 0)
        for x in range(width):
            pixel = (245, 245, 245, 255)
            if 45 < x < 155 and 65 < y < 115:
                pixel = (52, 210, 225, 255)
            in_band = defects and y < 12
            in_corner = (defects or corners) and y > height - 7 and min(x, width - 1 - x) < 6
            if in_band or in_corner:
                pixel = (0, 0, 0, 255)
            rows.extend((value - prior) & 255 for value, prior in zip(pixel, left))
            left = pixel
    path.write_bytes(
        b"\x89PNG\r\n\x1a\n"
        + png_chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
        + png_chunk(b"IDAT", zlib.compress(rows))
        + png_chunk(b"IEND", b"")
    )


class RunnerTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.output = Path(temporary.name).resolve()

    def test_shared_stage_requires_decoder_teardown_and_pixel_statistics(self):
        opened = 'App view video_resources {"open_decoders": 1}\n'
        closed = 'App view video_resources {"closed_decoders": 0}\n'
        pixels = 'App view shared stage {"first_ms": 321.5, "menu_marker_percent": 21.5}\n'
        self.assertEqual(check_shared_stage(opened + closed + pixels)["first_ms"], 321.5)
        with self.assertRaisesRegex(RuntimeError, "decoder lifetime"):
            check_shared_stage(opened + pixels)
        with self.assertRaisesRegex(ValueError, "invalid shared stage startup duration"):
            check_shared_stage(opened + closed + pixels.replace("321.5", "NaN"))

    def test_sessions_stay_busy_until_their_own_end(self):
        log = self.output / "host.log"
        now = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime())
        log.with_suffix(".log.1").write_text(
            f"{now}Z INFO kd_core::host: local host prepared\n"
            f"{now}Z INFO kd_core::host: connection approved session_id=a peer=p1\n"
            f"{now}Z INFO kd_core::host: connection approved session_id=b peer=p2\n"
        )
        log.write_text(f"{now}Z INFO kd_flutter::runtime: host session ended session_id=b\n")
        guard = ProductionGuard([log])
        with self.assertRaisesRegex(RuntimeError, "1 remote session"):
            guard.check()
        with log.open("a") as file:
            file.write(f"{now}Z INFO kd_flutter::runtime: host session ended session_id=a\n")
        guard.check()
        with log.open("a") as file:
            file.write("WARN diagnostic log queue full, dropped 1 lines\n")
        with self.assertRaisesRegex(RuntimeError, "records were lost"):
            guard.check()

    def test_session_without_end_record_is_idle_after_heartbeats_stop(self):
        log = self.output / "host.log"
        old = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(time.time() - 600))
        log.write_text(
            f"{old}Z INFO kd_core::host: local host prepared\n"
            f"{old}Z INFO kd_core::host: connection approved session_id=a peer=p1\n"
            f"{old}Z INFO kd_session::runtime::host: host session transport peer=p1 local_addr=None\n"
        )
        ProductionGuard([log]).check()
        recent = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime())
        with log.open("a") as file:
            file.write(f"{recent}Z INFO kd_session::runtime::host: host session transport peer=p1 local_addr=None\n")
        with self.assertRaisesRegex(RuntimeError, "1 remote session"):
            ProductionGuard([log]).check()

    def test_recent_transport_without_a_matching_start_also_blocks_launch(self):
        log = self.output / "host.log"
        now = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime())
        log.write_text(
            f"{now}Z INFO kd_core::host: local host prepared\n"
            f"{now}Z INFO kd_session::runtime::host: host session transport\n"
        )
        with self.assertRaisesRegex(RuntimeError, "last 30 seconds"):
            ProductionGuard([log]).check()

    def test_selected_windows_scenario_checks_the_production_host_before_starting(self):
        log = self.output / "production.log"
        now = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime())
        log.write_text(
            f"{now}Z INFO kd_core::host: local host prepared\n"
            f"{now}Z INFO kd_core::host: connection approved session_id=a peer=p1\n"
        )
        args = SimpleNamespace(
            scenario="window-choice", output=self.output / "run", production_log=[log],
        )
        with patch("runner.Host") as host, redirect_stdout(StringIO()):
            self.assertEqual(scenario(args), 1)
        host.assert_not_called()
        result = json.loads((args.output / "result.json").read_text())
        self.assertFalse(result["passed"])
        self.assertIn("1 remote session", result["errors"][0])

    def test_startup_percentiles_use_every_sample(self):
        records = [
            {"attempt": index, "first_ms": 150 * index, "marker_percent": 88}
            for index in range(1, 21)
        ]
        stats = startup_numbers(records, 20)
        self.assertEqual(stats["p50_ms"], 1500)
        self.assertEqual(stats["p95_ms"], 2850)
        with self.assertRaisesRegex(ValueError, "Expected 20 ordered startup samples"):
            startup_numbers(records[1:], 20)

    def test_unreadable_and_empty_logs_cannot_establish_idle(self):
        log = self.output / "host.log"
        guard = ProductionGuard([log])
        with self.assertRaisesRegex(RuntimeError, "Cannot read"):
            guard.check()
        log.touch()
        with self.assertRaisesRegex(RuntimeError, "No host startup"):
            guard.check()

    def test_renderer_distinguishes_clean_pixels_from_band_and_corners(self):
        frame = self.output / "frame.png"
        fixture_png(frame, defects=False)
        result = check_frame(frame)
        self.assertTrue(result["test_window_visible"])
        self.assertFalse(result["black_top_band"])
        self.assertEqual(result["black_corners"], [])
        fixture_png(frame, defects=True)
        result = check_frame(frame)
        self.assertTrue(result["test_window_visible"])
        self.assertEqual(result["top_band_rows"], 12)
        self.assertEqual(len(result["black_corners"]), 4)

    def test_latency_quality_rejects_a_different_or_corrupt_timecode(self):
        width, height, stride = 640, 360, 2560
        stamp = 0x0123456789
        fields = bytearray([0xa7, 1, 35, 69, 103, 137])
        crc = 0
        for value in fields[1:]:
            crc ^= value
            for _ in range(8):
                crc = ((crc << 1) & 255) ^ (7 if crc & 128 else 0)
        fields.append(crc)
        pixels = bytearray([255, 255, 255, 255] * width * height)
        for index in range(56):
            offset = 28 * stride + (28 + index * 8) * 4
            if fields[index // 8] & (128 >> (index % 8)) == 0:
                pixels[offset:offset + 3] = bytes(3)
        raw = self.output / "raw.bgra"
        raw.write_bytes(f"{width} {height} {stride}\n".encode() + pixels)
        png = self.output / "decoded.png"
        png.write_bytes(
            b"\x89PNG\r\n\x1a\n"
            + png_chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
            + png_chunk(b"IDAT", zlib.compress(b"".join(
                b"\0" + pixels[offset:offset + stride] for offset in range(0, len(pixels), stride)
            )))
            + png_chunk(b"IEND", b"")
        )
        reference = {"raw": raw.name, "decoded": png.name, "timecode_ms": stamp}
        wrong = dict(reference, timecode_ms=stamp + 1)
        decoded = latency_quality(self.output, [reference, wrong])
        self.assertTrue(decoded["matched"][0]["text_exact"])
        self.assertEqual(decoded["rejected"], [wrong])
        pixels[28 * stride + (28 + 8 * 8) * 4 + 1] = 255
        raw.write_bytes(f"{width} {height} {stride}\n".encode() + pixels)
        with self.assertRaisesRegex(ValueError, "same checked timecode"):
            latency_quality(self.output, [reference])

    def test_notices_text_committed_after_the_editor_mouse_down(self):
        events = self.output / "events.jsonl"
        events.write_text(
            '{"event":"committed_text","text":"outside","value":"outside"}\n'
            '{"event":"editor_click"}\n'
            '{"event":"committed_text","text":"Hello ","value":"Hello "}\n'
            '{"event":"committed_text","text":"中","value":"Hello 中"}\n'
            '{"event":"committed_text","text":"文","value":"Hello 中文"}\n',
            encoding="utf-8",
        )
        self.assertTrue(all(check_input(events).values()))

    def test_single_window_reports_band_and_corners_as_expected_failures(self):
        path = self.output / "frame.png"
        fixture_png(path, defects=True)
        errors, expected = [], []
        check_single_frame(path, errors, expected)
        self.assertEqual(errors, [])
        self.assertEqual(len(expected), 2)

    def test_both_scenarios_request_live_control_positions(self):
        manifest = self.output / "launch.json"
        manifest.write_text('{"test_id":"fixture"}')
        host = SimpleNamespace(
            manifest=manifest, process=SimpleNamespace(executable="test-host"), password="password-file"
        )
        fixture = SimpleNamespace(identifier="com.example.test")
        status = {"listen": "127.0.0.1:1234"}
        events = self.output / "events.jsonl"
        single, _ = controller_command(host, status, fixture, self.output, "single-window", events)
        seamless, _ = controller_command(host, status, fixture, self.output, "seamless", events)
        latency, _ = controller_command(host, status, fixture, self.output, "latency", events)

        for command in [single, seamless]:
            self.assertEqual(command[command.index("--app-view-layout-events") + 1], events)
        self.assertNotIn("--app-view-input", single)
        self.assertEqual(single[single.index("--app-view-target-input") + 1], "editor")
        self.assertIn("--app-view-seamless", latency)
        self.assertEqual(latency[latency.index("--app-view-latency") + 1], self.output)
        self.assertNotIn("--app-view-window-step", latency)

        steps = [json.loads(value) for flag, value in zip(seamless, seamless[1:])
                 if flag == "--app-view-window-step"]
        self.assertEqual([step["control"] for step in steps if step["action"] == "click_target"],
                         ["editor", "second"])
        self.assertEqual([step["control"] for step in steps if step["action"] == "measure_popup"],
                         ["popup"])
        self.assertFalse(any(step["action"] == "click" for step in steps))

    def test_latency_selects_only_the_primary_fixture(self):
        manifest = self.output / "launch.json"
        manifest.write_text('{"test_id":"fixture"}')
        host = SimpleNamespace(
            manifest=manifest, process=SimpleNamespace(executable="test-host"), password="password-file"
        )
        fixture = SimpleNamespace(identifier="com.example.timing")
        second = SimpleNamespace(identifier="com.example.second")
        status = {"listen": "127.0.0.1:1234"}
        events = self.output / "events.jsonl"
        latency, _ = controller_command(host, status, fixture, self.output, "latency", events)
        multi, _ = controller_command(host, status, fixture, self.output, "multi-app", events, second)

        self.assertEqual(latency[latency.index("--app-view") + 1], "bundle:com.example.timing")
        self.assertNotIn("--app-view-second", latency)
        self.assertEqual(multi[multi.index("--app-view-second") + 1], "bundle:com.example.second")
        self.assertEqual(multi[multi.index("--app-view-second-layout-events") + 1],
                         self.output / "events-second.jsonl")
        self.assertNotIn("--app-view-latency", multi)

    def test_multi_app_requires_distinct_views_and_isolated_editor_receipts(self):
        events = self.output / "events.jsonl"
        second = self.output / "events-second.jsonl"
        (self.output / "controller.log").write_text(
            'App view pair opened {"views":[7,8],"streams":[4,9]}\n'
            'App view pair closed {"closed":7,"remaining":8}\n'
        )

        def editor(path, segments):
            records = [{"event": "editor_click"}]
            value = ""
            for text in segments:
                value += text
                records.append({"event": "committed_text", "text": text, "value": value})
            path.write_text("".join(json.dumps(record) + "\n" for record in records))

        editor(events, ["First app ", "中文"])
        editor(second, ["Second app 中文", " after close"])
        checks, errors = {}, []
        check_multi_app(self.output, events, checks, errors)
        self.assertEqual(errors, [])
        self.assertTrue(all(checks["multi_app"].values()))

        editor(events, ["First app 中文", "Second app 中文"])
        check_multi_app(self.output, events, checks, errors)
        self.assertFalse(checks["multi_app"]["first_received_only_its_text"])
        self.assertTrue(checks["multi_app"]["second_received_only_its_text"])

    def test_seamless_checks_all_root_streams_drag_restore_and_popup_timings(self):
        main = {"window_id": 41, "stream_id": 4, "title": "TestWindows", "parent_window_id": None}
        custom = {"window_id": 42, "stream_id": 5, "title": "Custom title bar", "parent_window_id": None}
        popup = {"window_id": 43, "stream_id": 4, "title": "", "parent_window_id": 41}
        drag = [
            "App view drag " + json.dumps({"window_id": 42, "stream_id": 5, "phase": phase})
            for phase in ["start", "move", "end"]
        ]
        controller = self.output / "controller.log"
        controller.write_text(
            "App view windows " + json.dumps({"windows": [main, custom, popup]}) + "\n"
            + "\n".join(drag) + "\n"
            + 'App view popup decoded {"window_id":42,"first_frame_ms":12}\n'
            + 'App view popup decoded {"window_id":41,"first_frame_ms":81.25}\n'
        )
        host = self.output / "host"
        host.mkdir()
        host_log = host / "host.log"
        host_log.write_text(
            "app view popup discovered after input window_id=41 popup_id=43 elapsed_ms=42.5\n"
        )
        records = [
            {"event": "mouse", "type": 1, "window_x": 3660, "window_y": 400},
            {"event": "window_moved", "x": 3730, "y": 338},
            {"event": "mouse", "type": 2, "window_x": 3730, "window_y": 338},
            {"event": "window_moved", "x": 3660, "y": 400},
        ]
        events = self.output / "events.jsonl"
        events.write_text("".join(json.dumps(dict(record, window="custom")) + "\n" for record in records))
        snapshots = self.output / "windows"
        snapshots.mkdir()
        fixture_png(snapshots / "window-41-stream-4.png")
        custom_frame = snapshots / "window-42-stream-5.png"
        fixture_png(custom_frame, corners=True)

        checks, errors = {}, []
        check_seamless(self.output, events, checks, errors)
        self.assertEqual(errors, [])
        self.assertEqual(checks["popup"], {"discovery_ms": 42.5, "first_frame_ms": 81.25})
        self.assertTrue(checks["drag"]["restored"])
        self.assertEqual(len(checks["frames"]), 2)
        self.assertNotIn("black_corners", checks["frames"][custom_frame.name])

        fixture_png(custom_frame, defects=True)
        events.write_text("".join(json.dumps(dict(record, window="custom")) + "\n" for record in records[:-1]))
        controller.write_text(controller.read_text().replace("81.25", "100"))
        host_log.write_text(host_log.read_text().replace("42.5", "50"))
        check_seamless(self.output, events, {}, errors)
        self.assertTrue(any("black top band" in error for error in errors))
        self.assertTrue(any("pre-drag origin" in error for error in errors))
        self.assertTrue(any("expected under 100 ms" in error for error in errors))
        self.assertTrue(any("expected under 50 ms" in error for error in errors))

        errors, warnings = [], []
        check_seamless(self.output, events, {}, errors, popup_latency_warnings=warnings)
        self.assertEqual(len(warnings), 2)
        self.assertTrue(any("black top band" in error for error in errors))
        self.assertTrue(any("pre-drag origin" in error for error in errors))
        self.assertFalse(any("expected under" in error for error in errors))

    def test_popup_trace_joins_the_measured_press_and_frame(self):
        host = """
app view popup input window_id=41 stream_id=4 received_us=10000 injected_us=20000 posted_us=21000
app view popup discovered after input window_id=41 popup_id=40 injected_us=20000 quartz_us=30000 inventory_us=31000
app view popup input window_id=41 stream_id=4 received_us=101000 injected_us=107000 posted_us=108000
app view popup capture sample window_id=41 sample_us=126000
app view popup discovered after input window_id=41 popup_id=43 injected_us=107000 quartz_started_us=131000 quartz_us=132000 inventory_us=134000 fast=true
app view popup layout refreshed window_id=41 popup_id=43 injected_us=107000 layout_us=139000 crop_changed=false
app view popup video sent stream_id=4 pts_us=12000 sample_us=127000 encode_queued_us=130000 encode_started_us=132000 encoded_us=140000 video_queued_us=141000 write_started_us=143000 sent_us=146000
"""
        controller = (
            'App view popup click {"window_id":41,"stream_id":4,"click_us":100000}\n'
            'app view popup video decoded stream_id=5 pts_us=12000 video_received_us=146000 decoded_us=150000\n'
            'app view popup video decoded \x1b[3mstream_id\x1b[0m=4 pts_us=12000 video_received_us=148000 decoded_us=152000\n'
            'App view popup decoded {"window_id":41,"stream_id":4,"pts_us":12000,"decoded_us":152000,"first_frame_ms":52}\n'
        )
        events = [
            {"event": "popup_mouse_down", "window_id": 41, "uptime_us": 109000},
            {"event": "popup_tracking_started", "window_id": 41, "uptime_us": 113000},
        ]
        popup = popup_timings(host, controller, 41, events)
        self.assertEqual(popup["discovery_ms"], 25)
        self.assertEqual(popup["first_frame_ms"], 52)
        self.assertTrue(popup["fast_probe"])
        self.assertFalse(popup["crop_changed"])
        self.assertLess(popup["timestamps_us"]["sample_us"], popup["timestamps_us"]["quartz_us"])
        self.assertEqual(popup["segments_ms"]["injection_to_app_mouse_down"], 2)
        self.assertEqual(popup["segments_ms"]["quartz_query"], 1)
        self.assertEqual(popup["segments_ms"]["send_to_receive"], 2)
        self.assertEqual(popup["segments_ms"]["receive_to_decode"], 4)

        popup = popup_timings(host.replace("pts_us=12000", "pts_us=11000"), controller, 41, events)
        self.assertEqual(popup["first_sent_pts_us"], 11000)
        self.assertEqual(popup["first_decoded_pts_us"], 12000)
        self.assertNotIn("send_to_receive", popup["segments_ms"])

    def test_stop_authority_requires_both_executable_and_stdout(self):
        app = self.output / "Test.app"
        stdout = self.output / "stdout.log"
        with patch("runner.application_details", return_value=(app, "com.example.test")):
            process = AppProcess(app, "TestWindows", self.output)
        with patch("runner.lsof", return_value=["p200", "ftxt", f"n{app}", "f1", f"n{stdout}"]):
            self.assertTrue(process.owns(200))
            self.assertFalse(process.owns(-1))
        with patch("runner.lsof", return_value=["p200", "ftxt", f"n{app}", "f2", f"n{stdout}"]):
            self.assertFalse(process.owns(200))

    def test_host_uses_a_private_password_file(self):
        app = self.output / "TestHost.app"
        with patch("runner.application_details", return_value=(app, "com.example.test")):
            host = Host(app, self.output / "host")
        with patch("runner.STABLE_HOST_DATA", self.output / "stable-data"):
            host.prepare()
        self.assertEqual(host.data.resolve(), (self.output / "stable-data").resolve())
        self.assertEqual(host.password.stat().st_mode & 0o777, 0o600)
        password = host.password.read_text().strip()
        self.assertTrue(password)
        self.assertNotIn(password, host.manifest.read_text())


if __name__ == "__main__":
    unittest.main()
