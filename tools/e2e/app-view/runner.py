#!/usr/bin/env python3
"""Run the remote application smoke test against an isolated host."""

import argparse
import calendar
import collections
from contextlib import ExitStack
from datetime import datetime
import fcntl
import ipaddress
import json
import math
import os
from pathlib import Path
import plistlib
import re
import secrets
import shutil
import signal
import subprocess
import time

from pixels import check_frame, latency_quality

ENGLISH = "Hello "
CHINESE = "中文"
FIRST_APP_TEXT = "First app 中文"
SECOND_APP_TEXT = "Second app 中文 after close"
LOOPBACK = "127.0.0.1:0"
APP_MODE = "800x600/800x600"
SEAMLESS_MODE = "1280x800/1280x800"
LATENCY_SIZE = "1600x1000/1600x1000"
LATENCY_MODES = ("still", "cadence", "scroll", "drag")
MAIN_WINDOW = "TestWindows"
CUSTOM_WINDOW = "Custom title bar"
CHROMIUM_BINARY = "Google Chrome for Testing"
CHROMIUM_ID = "com.google.chrome.for.testing"
HOST_LISTEN = re.compile(r"^Hosting ID=\S+ fingerprint=\S+ listen=(\S+)$", re.MULTILINE)
HOST_PERMISSIONS = re.compile(
    r"host permissions pid=\d+ accessibility=(true|false) screen_recording=(true|false)"
)
TRACE = re.compile(
    r"^\S+\s+(?:INFO|WARN)\s+(?:kd_core::host|kd_flutter::runtime|kd_agent::\S+): (.+)$"
)
SESSION_ID = re.compile(r'(?:^|\s)session_id=(?:"([^"]+)"|(\S+))')
CLI_START = re.compile(r"^Session started id=(\S+) peer=(\S+)")
CLI_END = re.compile(r"^Session ended peer=(\S+)")


QUIET_SECONDS = 60
STAMP = re.compile(r"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)")


def quiet_for(path, session):
    """Seconds since the last approval or transport heartbeat of the session's peer."""
    peer = None
    last = None
    for source in [path.with_name(path.name + ".1"), path]:
        if not source.exists():
            continue
        with source.open(encoding="utf-8", errors="replace") as file:
            for line in file:
                stamp = STAMP.match(line)
                if not stamp:
                    continue
                if f"session_id={session}" in line and "connection approved" in line:
                    found = re.search(r"\speer=(\S+)", line)
                    peer = found[1] if found else None
                    last = stamp[1]
                elif peer and "host session transport" in line and f"peer={peer} " in line:
                    last = stamp[1]
    if last is None:
        return 0
    seen = calendar.timegm(time.strptime(last, "%Y-%m-%dT%H:%M:%S"))
    return time.time() - seen


def fail_if_host_busy(paths):
    # Read the rotated file before the current one. In an INFO trace, "connection
    # approved" precedes host startup and counts as busy until the same session_id
    # ends or the host reports that it failed. A CLI stdout log ends sessions by
    # peer, so track distinct starts and remove one per end for that peer.
    # An unreadable source, lost records or missing lifecycle evidence cannot
    # establish that a host is idle. Never copy the production logs into the run.
    for path in paths:
        active = set()
        cli_active = collections.defaultdict(set)
        saw_startup = False
        last_transport = 0
        rotated = path.with_name(path.name + ".1")
        for source in ([rotated] if rotated.exists() else []) + [path]:
            try:
                with source.open(encoding="utf-8", errors="replace") as file:
                    for line in file:
                        if line.startswith("WARN diagnostic log queue full, dropped "):
                            raise RuntimeError(f"Cannot confirm the production host is idle. Log records were lost in {source}.")
                        if "host session transport" in line and STAMP.match(line):
                            last_transport = max(
                                last_transport, datetime.fromisoformat(line.split(maxsplit=1)[0]).timestamp()
                            )
                        if match := TRACE.match(line):
                            message = match[1]
                            if message.startswith("local host prepared"):
                                saw_startup = True
                            starts = message.startswith(("connection approved ", "host session started ", "session started "))
                            ends = message.startswith(("host session ended ", "host session failed ", "session ended "))
                            if starts or ends:
                                field = SESSION_ID.search(message)
                                if not field:
                                    raise RuntimeError(f"A session record has no ID in {source}.")
                                session = field[1] or field[2]
                                if starts:
                                    active.add(session)
                                else:
                                    active.discard(session)
                        elif match := CLI_START.match(line):
                            cli_active[match[2]].add(match[1])
                        elif match := CLI_END.match(line):
                            if cli_active[match[1]]:
                                cli_active[match[1]].pop()
                        elif line.startswith("Hosting ID="):
                            saw_startup = True
            except OSError as error:
                raise RuntimeError(f"Cannot read the production host log {source}: {error.strerror}") from error
        # Some session teardown paths do not log an end record. The host logs a
        # transport heartbeat about every 10 s per live session, so a session
        # whose peer has been silent for a minute is treated as gone.
        active = {session for session in active if quiet_for(path, session) < QUIET_SECONDS}
        count = len(active) + sum(map(len, cli_active.values()))
        if count:
            raise RuntimeError(f"Production host has {count} remote session(s) without an end record in {path}.")
        if time.time() - last_transport < 30:
            raise RuntimeError(f"Production host recorded a remote transport heartbeat in the last 30 seconds in {path}.")
        if not saw_startup:
            raise RuntimeError(f"No host startup record in {path}. Supply the active production host's complete INFO log.")


def log_stamps(paths):
    stamps = []
    for path in paths:
        for source in (path.with_name(path.name + ".1"), path):
            try:
                info = source.stat()
                stamps.append((info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns))
            except FileNotFoundError:
                stamps.append(None)
    return stamps


class ProductionGuard:
    def __init__(self, logs):
        self.logs = [path.resolve() for path in logs]
        self.stamps = None

    def check(self):
        stamps = log_stamps(self.logs)
        if stamps != self.stamps:
            fail_if_host_busy(self.logs)
            self.stamps = stamps


def application_details(app, name):
    with (app / "Contents/Info.plist").open("rb") as file:
        info = plistlib.load(file)
    path = app / "Contents/MacOS" / name
    if info.get("CFBundleExecutable") != name or not path.is_file() or not os.access(path, os.X_OK):
        raise RuntimeError(f"Cannot find the {name} executable in {app}.")
    if name == "kubedesk" and (info.get("LSUIElement") is not True or "CFBundleURLTypes" in info):
        raise RuntimeError("Use the background bundle created by make-host.sh.")
    identifier = info["CFBundleIdentifier"]
    if name == "TestWindows" and not identifier.endswith((".e2e.testwindows", ".e2e.testwindows.second")):
        raise RuntimeError("Use the fixture bundle created by make-test-windows.sh.")
    if name == CHROMIUM_BINARY and identifier != CHROMIUM_ID:
        raise RuntimeError("Use a Chrome for Testing bundle.")
    return path.resolve(), identifier


def process_environment():
    names = ("PATH", "HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "TMPDIR")
    return {name: os.environ[name] for name in names if name in os.environ}


def lsof(*args):
    # -b avoids file-system calls that can block on unrelated mounted volumes. A busy machine can
    # take several seconds to list open files, so the timeout only guards against a hung lsof.
    result = subprocess.run(
        ["/usr/sbin/lsof", "-bnP", "-w", "-a", *args],
        capture_output=True, text=True, errors="replace", timeout=20,
    )
    if result.returncode not in (0, 1) or result.stderr:
        raise RuntimeError("lsof could not determine which process owns the test logs.")
    return result.stdout.splitlines()


class AppProcess:
    def __init__(self, app, binary, output, *, resume=False):
        self.app = app
        self.executable, self.identifier = application_details(app, binary)
        self.stdout = output / "stdout.log"
        self.stderr = output / "stderr.log"
        self.pid_file = output / "pid"
        self.pid = int(self.pid_file.read_text()) if resume and self.pid_file.exists() else None
        self.launch_requested = resume and self.stdout.exists()

    def start(self, arguments, *, background=False, environment=None):
        self.stdout.touch(mode=0o600, exist_ok=False)
        self.stderr.touch(mode=0o600, exist_ok=False)
        self.launch_requested = True
        command = ["/usr/bin/open", "-n"]
        if background:
            command.append("-g")
        for name, value in (environment or {}).items():
            command.extend(["--env", f"{name}={value}"])
        command.extend(["--stdin", "/dev/null", "--stdout", self.stdout,
                        "--stderr", self.stderr, self.app, "--args", *arguments])
        result = subprocess.run(command, env=process_environment(), timeout=15)
        if result.returncode:
            raise RuntimeError(f"LaunchServices could not start {self.app.name}.")

    def owns(self, pid):
        if pid <= 1:
            return False
        files = lsof("-p", str(pid), "-u", str(os.getuid()), "-d", "1,txt", "-Fn")
        descriptors = set(zip(files, files[1:]))
        return ("f1", f"n{self.stdout}") in descriptors and ("ftxt", f"n{self.executable}") in descriptors

    def running_pid(self):
        if not self.launch_requested:
            return None
        if self.pid is not None:
            return self.pid if self.owns(self.pid) else None
        pid = None
        for field in lsof("-u", str(os.getuid()), "-d", "1", "-Fpn"):
            if field.startswith("p") and field[1:].isdigit():
                pid = int(field[1:])
            elif field == f"n{self.stdout}" and pid is not None and self.owns(pid):
                self.pid = pid
                self.pid_file.write_text(f"{pid}\n")
                return pid
        return None

    def stop(self, graceful=signal.SIGTERM):
        pid = self.running_pid()
        if pid is None and self.launch_requested and self.pid is None:
            # open may have handed the launch off just before being interrupted.
            deadline = time.monotonic() + 3
            while pid is None and time.monotonic() < deadline:
                time.sleep(0.2)
                pid = self.running_pid()
        if pid is None:
            return
        signals = [(graceful, 10), (signal.SIGKILL, 4)]
        for action, seconds in signals:
            if not self.owns(pid):
                return
            try:
                os.kill(pid, action)
            except ProcessLookupError:
                return
            deadline = time.monotonic() + seconds
            while time.monotonic() < deadline:
                if not self.owns(pid):
                    return
                time.sleep(0.2)
        if self.owns(pid):
            raise RuntimeError(f"Test process {pid} is still running after cleanup.")


def wait_for(value, seconds, message, guard):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        guard.check()
        if result := value():
            return result
        time.sleep(0.25)
    raise RuntimeError(message)


def read_if_present(path):
    try:
        return path.read_text(encoding="utf-8", errors="replace")
    except FileNotFoundError:
        return ""


def endpoint(value):
    address, separator, port = value.rpartition(":")
    try:
        if not separator or not port.isascii() or not port.isdecimal() or not 0 <= int(port) <= 65535:
            raise ValueError
        ip = ipaddress.IPv4Address(address)
        if ip.is_unspecified or ip.is_multicast or int(ip) == 0xFFFFFFFF:
            raise ValueError
    except ValueError as error:
        raise argparse.ArgumentTypeError("Choose one IPv4 interface and a UDP port (0 for automatic).") from error
    return f"{ip}:{int(port)}"


# The host derives its virtual display identities from the canonical data directory, so every run
# reuses one directory instead of leaving a new set of displays behind in the system settings.
STABLE_HOST_DATA = Path.home() / "Library" / "Caches" / "kubedesk-e2e" / "host-data"


class Host:
    def __init__(self, app, output, *, resume=False, data_root=None):
        self.output = output
        self.data_root = data_root
        self.data = output / "data"
        self.password = self.data / "password"
        self.log = output / "host.log"
        self.manifest = output / "launch.json"
        self.process = AppProcess(app, "kubedesk", output, resume=resume)

    def prepare(self):
        self.output.mkdir(mode=0o700, parents=True)
        data_root = STABLE_HOST_DATA if self.data_root is None else self.data_root
        shutil.rmtree(data_root, ignore_errors=True)
        data_root.mkdir(mode=0o700, parents=True)
        self.data.symlink_to(data_root, target_is_directory=True)
        test_id = f"app-view-{secrets.token_hex(8)}"
        with os.fdopen(os.open(self.password, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "w") as file:
            file.write(secrets.token_urlsafe(24) + "\n")
        self.manifest.write_text(json.dumps({"app": str(self.process.app), "test_id": test_id}) + "\n")
        return test_id

    def start(self, listen, guard, *, environment=None):
        guard.check()
        test_id = self.prepare()
        host_environment = {
            "KD_DATA_DIR": self.data, "RUST_LOG": os.environ.get("KD_E2E_HOST_LOG") or "info",
        }
        host_environment.update(environment or {})
        self.process.start(
            ["--log-file", self.log, "serve", "--server", "", "--id", test_id, "--listen", listen,
             "--password-file", self.password, "--approve", "auto", "--permissions", "view,input",
             "--allow-remote-virtual-displays"],
            background=True,
            environment=host_environment,
        )

        def ready():
            status = self.status()
            return status if status["pid"] and status["listen"] and status["screen_recording"] is not None else None

        return wait_for(ready, 20, f"Test host did not become ready. See {self.output}.", guard)

    def status(self):
        pid = self.process.running_pid()
        listen = HOST_LISTEN.search(read_if_present(self.process.stdout))
        grants = HOST_PERMISSIONS.search(read_if_present(self.log))
        return {
            "running": pid is not None,
            "pid": pid,
            "listen": listen[1] if pid and listen else None,
            "accessibility": grants[1] == "true" if pid and grants else None,
            "screen_recording": grants[2] == "true" if pid and grants else None,
        }

    def stop(self):
        self.process.stop(signal.SIGINT)


def seamless_steps():
    def click(control):
        return {"action": "click_target", "window": MAIN_WINDOW, "control": control}

    return [
        click("editor"),
        {"action": "text", "window": MAIN_WINDOW, "text": ENGLISH},
        {"action": "text", "window": MAIN_WINDOW, "text": CHINESE},
        click("second"),
        {"action": "wait", "window": CUSTOM_WINDOW},
        {"action": "snapshot"},
        {"action": "drag", "window": CUSTOM_WINDOW, "x": 210, "y": 20, "to_x": 280, "to_y": 82},
        {"action": "measure_popup", "window": MAIN_WINDOW, "control": "popup"},
    ]


def controller_command(host, status, fixture, output, scenario, events, second=None):
    address = status["listen"]
    if not address.startswith("127.0.0.1:"):
        raise RuntimeError("The test host is not listening on loopback.")
    test_id = json.loads(host.manifest.read_text())["test_id"]
    command = [
        host.process.executable, "--data-dir", output / "controller-data",
        "connect", test_id, "--direct", address, "--server", "", "--password-file", host.password,
        "--app-view", f"bundle:{fixture.identifier}", "--app-view-layout-events", events,
    ]
    if scenario == "latency":
        command += [
            "--app-view-size", LATENCY_SIZE, "--app-view-seamless",
            "--app-view-latency", output, "--duration", "30",
        ]
        limit = 120
    elif scenario == "multi-app":
        if second is None:
            raise ValueError("The multi-app scenario needs a second fixture.")
        command += [
            "--app-view-size", SEAMLESS_MODE, "--app-view-seamless",
            "--app-view-second", f"bundle:{second.identifier}",
            "--app-view-second-layout-events", output / "events-second.jsonl",
            "--duration", "30",
        ]
        limit = 120
    elif scenario == "seamless":
        command += [
            "--app-view-size", SEAMLESS_MODE, "--app-view-seamless",
            "--app-view-window-snapshots", output / "windows",
            "--app-view-hold", "5", "--duration", "30",
        ]
        for step in seamless_steps():
            command.extend(["--app-view-window-step", json.dumps(step, ensure_ascii=False)])
        limit = 120
    else:
        command += [
            "--app-view-size", APP_MODE, "--app-view-snapshot", output / "frame.png",
            "--app-view-target-input", "editor", ENGLISH, CHINESE,
            "--app-view-hold", "2", "--duration", "15",
        ]
        limit = 45
    return command, limit


def run_controller(host, status, fixture, output, guard, scenario, events, second=None, controller=None):
    if scenario in ("window-choice", "shared-stage"):
        command = [controller.resolve(), status["listen"], host.password, output / "controller-data",
                   scenario, fixture.identifier, "1"]
        limit = 125
    else:
        command, limit = controller_command(host, status, fixture, output, scenario, events, second)
    fixtures = [fixture, second] if second else [fixture]
    environment = dict(
        process_environment(), KD_DATA_DIR=str(output / "controller-data"),
        RUST_LOG=os.environ.get("KD_E2E_CONTROLLER_LOG") or "info",
    )
    if scenario == "seamless":
        environment["KD_APP_VIEW_POPUP_TRACE"] = "1"
    launch_controller(command, limit, fixtures, output, guard, environment)


def launch_controller(command, limit, fixtures, output, guard, environment):
    guard.check()
    with (output / "controller.log").open("xb") as log, subprocess.Popen(
        command, env=environment, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT
    ) as controller:
        try:
            deadline = time.monotonic() + limit
            while controller.poll() is None:
                guard.check()
                if not all(app.running_pid() for app in fixtures):
                    raise RuntimeError("A test application exited before the controller finished.")
                if time.monotonic() >= deadline:
                    raise RuntimeError(f"Controller did not finish within {limit} seconds.")
                time.sleep(0.25)
            if controller.returncode != 0:
                raise RuntimeError(f"Controller exited with status {controller.returncode}. See controller.log.")
        finally:
            if controller.poll() is None:
                controller.terminate()
                try:
                    controller.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    controller.kill()
                    controller.wait()


def startup_numbers(records, runs):
    if [record["attempt"] for record in records] != list(range(1, runs + 1)):
        raise ValueError(f"Expected {runs} ordered startup samples, received {len(records)}.")
    samples = sorted(record["first_ms"] for record in records)
    if any(not math.isfinite(value) or value <= 0 for value in samples):
        raise ValueError("An invalid startup duration was reported.")
    return {
        "count": len(samples),
        "p50_ms": samples[math.ceil(len(samples) * 0.50) - 1],
        "p95_ms": samples[math.ceil(len(samples) * 0.95) - 1],
        "minimum_marker_percent": min(record["marker_percent"] for record in records),
    }


def browser_scenario(args):
    measuring = args.scenario == "matched-startup"
    if args.chrome_app is None or args.controller is None:
        raise ValueError("Pass --chrome-app and --controller for the Chromium scenario.")
    if measuring and args.runs <= 0:
        raise ValueError("Pass a positive --runs for matched-startup.")
    if not measuring and (args.test_app is None or args.idle_seconds <= 0):
        raise ValueError("Pass --test-app and a positive --idle-seconds for idle-isolation.")
    guard = ProductionGuard(args.production_log)
    output = args.output.resolve()
    output.mkdir(mode=0o700, parents=True)
    errors, cleanup = [], []
    data_root = STABLE_HOST_DATA.with_name("matched-startup-host-data")
    stats = {}
    try:
        guard.check()
        fixture_output = output / "chromium"
        fixture_output.mkdir()
        browser = AppProcess(args.chrome_app.resolve(), CHROMIUM_BINARY, fixture_output)
        host = Host(args.host_app.resolve(), output / "host", data_root=data_root)
        data_root.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with data_root.with_suffix(".lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            # The host selects the running application by bundle ID. Keep a single instance.
            existing = subprocess.run(
                ["/usr/bin/pgrep", "-f",
                 r"/Google Chrome for Testing\.app/Contents/MacOS/Google Chrome for Testing( |$)"],
                stdout=subprocess.DEVNULL,
                check=False,
            )
            if existing.returncode != 1:
                raise RuntimeError("Close other Chrome for Testing instances before this scenario.")
            try:
                cleanup.append(host.stop)
                status = host.start(LOOPBACK, guard, environment={"KD_APP_VIEW_PIXEL_TRACE": "1"})
                if not (status["accessibility"] and status["screen_recording"]):
                    raise RuntimeError("Test host lacks accessibility or screen recording permission.")
                guard.check()
                page = fixture_output / "color.html"
                page.write_text('<!doctype html><title>Capture Fixture</title><body style="background:#10b8cb">')
                cleanup.append(browser.stop)
                browser.start([
                    f"--user-data-dir={fixture_output / 'profile'}",
                    "--use-mock-keychain", "--password-store=basic", "--no-first-run",
                    "--no-default-browser-check", "--disable-background-networking",
                    "--disable-component-update", "--window-size=900,600", page.as_uri(),
                ])
                pid = wait_for(browser.running_pid, 15, "Chrome for Testing did not start.", guard)
                if measuring:
                    target, count, fixtures, limit = pid, args.runs, [browser], 90 + args.runs * 65
                else:
                    fixture_output = output / "test-windows"
                    fixture_output.mkdir()
                    editor = AppProcess(args.test_app.resolve(), "TestWindows", fixture_output)
                    cleanup.append(editor.stop)
                    guard.check()
                    events = fixture_output / "events.jsonl"
                    editor.start(["--events", events])
                    wait_for(
                        lambda: any(entry["event"] == "ready" for entry in event_records(events)),
                        15, "The editor fixture did not start.", guard,
                    )
                    # The controller can restart the full quiet interval after a late repaint.
                    target, count, fixtures, limit = editor.identifier, args.idle_seconds, [editor], 180 + 2 * args.idle_seconds
                launch_controller(
                    [args.controller.resolve(), status["listen"], host.password,
                     output / "controller-data", args.scenario, str(target), str(count)],
                    limit, fixtures, output, guard, process_environment(),
                )
            finally:
                clean_up(cleanup, errors)
    except (OSError, ValueError, KeyError, RuntimeError, subprocess.SubprocessError) as error:
        errors.append(str(error))
    records = []
    controller_log = output / "controller.log"
    if controller_log.is_file() or not errors:
        try:
            log = read_if_present(controller_log)
            if measuring:
                records.extend(controller_records(log, "App view startup "))
                stats = startup_numbers(records, args.runs)
                if stats["minimum_marker_percent"] < 30:
                    errors.append("A first decoded frame did not contain the Chromium fixture color.")
                if stats["p50_ms"] > 1500 or stats["p95_ms"] > 3000:
                    errors.append("Startup exceeded P50 1500 ms or P95 3000 ms.")
            else:
                records.extend(controller_records(log, "App view isolation "))
                if len(records) != 1:
                    errors.append("Missing the idle and application-exit result.")
                else:
                    stats = records[0]
        except (ValueError, KeyError, TypeError) as error:
            errors.append(str(error))
    result = {
        "scenario": args.scenario, "passed": not errors, "checks": stats,
        "samples": records, "errors": errors,
    }
    (output / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    for error in errors:
        print(f"FAIL {error}")
    print(f"{'PASS' if not errors else 'FAIL'} {args.scenario}. Results in {output}.")
    return int(bool(errors))


def event_records(path):
    if path.exists():
        with path.open(encoding="utf-8") as file:
            for line in file:
                if line.endswith("\n"):
                    yield json.loads(line)


def check_input(path):
    clicked = False
    commits = []
    for record in event_records(path):
        if record["event"] == "editor_click":
            clicked = True
        if clicked and record["event"] == "committed_text":
            commits.append(record)
    text = "".join(event["text"] for event in commits)
    return {
        "clicked_editor": clicked,
        "english_committed": text.startswith(ENGLISH),
        "chinese_committed_after_english": text == ENGLISH + CHINESE
        and commits[-1]["value"] == ENGLISH + CHINESE,
    }


def check_single_frame(path, errors, expected_failures):
    frame = check_frame(path)
    if not frame["test_window_visible"]:
        errors.append("Controller frame does not show the TestWindows editor.")
    if frame["black_top_band"]:
        expected_failures.append(f"Black top band: {frame['top_band_rows']} consecutive rows.")
    if frame["black_corners"]:
        expected_failures.append(f"Black corners: {', '.join(frame['black_corners'])}.")
    return frame


def controller_records(log, prefix):
    for line in log.splitlines():
        if line.startswith(prefix):
            yield json.loads(line[len(prefix):])


def check_drag(controller_log, events, window):
    phases = [
        event["phase"]
        for event in controller_records(controller_log, "App view drag ")
        if (event["window_id"], event["stream_id"]) == (window["window_id"], window["stream_id"])
    ]
    ordered = len(phases) >= 3 and phases[0] == "start" and phases[-1] == "end" and all(
        phase == "move" for phase in phases[1:-1]
    )
    start = release = None
    moved = restored = False

    def near(first, second):
        return all(abs(a - b) <= 1 for a, b in zip(first, second, strict=True))

    for event in event_records(events):
        if event.get("window") != "custom":
            continue
        if event["event"] == "mouse" and "window_x" in event:
            origin = [event["window_x"], event["window_y"]]
            if event["type"] == 1:
                start = origin
                release = None
                moved = restored = False
            elif event["type"] == 2 and start is not None:
                release = origin
                restored = moved and near(release, start)
        elif start is not None and event["event"] == "window_moved":
            origin = [event["x"], event["y"]]
            if release is None:
                moved |= not near(origin, start)
            elif moved and near(origin, start):
                restored = True
    return {
        "phases": phases, "ordered": ordered, "restored": restored,
        "start_origin": start, "release_origin": release,
    }


def popup_records(log, event):
    for line in log.splitlines():
        if event in line:
            line = re.sub(r"\x1b\[[0-9;]*m", "", line)
            yield dict(re.findall(r"\b([a-z_]+)=(\d+|true|false)(?=\s|$)", line))


def popup_timings(host_log, controller_log, window_id, events=()):
    timings = {"discovery_ms": None, "first_frame_ms": None}
    def controller_record(prefix):
        return next((r for r in controller_records(controller_log, prefix)
                     if r.get("window_id") == window_id), {})

    click = controller_record("App view popup click ")
    decoded = controller_record("App view popup decoded ")
    if decoded:
        value = decoded.get("first_frame_ms")
        if isinstance(value, (float, int)) and math.isfinite(value) and value >= 0:
            timings["first_frame_ms"] = value

    if not click:
        # Older artifacts only have a duration measured at layout refresh.
        for line in host_log.splitlines():
            if ("app view popup discovered after input" in line
                and re.search(rf"\bwindow_id={window_id}\b", line)
                and (match := re.search(r"\belapsed_ms=([\d.]+)", line))):
                timings["discovery_ms"] = float(match[1])
                break
        return timings

    stamps = {"click_us": click["click_us"]}
    timings["timestamps_us"] = stamps
    if "decoded_us" in decoded:
        stamps["decoded_us"] = decoded["decoded_us"]
    stream = str(click["stream_id"])
    root = str(window_id)
    press = next((r for r in popup_records(host_log, "app view popup input")
                  if r.get("window_id") == root and r.get("stream_id") == stream
                  and int(r["received_us"]) >= click["click_us"]), {})
    if press:
        for key in ("received_us", "injected_us", "posted_us"):
            stamps[key] = int(press[key])
        for record in events:
            if (record.get("event") in ("popup_mouse_down", "popup_tracking_started")
                and record.get("window_id") == window_id
                and record.get("uptime_us", 0) >= stamps["injected_us"]):
                stamps.setdefault(record["event"] + "_us", record["uptime_us"])
        for record in popup_records(host_log, "app view popup discovered after input"):
            if record.get("window_id") == root and record.get("injected_us") == press["injected_us"]:
                stamps["quartz_us"] = int(record["quartz_us"])
                if "quartz_started_us" in record:
                    stamps["quartz_started_us"] = int(record["quartz_started_us"])
                stamps["inventory_us"] = int(record["inventory_us"])
                timings["discovery_ms"] = (stamps["quartz_us"] - stamps["injected_us"]) / 1_000
                timings["popup_id"] = int(record["popup_id"])
                timings["fast_probe"] = record.get("fast") == "true"
                break
        for record in popup_records(host_log, "app view popup layout refreshed"):
            if (record.get("window_id") == root and record.get("injected_us") == press["injected_us"]
                and record.get("popup_id") == str(timings.get("popup_id"))):
                stamps["layout_us"] = int(record["layout_us"])
                timings["crop_changed"] = record.get("crop_changed") == "true"
                break
        for record in popup_records(host_log, "app view popup capture sample"):
            if record.get("window_id") == root and int(record["sample_us"]) >= stamps["injected_us"]:
                stamps["sample_us"] = int(record["sample_us"])
                break

    sent = next((r for r in popup_records(host_log, "app view popup video sent")
                 if r.get("stream_id") == stream and int(r["sample_us"]) >= click["click_us"]), {})
    if sent:
        timings["first_sent_pts_us"] = int(sent["pts_us"])
        stamps["sent_frame_sample_us"] = int(sent["sample_us"])
        for key in ("encode_queued_us", "encode_started_us", "encoded_us", "video_queued_us",
                    "write_started_us", "sent_us"):
            stamps[key] = int(sent[key])
    if "pts_us" in decoded:
        timings["first_decoded_pts_us"] = decoded["pts_us"]
        for record in popup_records(controller_log, "app view popup video decoded"):
            if record.get("stream_id") == stream and record.get("pts_us") == str(decoded["pts_us"]):
                stamps["video_received_us"] = int(record["video_received_us"])
                break

    segments = {
        "click_to_host_receive": ("click_us", "received_us"),
        "host_receive_to_injection": ("received_us", "injected_us"),
        "post_input": ("injected_us", "posted_us"),
        "injection_to_app_mouse_down": ("injected_us", "popup_mouse_down_us"),
        "app_mouse_down_to_tracking": ("popup_mouse_down_us", "popup_tracking_started_us"),
        "tracking_to_quartz": ("popup_tracking_started_us", "quartz_us"),
        "quartz_query": ("quartz_started_us", "quartz_us"),
        "quartz_to_inventory": ("quartz_us", "inventory_us"),
        "inventory_to_layout": ("inventory_us", "layout_us"),
        "tracking_to_capture": ("popup_tracking_started_us", "sample_us"),
        "capture_to_encode_queue": ("sent_frame_sample_us", "encode_queued_us"),
        "encoder_queue": ("encode_queued_us", "encode_started_us"),
        "encode": ("encode_started_us", "encoded_us"),
        "encode_to_send_queue": ("encoded_us", "video_queued_us"),
        "send_queue": ("video_queued_us", "write_started_us"),
        "write": ("write_started_us", "sent_us"),
        "receive_to_decode": ("video_received_us", "decoded_us"),
    }
    if sent and sent["pts_us"] == str(decoded.get("pts_us")):
        segments["send_to_receive"] = ("sent_us", "video_received_us")
    timings["segments_ms"] = {
        name: (stamps[end] - stamps[start]) / 1_000
        for name, (start, end) in segments.items() if start in stamps and end in stamps
    }
    return timings


def check_seamless(output, events, checks, errors, *, popup_latency_warnings=None):
    latency = errors if popup_latency_warnings is None else popup_latency_warnings
    controller_log = read_if_present(output / "controller.log")
    listings = list(controller_records(controller_log, "App view windows "))
    streams = {
        (window["window_id"], window["stream_id"]): window
        for listing in listings
        for window in listing["windows"]
        if window["parent_window_id"] is None and window["stream_id"] is not None
    }
    main = next((window for window in streams.values() if window["title"] == MAIN_WINDOW), None)
    custom = next((window for window in streams.values() if window["title"] == CUSTOM_WINDOW), None)
    checks["windows"] = {
        "received_list": bool(listings),
        "main_stream": None if main is None else main["stream_id"],
        "custom_stream": None if custom is None else custom["stream_id"],
    }
    if main is None:
        errors.append("Window inventory does not contain a stream for TestWindows.")
    if custom is None:
        errors.append("Second window did not open with its own stream.")
    frames = checks["frames"] = {}
    for (window_id, stream_id), window in streams.items():
        name = f"window-{window_id}-stream-{stream_id}.png"
        try:
            frame = check_frame(output / "windows" / name, check_corners=False)
            frames[name] = frame
            if window["title"] == MAIN_WINDOW:
                if not frame["test_window_visible"]:
                    errors.append("Main window frame does not show the TestWindows editor.")
            else:
                frame.pop("test_window_visible")
            if frame["black_top_band"]:
                errors.append(f"{name} has a black top band of {frame['top_band_rows']} consecutive rows.")
        except (OSError, ValueError) as error:
            errors.append(f"Frame check failed for {name}: {error}")
    if custom is not None:
        drag = checks["drag"] = check_drag(controller_log, events, custom)
        if not drag["ordered"]:
            errors.append("Custom title bar did not report drag start, move and end in order.")
        if not drag["restored"]:
            errors.append("Custom title bar window did not return to its pre-drag origin after release.")
    if main is not None:
        popup = checks["popup"] = popup_timings(
            read_if_present(output / "host/host.log"), controller_log, main["window_id"], event_records(events)
        )
        if popup["discovery_ms"] is None:
            errors.append("The host did not report discovering the main window's menu.")
        elif popup["discovery_ms"] >= 50:
            latency.append(f"The host found the main window's menu after {popup['discovery_ms']:.1f} ms, expected under 50 ms.")
        if popup["first_frame_ms"] is None:
            errors.append("No decoded frame showed the main window's menu marker.")
        elif popup["first_frame_ms"] >= 100:
            latency.append(f"The main window's menu took {popup['first_frame_ms']:.1f} ms to decode, expected under 100 ms.")


def clean_up(actions, errors):
    # Give host shutdown a chance to restore the windows before the fixture exits.
    handlers = {sig: signal.signal(sig, signal.SIG_IGN) for sig in (signal.SIGINT, signal.SIGTERM)}
    try:
        for action in actions:
            try:
                action()
            except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
                errors.append(f"Cleanup: {error}")
    finally:
        for sig, previous in handlers.items():
            signal.signal(sig, previous)


def check_multi_app(output, events, checks, errors):
    log = (output / "controller.log").read_text()
    pairs = list(controller_records(log, "App view pair opened "))
    closed = list(controller_records(log, "App view pair closed "))
    # Count the open trace separately from the close trace.
    paired = pairs[0] if len(pairs) == 1 else {}
    views = paired.get("views", [])
    streams = paired.get("streams", [])
    checks["multi_app"] = {
        "two_views": len(views) == 2 and all(views) and len(set(views)) == 2,
        "two_window_streams": len(streams) == 2 and all(streams) and len(set(streams)) == 2,
        "first_closed_with_second_active": len(views) == 2
        and closed == [{"closed": views[0], "remaining": views[1]}],
    }
    for name, path, expected in [
        ("first", events, FIRST_APP_TEXT),
        ("second", output / "events-second.jsonl", SECOND_APP_TEXT),
    ]:
        records = list(event_records(path))
        commits = [record for record in records if record["event"] == "committed_text"]
        checks["multi_app"][f"{name}_received_only_its_text"] = (
            any(record["event"] == "editor_click" for record in records)
            and "".join(record["text"] for record in commits) == expected
            and commits[-1]["value"] == expected
        )
    errors.extend(f"Multi-app check failed: {name}." for name, passed in checks["multi_app"].items() if not passed)


def scenario(args, latency_mode=None):
    output = args.output.resolve()
    if latency_mode:
        output /= latency_mode
    output.mkdir(mode=0o700, parents=True)
    errors, expected_failures, cleanup = [], [], []
    checks = {}
    controller_attempted = False
    events = output / "events.jsonl"
    guard = ProductionGuard(args.production_log)
    try:
        guard.check()
        host = Host(args.host_app.resolve(), output / "host")
        fixture_output = output / "test-windows"
        fixture_output.mkdir()
        fixture = AppProcess(args.test_app.resolve(), "TestWindows", fixture_output)
        fixtures = [(fixture, events)]
        second = None
        if args.scenario == "multi-app":
            if args.second_test_app is None:
                raise ValueError("Pass --second-test-app for the multi-app scenario.")
            second_output = output / "test-windows-second"
            second_output.mkdir()
            second = AppProcess(args.second_test_app.resolve(), "TestWindows", second_output)
            if fixture.identifier == second.identifier:
                raise ValueError("Use two fixture bundles with distinct bundle identifiers.")
            fixtures.append((second, output / "events-second.jsonl"))
        # Local runners using a fixture bundle must take turns.
        with ExitStack() as locks:
            for app, _ in fixtures:
                lock = locks.enter_context(app.executable.open("rb"))
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            try:
                cleanup.append(host.stop)
                environment = None
                fixture_args = ["--events", events]
                if latency_mode:
                    (output / "raw").mkdir()
                    (output / "decoded").mkdir()
                    environment = {
                        "KD_APP_VIEW_LATENCY_RAW": output / "raw",
                        "KD_APP_VIEW_LATENCY_BASELINE": "1" if args.latency_policy == "baseline" else "0",
                    }
                    fixture_args.extend(["--latency", latency_mode, output / "start"])
                elif args.scenario == "seamless":
                    environment = {"KD_APP_VIEW_POPUP_TRACE": "1"}
                elif args.scenario in ("window-choice", "shared-stage"):
                    fixture_args.append(f"--{args.scenario}")
                status = host.start(LOOPBACK, guard, environment=environment)
                if not (status["accessibility"] and status["screen_recording"]):
                    raise RuntimeError("Test host lacks accessibility or screen recording permission. See host/host.log.")
                for app, path in fixtures:
                    guard.check()
                    cleanup.append(app.stop)
                    app.start(fixture_args if app is fixture else ["--events", path])

                    def fixture_ready():
                        pid = app.running_pid()
                        if pid:
                            return next((record for record in event_records(path)
                                         if record["event"] == "ready" and record["pid"] == pid), None)

                    wait_for(fixture_ready, 15, f"{app.identifier} did not become ready.", guard)
                controller_attempted = True
                run_controller(host, status, fixture, output, guard, args.scenario, events, second,
                               controller=getattr(args, "controller", None))
            finally:
                clean_up(cleanup, errors)
    except KeyboardInterrupt:
        if latency_mode:
            raise
        errors.append("Scenario interrupted.")
    except (OSError, ValueError, KeyError, RuntimeError, subprocess.SubprocessError) as error:
        errors.append(str(error))

    if controller_attempted and latency_mode:
        try:
            measurement = json.loads((output / "measurement.json").read_text())
            checks["latency"] = measurement
            measurement["quality"] = latency_quality(output, measurement["references"])
            measurement["fixture_draw_fps"] = [
                1000 * record["count"] / record["elapsed_ms"]
                for record in event_records(events) if record["event"] == "latency_draws"
            ]
        except (OSError, ValueError, KeyError) as error:
            errors.append(f"Could not verify latency artifacts: {error}")
    elif controller_attempted and args.scenario == "multi-app":
        try:
            check_multi_app(output, events, checks, errors)
        except (OSError, ValueError, KeyError) as error:
            errors.append(f"Could not check multi-app artifacts: {error}")
    elif controller_attempted and args.scenario == "shared-stage":
        try:
            stage = check_shared_stage(read_if_present(output / "controller.log"))
            checks["shared_stage"] = stage
            if stage["first_ms"] > 3000:
                errors.append("The six application windows took more than 3000 ms to show content.")
        except (OSError, ValueError, RuntimeError) as error:
            errors.append(f"Could not check the application stage: {error}")
    elif controller_attempted and args.scenario == "window-choice":
        try:
            records = list(controller_records(read_if_present(output / "controller.log"), "App view window choice "))
            if len(records) != 1:
                errors.append("Missing the window selection and restoration result.")
            else:
                checks["window_choice"] = records[0]
        except (OSError, ValueError) as error:
            errors.append(f"Could not check window selection: {error}")
    elif controller_attempted:
        try:
            checks["input"] = check_input(events)
            for name, passed in checks["input"].items():
                if not passed:
                    errors.append(f"Input check failed: {name}.")
        except (OSError, ValueError, KeyError) as error:
            errors.append(f"Could not read input events: {error}")
        try:
            if args.scenario == "seamless":
                check_seamless(
                    output, events, checks, errors,
                    popup_latency_warnings=expected_failures if args.record_popup_latency else None,
                )
            else:
                checks["frame"] = check_single_frame(output / "frame.png", errors, expected_failures)
        except (OSError, ValueError, KeyError) as error:
            errors.append(f"Could not check scenario artifacts: {error}")
    result = {
        "scenario": args.scenario, "passed": not errors, "checks": checks,
        "errors": errors, "expected_failures": expected_failures,
    }
    (output / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    for message in errors:
        print(f"FAIL {message}")
    for message in expected_failures:
        print(f"EXPECTED {message}")
    print(f"{'PASS' if result['passed'] else 'FAIL'} {args.scenario}. Results in {output}.")
    return int(not result["passed"])


def latency_scenario(args):
    output = args.output.resolve()
    output.mkdir(mode=0o700, parents=True)
    cases = {}
    for mode in LATENCY_MODES:
        scenario(args, mode)
        cases[mode] = json.loads((output / mode / "result.json").read_text())
    passed = all(case["passed"] for case in cases.values())
    result = {"scenario": "latency", "policy": args.latency_policy, "passed": passed, "cases": cases}
    (output / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    print(f"{'PASS' if passed else 'FAIL'} latency. Results in {output}.")
    return int(not passed)


def host_command(args):
    output = args.output.resolve()
    if args.action == "start":
        guard = ProductionGuard(args.production_log)
        guard.check()
        host = Host(args.app.resolve(), output)
        try:
            status = host.start(args.listen, guard)
        except BaseException:
            errors = []
            clean_up([host.stop], errors)
            for error in errors:
                print(error)
            raise
        print(json.dumps(status))
    else:
        manifest = json.loads((output / "launch.json").read_text())
        host = Host(Path(manifest["app"]), output, resume=True)
        if args.action == "stop":
            host.stop()
        print(json.dumps(host.status()))
    return 0


def check_shared_stage(log):
    probes = list(controller_records(log, "App view shared stage "))
    resources = list(controller_records(log, "App view video_resources "))
    if len(probes) != 1 or resources != [{"open_decoders": 1}, {"closed_decoders": 0}]:
        raise RuntimeError("Missing verified stage pixel statistics or the decoder lifetime records.")
    first_ms = probes[0].get("first_ms")
    if not isinstance(first_ms, (int, float)) or not math.isfinite(first_ms) or first_ms <= 0:
        raise ValueError("An invalid shared stage startup duration was reported.")
    return dict(probes[0], decoder_counts=resources)


def interrupt(_signal, _frame):
    raise KeyboardInterrupt


def main():
    os.umask(0o077)
    signal.signal(signal.SIGTERM, interrupt)
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    run = commands.add_parser("run")
    run.add_argument("scenario", choices=[
        "single-window", "seamless", "multi-app", "latency", "matched-startup", "idle-isolation",
        "window-choice", "shared-stage",
    ])
    run.add_argument("--host-app", type=Path, required=True)
    run.add_argument("--test-app", type=Path)
    run.add_argument("--second-test-app", type=Path)
    run.add_argument("--output", type=Path, required=True)
    run.add_argument("--production-log", type=Path, action="append", required=True)
    run.add_argument("--latency-policy", choices=["baseline", "optimized"], default="optimized")
    run.add_argument("--chrome-app", type=Path)
    run.add_argument("--controller", type=Path)
    run.add_argument("--runs", type=int, default=20)
    run.add_argument("--idle-seconds", type=int, default=400)
    run.add_argument("--record-popup-latency", action="store_true",
                     help="Report measured menu latency overruns without failing seamless.")
    host = commands.add_parser("host")
    actions = host.add_subparsers(dest="action", required=True)
    for action in ("start", "stop", "status"):
        step = actions.add_parser(action)
        step.add_argument("--output", type=Path, required=True)
        if action == "start":
            step.add_argument("--app", type=Path, required=True)
            step.add_argument("--listen", type=endpoint, default=LOOPBACK)
            step.add_argument("--production-log", type=Path, action="append", required=True)
    args = parser.parse_args()
    try:
        if args.command == "run" and args.scenario in ("matched-startup", "idle-isolation"):
            return browser_scenario(args)
        if args.command == "run" and args.test_app is None:
            parser.error("--test-app is required for this scenario")
        if args.command == "run" and args.scenario in ("window-choice", "shared-stage") and args.controller is None:
            parser.error(f"--controller is required for {args.scenario}")
        if args.command == "run" and args.scenario == "latency":
            return latency_scenario(args)
        return scenario(args) if args.command == "run" else host_command(args)
    except KeyboardInterrupt:
        parser.exit(130, "Interrupted.\n")
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    raise SystemExit(main())
