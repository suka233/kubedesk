"""Capture an actual browser session and the X11 desktop it controls."""

import argparse
import json
import os
import signal
import subprocess
import tempfile
import time
from contextlib import ExitStack
from pathlib import Path
from urllib.error import URLError
from urllib.request import urlopen

from align import AlignmentError, align
from encode import Frames, encode_media, write_manifest
from scene import read_scene


HERE = Path(__file__).resolve().parent
MEDIA = HERE.parent
ORIGIN = "http://127.0.0.1:8080"
WIDTH, HEIGHT, FPS = 928, 992, 25
DURATION, LEAD = 20_000, 1200
TIMING = {"offsets": [0, 360, 800, 21_600, 21_960, 22_400], "pulse": 160}
DEVICE_ID = "x45678901"
PASSWORD = "m3k8p7"


def wait_for(ready, description, timeout=30):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if ready():
            return
        time.sleep(.1)
    raise RuntimeError(f"Timed out waiting for {description}.")


def server_ready():
    try:
        with urlopen(f"{ORIGIN}/healthz", timeout=1) as response:
            return response.status == 200
    except URLError:
        return False


def start(stack, *command, **options):
    process = subprocess.Popen(command, **options)

    def stop():
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()

    stack.callback(stop)
    return process


def desktop(stack, work, config_file):
    start(stack, "Xvfb", os.environ["DISPLAY"], "-screen", "0", f"{WIDTH}x{HEIGHT}x24",
          "-dpi", "96", "-nolisten", "tcp")
    wait_for(lambda: subprocess.run(["xdpyinfo"], stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL).returncode == 0, "the X11 display")
    wm_home = work / ".fluxbox"
    wm_home.mkdir()
    settings = wm_home / "init"
    defaults = Path("/etc/X11/fluxbox/init").read_text()
    settings.write_text(defaults + "\nsession.screen0.toolbar.visible: false\n"
                        "session.screen0.focusModel: ClickFocus\n"
                        "session.screen0.focusNewWindows: true\n")
    start(stack, "fluxbox", "-rc", str(settings), env={**os.environ, "HOME": str(work)},
          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    wait_for(lambda: "window id #" in subprocess.check_output(
        ["xprop", "-root", "_NET_SUPPORTING_WM_CHECK"], text=True), "the window manager")
    subprocess.run(["xsetroot", "-solid", "#243651"], check=True)

    terminal = (
        "  ops $ lab status\n\n"
        "  gateway       healthy\n"
        "  queue         ready\n"
        "  backup        complete\n\n"
        "  ops $ "
    )
    start(stack, "xterm", "-title", "Diagnostics",
          "-geometry", "56x9+112+612", "-fa", "DejaVu Sans Mono", "-fs", "14", "-b", "16",
          "-bg", "#172235", "-fg", "#cee4ed", "-e", "sh", "-c",
          'printf "%s" "$1"; exec sleep infinity', "terminal", terminal)
    start(stack, "python3", str(HERE / "desktop.py"), str(config_file))
    wait_for((work / "desktop-ready.json").is_file, "the demonstration dashboard")


def record(work, locale, theme):
    device = "机房服务器" if locale == "zh" else "Lab Server"
    config = {"work": str(work), "origin": ORIGIN, "width": WIDTH, "height": HEIGHT, "fps": FPS,
              "locale": locale, "theme": theme, "device": device, "id": DEVICE_ID, "password": PASSWORD,
              "lead": LEAD, "duration": DURATION, "timing": TIMING}
    config_file = work / "recording.json"
    config_file.write_text(json.dumps(config), encoding="utf-8")
    host_data = work / "device"
    host_data.mkdir()
    (host_data / "settings.toml").write_text(
        f"device_name = {json.dumps(device, ensure_ascii=False)}\ndevice_name_custom = true\n",
        encoding="utf-8",
    )

    wait_for(server_ready, "the local server")
    with ExitStack() as stack:
        desktop(stack, work, config_file)
        log = work / "host.log"
        with log.open("w") as host_log:
            host = start(stack, "kubedesk", "--data-dir", str(host_data), "serve",
                         "--server", ORIGIN, "--listen", "127.0.0.1:0", "--id", DEVICE_ID,
                         "--approve", "auto", "--password", PASSWORD, "--permissions", "view,input",
                         stdin=subprocess.PIPE, stdout=host_log, stderr=subprocess.STDOUT)
        try:
            def registered():
                if host.poll() is not None:
                    raise RuntimeError("The controlled device exited before registering.")
                return f"Hosting ID={DEVICE_ID} " in log.read_text()

            wait_for(registered, "the controlled device to register")
            capture = start(
                stack, "ffmpeg", "-v", "error", "-nostdin", "-thread_queue_size", "64",
                "-f", "x11grab", "-draw_mouse", "1", "-framerate", str(FPS),
                "-video_size", f"{WIDTH}x{HEIGHT}", "-i", os.environ["DISPLAY"],
                "-an", "-fps_mode", "passthrough", "-c:v", "ffv1", "-threads:v", "2",
                str(work / "desktop.mkv"),
            )
            try:
                subprocess.run(["node", str(HERE / "controller.mjs"), str(config_file)],
                               check=True, timeout=65)
            finally:
                if capture.poll() is None:
                    capture.send_signal(signal.SIGINT)
                capture.wait(timeout=10)
            if "Session started" not in log.read_text():
                raise RuntimeError("The controlled device did not report a session.")
        except (subprocess.SubprocessError, RuntimeError):
            print(log.read_text(), flush=True)
            raise
    return align(work, config)


def main(locale, theme):
    output = Path("/out")
    scene = read_scene(MEDIA / "scenes" / "live-remote.json", MEDIA.parent.parent)
    with tempfile.TemporaryDirectory(prefix="live-recording-") as directory:
        work = Path(directory)
        left, right = record(work, locale, theme)
        frames_dir = work / scene.name
        subprocess.run([
            "python3", str(MEDIA / "compose.py"), "side-by-side", str(left), str(right),
            "--height", str(scene.canvas.height), "--fps", str(FPS), "--output", str(frames_dir),
        ], check=True)
        frames = Frames.read(frames_dir)
        if frames.count != DURATION * FPS // 1000:
            raise ValueError(f"The composition produced {frames.count} frames.")
        start = json.loads((work / "sync.json").read_text())["start"] + LEAD
        moved = json.loads((work / "notes-window.json").read_text())["at"]
        poster = min(frames.count - 1, int(max(17, (moved - start) / 1000 + .5) * FPS))
        frames = Frames(frames.directory, frames.fps, frames.count, poster)
        destination = output / scene.name / f"{locale}-{theme}"
        entries = encode_media(frames, destination, output, scene.name, scene.formats,
                               still=scene.still, canvas=scene.canvas)
        write_manifest(destination / "manifest.json", entries)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("locale", choices=("zh", "en"))
    parser.add_argument("theme", choices=("light", "dark"))
    args = parser.parse_args()
    try:
        main(args.locale, args.theme)
    except AlignmentError as error:
        print(error, flush=True)
        raise SystemExit(os.EX_TEMPFAIL) from error
