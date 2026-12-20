#!/usr/bin/env python3
"""Exercise the desktop bundle with local peers on X11 and Wayland."""

import csv
import io
import json
import os
from pathlib import Path
import pwd
import re
import shutil
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time
import traceback
import urllib.request

from PIL import Image


BIN = Path('/target/release')
SERVER = 'http://127.0.0.1:31119'
APP_ID = 'com.usekube.kubedesk.dev'
APP_NAME = 'KubeDesk Dev'
PASSWORD = 'example-test-password'
PROBE_COLOR = (18, 214, 161)
PORTAL_CONSENT_DELAY = 22


def run(*args, env=None, check=True, **kwargs):
    return subprocess.run(args, env=env, check=check, timeout=kwargs.pop('timeout', 15), **kwargs)


def until(test, description, timeout=25):
    deadline = time.monotonic() + timeout
    last_error = None
    while time.monotonic() < deadline:
        try:
            result = test()
            if result:
                return result
        except (OSError, subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
            last_error = error
        time.sleep(0.15)
    raise AssertionError(f'Timed out waiting for {description}') from last_error


def read(path):
    return path.read_text(errors='replace') if path.exists() else ''


def stop(process, sig=signal.SIGTERM):
    if process.poll() is None:
        process.send_signal(sig)
        try:
            process.wait(timeout=4)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=4)


def image_label(get_image, wanted, top=0, bottom=None, left=0, right=None, timeout=22):
    def visible():
        image = get_image()
        area = image.crop((left, top, right or image.width, bottom or image.height))
        buffer = io.BytesIO()
        area.save(buffer, format='PNG')
        result = run('tesseract', 'stdin', 'stdout', '--psm', '11', 'tsv',
                     env=os.environ | {'OMP_THREAD_LIMIT': '1'},
                     input=buffer.getvalue(), capture_output=True)
        lines = {}
        for row in csv.DictReader(io.StringIO(result.stdout.decode()), delimiter='\t'):
            word = (row.get('text') or '').strip().casefold()
            if word:
                key = tuple(row[key] for key in ('block_num', 'par_num', 'line_num'))
                lines.setdefault(key, []).append((word, row))
        text = wanted.casefold().split()
        for line in lines.values():
            words = [word.strip('.,:!?') for word, _ in line]
            for offset in range(len(line) - len(text) + 1):
                if words[offset:offset + len(text)] == text:
                    first, last = line[offset][1], line[offset + len(text) - 1][1]
                    return (left + (int(first['left']) + int(last['left']) + int(last['width'])) // 2,
                            top + int(first['top']) + int(first['height']) // 2)
        return None

    return until(visible, f'visible text {wanted!r}', timeout)


class Scope:
    def __init__(self, folder):
        self.folder = folder
        self.folder.mkdir(parents=True, exist_ok=True)
        self.processes = []

    def __enter__(self):
        return self

    def __exit__(self, *_):
        for process in reversed(self.processes):
            stop(process)

    def start(self, name, *cmd, env=None, stdin=subprocess.DEVNULL):
        log = self.folder / f'{name}.log'
        with log.open('wb') as stream:
            process = subprocess.Popen(cmd, env=env, stdin=stdin, stdout=stream, stderr=stream)
        self.processes.append(process)
        return process, log


class Screen:
    def __init__(self, scope, display, size, scale=1):
        self.env = os.environ | {
            'DISPLAY': display,
            'GDK_BACKEND': 'x11',
            'GDK_SCALE': str(scale),
            'XDG_SESSION_TYPE': 'x11',
            'LIBGL_ALWAYS_SOFTWARE': '1',
        }
        self.env.pop('WAYLAND_DISPLAY', None)
        scope.start(f'xvfb-{display[1:]}', 'Xvfb', display, '-screen', '0', f'{size}x24', '-nolisten', 'tcp')
        until(lambda: self.command('xdpyinfo').returncode == 0, f'X display {display}')
        scope.start(f'wm-{display[1:]}', 'openbox', env=self.env)
        until(lambda: '_NET_SUPPORTING_WM_CHECK(WINDOW)' in self.command(
            'xprop', '-root', '_NET_SUPPORTING_WM_CHECK').stdout.decode(), 'window manager')

    def command(self, *args):
        return run(*args, env=self.env, check=False, capture_output=True)

    def x(self, *args):
        return run('xdotool', *map(str, args), env=self.env, capture_output=True)

    def apps(self):
        result = self.command('xdotool', 'search', '--onlyvisible', '--class', APP_ID)
        return result.stdout.decode().splitlines()

    def click(self, point, button=1):
        self.x('mousemove', *point, 'click', button)

    def keys(self, *keys):
        self.x('key', '--clearmodifiers', *keys)

    def type(self, text):
        self.x('type', '--clearmodifiers', '--delay', 18, text)

    def image(self):
        return Image.open(io.BytesIO(run(
            'import', '-window', 'root', 'png:-', env=self.env, capture_output=True,
        ).stdout)).convert('RGB')

    def label(self, wanted, top=0, bottom=None, left=0, right=None, timeout=22):
        return image_label(self.image, wanted, top, bottom, left, right, timeout)

    def geometry(self, window):
        values = run('xwininfo', '-id', window, env=self.env, capture_output=True, text=True).stdout
        return {key: int(value) for key, value in re.findall(
            r'(?m)^\s*(?:Absolute upper-left )?(X|Y|Width|Height):\s+(-?\d+)', values)}

    def clipboard(self):
        return self.command('xclip', '-selection', 'clipboard', '-out').stdout.decode(errors='replace')

    def offer(self, scope, name, text):
        process, _ = scope.start(name, 'xclip', '-selection', 'clipboard', '-in', '-quiet',
                                 env=self.env, stdin=subprocess.PIPE)
        process.stdin.write(text.encode())
        process.stdin.close()


def app_data(scope, name, **settings):
    data = scope.folder / name
    data.mkdir()
    (data / 'desktop.json').write_text(json.dumps({'settings': {
        'serverAddress': SERVER, 'language': 'en', 'theme': 'light',
        'approvalMode': 'fixedPasswordDirect', 'permissions': ['view', 'input', 'clipboard', 'file'],
        **settings,
    }}))
    return data


def start_app(scope, app, env, data, key):
    return scope.start('desktop', app, env=env | {'KD_DATA_DIR': str(data), 'KD_SERVER_KEY': key})


def modal_image(screen, before):
    def shown():
        frame = screen.image()
        points = [(frame.width * x // 8, frame.height * y // 8)
                  for x in (1, 7) for y in (1, 2, 6, 7)]
        dimmed = sum(sum(before.getpixel(point)) - sum(frame.getpixel(point)) > 120
                     for point in points)
        return frame if dimmed >= 4 else None

    return until(shown, 'dialog paint over the home screen')


def device_id(data):
    settings = read(data / 'core/settings.toml')
    match = re.search(r'(?m)^"http://127\.0\.0\.1:31119/?"\s*=\s*"([^"]+)"', settings)
    return match.group(1) if match else None


def record_ldd(app, artifacts):
    app = app.resolve()
    files = [app, *sorted((app.parent / 'lib').glob('*.so'))]
    with (artifacts / 'ldd.txt').open('w') as output:
        elf = run('readelf', '-d', app, capture_output=True, text=True).stdout
        assert '$ORIGIN/lib' in elf, 'Bundle launcher has no relative runpath'
        for path in files:
            result = run('ldd', path, capture_output=True, text=True).stdout
            output.write(f'\n{path.name}\n{result}')
            assert 'not found' not in result, f'Missing runtime library for {path.name}'
            assert 'libpipewire-' not in result, result
            if path.name == 'libkd_flutter.so':
                assert not re.search(r'lib(vpx|dav1d|opus)\.so', result), result


def pattern_box(image):
    # Locate the orange square in the synthetic 320x180 feed. A second frame
    # must show it at a different position, ruling out a static screenshot.
    small = image.resize((image.width // 4, image.height // 4))
    pixels = small.load()
    points = [(x, y) for y in range(small.height // 5, small.height)
              for x in range(small.width)
              if all(abs(value - target) <= 18 for value, target in zip(pixels[x, y], (224, 128, 64)))]
    if len(points) < 35:
        return None
    return (min(x for x, _ in points), min(y for _, y in points),
            max(x for x, _ in points), max(y for _, y in points))


def connect_from_ui(screen, peer, use_pointer):
    width, height = screen.image().size
    if use_pointer:
        x, y = screen.label('Connect to a remote device', left=width // 3, bottom=height // 2)
        screen.click((x, y + 76 * int(screen.env['GDK_SCALE'])))
    screen.type(peer)
    screen.keys('Return')
    screen.label('Password required', left=width // 3, right=width * 2 // 3,
                 top=height // 4, bottom=height * 3 // 4)
    screen.type(PASSWORD)
    screen.keys('Return')


def read_events(path):
    return [json.loads(line) for line in read(path).splitlines() if line.endswith('}')]


def settings_screens(screen, window, artifacts):
    geometry = screen.geometry(window)
    x, y = screen.label('Nearby devices', bottom=170)
    screen.click((x + 90, y))
    screen.label('Settings', bottom=180)
    remaining = {'security of this device': 'settings-security.png',
                 'check for updates automatically': 'settings-system.png'}
    for _ in range(26):
        frame = screen.image()
        buffer = io.BytesIO()
        frame.save(buffer, format='PNG')
        visible = run('tesseract', 'stdin', 'stdout', '--psm', '11',
                      env=os.environ | {'OMP_THREAD_LIMIT': '1'},
                      input=buffer.getvalue(), capture_output=True).stdout.decode().casefold()
        labels = {line.strip() for line in visible.splitlines()}
        assert labels.isdisjoint({'run in the background', 'unattended access'}), visible
        for heading, name in list(remaining.items()):
            if heading in visible:
                frame.save(artifacts / name)
                del remaining[heading]
        if not remaining:
            break
        screen.x('mousemove', geometry['X'] + geometry['Width'] // 2,
                 geometry['Y'] + 360, 'click', '--repeat', 3, '5')
        time.sleep(0.3)
    assert not remaining, f'Missing settings sections: {list(remaining)}'
    screen.keys('Escape')
    screen.label('Connect to a remote device')


def expect_wayland_toolbar(screen):
    width, height = screen.image().size

    def layout():
        image = screen.image()
        middle_band = range(width // 4, width * 3 // 4, 16)
        needed = len(middle_band) * 0.9
        strip_bottom = next((y for y in range(20, height // 3)
                             if sum(min(image.getpixel((x, y - 1))) > 180 for x in middle_band) >= needed
                             and sum(max(image.getpixel((x, y))) < 55 for x in middle_band) >= needed), None)
        if strip_bottom is None:
            return None
        strip_pixels = [x for x in range(width)
                        if min(image.getpixel((x, strip_bottom - 5))) > 180]
        if len(strip_pixels) < width // 2:
            return None
        middle = (strip_pixels[0] + strip_pixels[-1]) // 2
        bright = []
        for y in range(strip_bottom, strip_bottom + 65):
            row = [image.getpixel((x, y)) for x in range(middle - 130, middle + 130, 4)]
            if sum(min(pixel) > 190 for pixel in row) >= len(row) * 0.75:
                bright.append(y)
        # The toolbar starts ten logical pixels below the strip. The light
        # capsule is at least 40 pixels tall when its top is not covered.
        picture = image.getpixel((middle + 320, strip_bottom + 3))
        strip = image.getpixel((middle + 320, strip_bottom - 5))
        if (len(bright) >= 39 and 6 <= bright[0] - strip_bottom <= 15
                and max(picture) < 55 and min(strip) > 180):
            return image
        return None

    return until(layout, 'full session toolbar and picture below the Wayland tab strip', 8)


def controller(scope, screen, app, key, artifacts, index, wayland=None):
    peer = f'example-pattern-{index}'
    recording = scope.folder / 'input.jsonl'
    _, host_log = scope.start('pattern', BIN / 'kubedesk', '--data-dir', scope.folder / 'pattern',
                              'serve', '--server', SERVER, '--id', peer, '--password', PASSWORD,
                              '--approve', 'auto', '--permissions', 'view,input', '--pattern',
                              '--record-input', recording, env=screen.env)
    until(lambda: f'Hosting ID={peer}' in read(host_log), 'pattern host registration')
    data = app_data(scope, 'desktop-state', toolbarPinned=bool(wayland))
    process, log = start_app(scope, app, wayland or screen.env, data, key)
    window = None
    if not wayland:
        window = until(screen.apps, 'branded desktop window')[0]
        wm_class = screen.command('xprop', '-id', window, 'WM_CLASS').stdout.decode()
        assert wm_class.count(f'"{APP_ID}"') == 2, wm_class
    width, height = screen.image().size
    # Keep the left column of the centered Weston window out of the OCR sample.
    connect_left = width // 2 - 40 if wayland else width // 3
    screen.label('Connect to a remote device', left=connect_left, bottom=height // 2)
    if index == 1:
        screen.label('Experimental', right=500)
        home = screen.image()
        home.save(artifacts / 'home.png')
        screen.click(screen.label('Sign in', bottom=155))
        modal_image(screen, home).save(artifacts / 'login.png')
        screen.keys('Escape')
        screen.label('Connect to a remote device')
        launcher = [app]
        if app == Path('/usr/bin/kubedesk-desktop'):
            launcher = ['gio', 'launch', f'/usr/share/applications/{APP_ID}.desktop']
        run(*launcher, 'kubedesk://guest?id=example', env=screen.env | {'KD_DATA_DIR': str(data)})
        close_guest = screen.label('Close tab')
        assert screen.apps() == [window], 'A second instance opened another main window'
        screen.click(close_guest)
        screen.label('Connect to a remote device')
        settings_screens(screen, window, artifacts)
    elif index == 'wayland':
        screen.image().save(artifacts / 'home-wayland.png')
    # The remote-ID field is autofocused. Keep the Weston smoke test on
    # keyboard navigation so Xvfb pointer warps cannot blur that field.
    connect_from_ui(screen, peer, use_pointer=not wayland)

    def frame():
        image = screen.image()
        box = pattern_box(image)
        return (image, box) if box else None

    _, first = until(frame, 'visible video texture', 35)
    def moving_frame():
        newest = frame()
        return newest if newest and newest[1] != first else None
    image, _ = until(moving_frame, 'moving decoded frames')

    def increasing_submissions():
        values = [int(value) for value in re.findall(
            r'native texture presentation .*?submitted_frames=(\d+)',
            read(data / 'core/logs/kubedesk.log'))]
        return len(values) >= 2 and values[-1] > values[0] > 0
    until(increasing_submissions, 'increasing native texture submissions')
    if wayland:
        image = expect_wayland_toolbar(screen)
    image.save(artifacts / f'controller-{index}.png')

    assert process.poll() is None, read(log)
    if not window:
        return
    geometry = screen.geometry(window)
    x = geometry['X'] + geometry['Width'] // 2
    y = geometry['Y'] + geometry['Height'] // 2 + 32 * int(screen.env['GDK_SCALE'])
    screen.click((x, y))
    screen.keys('b')

    def input_arrived():
        events = read_events(recording)
        if not any(event.get('event') == 'mouse_button' and event.get('down') for event in events):
            return False
        if not any(event.get('event') == 'mouse_button' and event.get('down') is False for event in events):
            return False
        if not any(event.get('event') == 'mouse_move' and 100 < event['x'] < 220 and 40 < event['y'] < 145
                   for event in events):
            return False
        return any(event.get('down') and (event.get('hid') in (5, 0x70005) or event.get('char') == 'b')
                   or event.get('text') == 'b' for event in events)
    until(input_arrived, 'mapped mouse position, click and keyboard input at pattern host')
    assert process.poll() is None, read(log)
    if index == 1:
        screen.click((geometry['X'] + 182, geometry['Y'] + 22), button=3)
        screen.click(screen.label('Move to new window'))
        secondary = until(lambda: next((view for view in screen.apps() if view != window), None),
                          'a separate session window')
        image, _ = until(frame, 'video in the detached session window')
        image.save(artifacts / 'controller-multi-window.png')
        screen.x('windowactivate', secondary)
        screen.keys('alt+F4')
        screen.label('Close this window')
        screen.keys('Return')
        until(lambda: screen.apps() == [window], 'home window after closing session window')
        screen.x('windowactivate', window)
        screen.keys('alt+F4')
    else:
        screen.keys('alt+F4')
        screen.label(f'Quit {APP_NAME}')
        screen.keys('Return')
    status = process.wait(timeout=12)
    assert status == 0, f'Desktop exited with status {status}\n{read(log)}'


def prepare_password(scope, data, env):
    process, log = scope.start('password-setup', BIN / 'kubedesk', '--data-dir', data / 'core',
                               'serve', '--server', '', '--pattern', '--password', PASSWORD,
                               '--approve', 'auto', env=env)
    until(lambda: 'Hosting ID=offline' in read(log), 'fixed password verifier')
    stop(process, signal.SIGINT)
    assert process.returncode == 0, read(log)


def controlled(scope, screen, clip_screen, app, key, artifacts, index):
    data = app_data(scope, 'desktop-state')
    prepare_password(scope, data, screen.env)
    desktop, desktop_log = start_app(scope, app, screen.env, data, key)
    until(screen.apps, 'host app window')
    peer = until(lambda: device_id(data), 'host device ID')
    native_log = data / 'core/logs/kubedesk.log'
    until(lambda: 'client host ready' in read(native_log), 'host ready')
    assert '"level":"experimental"' in read(native_log)
    ledger = scope.folder / 'probe.jsonl'
    scope.start('input-probe', sys.executable, __file__, '--probe', ledger, env=screen.env)
    probe = until(lambda: screen.command('xdotool', 'search', '--onlyvisible', '--name', '^Input target$')
                  .stdout.decode().splitlines(), 'input target window')[0]
    geometry = screen.geometry(probe)
    x, y = geometry['X'], geometry['Y']
    expected = f'Test input {index}'
    snapshot = artifacts / f'host-frame-{index}.png'
    snapshot.unlink(missing_ok=True)
    connection = ['--server', SERVER, '--password', PASSWORD, peer]
    viewer, viewer_log = scope.start('viewer', BIN / 'kubedesk', '--data-dir', scope.folder / 'viewer',
        'connect', *connection, '--test-tap', str(x + 180), str(y + 105), '--test-text', expected,
        '--snapshot', snapshot, '--test-clipboard', '--duration', '30', env=clip_screen.env)
    approval = until(lambda: screen.command(
        'xdotool', 'search', '--onlyvisible', '--name', '^Incoming connection$'
    ).stdout.decode().splitlines(), 'first-contact approval window')[0]
    bounds = screen.geometry(approval)
    time.sleep(5.2)  # The first-contact warning delays approval for five seconds.
    _, action_y = screen.label('Reject', top=bounds['Y'] + 4 * bounds['Height'] // 5,
                               bottom=bounds['Y'] + bounds['Height'], left=bounds['X'],
                               right=bounds['X'] + bounds['Width'] // 2)
    action = (bounds['X'] + 3 * bounds['Width'] // 4, action_y)
    screen.click(action)
    until(lambda: approval not in screen.apps(), 'approval window closed')
    def input_received():
        assert desktop.poll() is None, read(desktop_log)
        return any(event.get('text') == expected for event in read_events(ledger))

    until(input_received, 'typed text in GTK entry')
    assert any(event.get('clicked') for event in read_events(ledger)), 'GTK target did not receive the click'
    assert viewer.poll() is None, read(viewer_log)
    until(lambda: screen.command('xdotool', 'search', '--onlyvisible', '--name', '^Remote control active$')
          .returncode == 0, 'live host control panel')
    current = screen.image()
    current.save(artifacts / f'host-{index}.png')

    until(lambda: 'Clipboard synchronization enabled' in read(viewer_log), 'clipboard channel')
    sent = f'example viewer clipboard {index}'
    clip_screen.offer(scope, 'viewer-selection', sent)
    until(lambda: screen.clipboard() == sent, 'viewer-to-host clipboard', 12)
    received = f'example host clipboard {index}'
    screen.offer(scope, 'host-selection', received)
    until(lambda: clip_screen.clipboard() == received, 'host-to-viewer clipboard', 12)
    stop(viewer, signal.SIGINT)
    assert viewer.returncode == 0, read(viewer_log)
    with Image.open(snapshot) as captured:
        assert captured.size == current.size, (captured.size, current.size)
        for point in [(x + 20, y + 22), (x + 320, y + 45), (x + 160, y + 148)]:
            for actual in [captured.getpixel(point)[:3], current.getpixel(point)]:
                assert max(abs(a - b) for a, b in zip(actual, PROBE_COLOR)) <= 25, (point, actual)

def probe(path):
    import gi
    gi.require_version('Gdk', '3.0')
    gi.require_version('Gtk', '3.0')
    from gi.repository import Gdk, GLib, Gtk

    def record(**event):
        with path.open('a') as output:
            print(json.dumps(event), file=output)

    window = Gtk.Window(title='Input target', decorated=False)
    window.move(32, 145)
    window.set_default_size(360, 185)
    fixed = Gtk.Fixed()
    window.add(fixed)
    entry = Gtk.Entry()
    entry.set_size_request(278, 34)
    fixed.put(entry, 40, 88)
    # Each remote tap starts a fresh line, so text typed in an earlier step
    # cannot move the caret into the middle of the next one.
    entry.connect('button-press-event',
                  lambda entry, _event: record(clicked=True) or entry.set_text('') or False)
    entry.connect('changed', lambda entry: record(text=entry.get_text()))
    colors = Gtk.CssProvider()
    colors.load_from_data(b'window { background-color: #12d6a1; }')
    Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), colors,
                                            Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
    if 'wayland' in (os.environ.get('XDG_SESSION_TYPE'), os.environ.get('GDK_BACKEND')):
        # Headless sway's screencopy waits for damage. Keep one small patch
        # changing while leaving the screenshot sample points static.
        marker = Gtk.Label(label='•')
        fixed.put(marker, 15, 162)

        def redraw_marker():
            marker.set_text('○' if marker.get_text() == '•' else '•')
            return GLib.SOURCE_CONTINUE

        GLib.timeout_add(250, redraw_marker)
    window.show_all()
    Gtk.main()


def wayland_smoke(scope, screen, app, key, artifacts, database):
    runtime = scope.folder / 'wayland-runtime'
    runtime.mkdir(mode=0o700)
    socket = 'test-wayland'
    width, height = screen.image().size
    _, log = scope.start('weston', 'weston', '--backend=x11-backend.so',
                         '--xwayland', '--fullscreen', f'--width={width}', f'--height={height}',
                         f'--socket={socket}', '--shell=desktop-shell.so',
                         env=screen.env | {'XDG_RUNTIME_DIR': str(runtime)})
    until(lambda: (runtime / socket).is_socket(), 'Weston Wayland socket')
    match = until(lambda: re.search(r'xserver listening on display (:\d+)', read(log)), 'XWayland display')
    output = until(lambda: re.search(r'x11 output .*window id (\d+)', read(log)), 'Weston output window')
    screen.x('windowactivate', '--sync', output.group(1))
    # A working session bus with no activatable desktop portal.
    config = runtime / 'bus.conf'
    config.write_text(f'''<busconfig>
      <type>session</type><listen>unix:tmpdir={runtime}</listen>
      <policy context="default"><allow send_destination="*"/><allow receive_sender="*"/>
      <allow own="*"/></policy></busconfig>''')
    _, bus_log = scope.start('no-portal-bus', 'dbus-daemon', f'--config-file={config}',
                             '--nofork', '--print-address=1')
    bus = until(lambda: re.search(r'^unix:\S+', read(bus_log)), 'session bus without a portal')
    native = screen.env | {'GDK_BACKEND': 'wayland', 'XDG_SESSION_TYPE': 'wayland',
                           'XDG_RUNTIME_DIR': str(runtime), 'WAYLAND_DISPLAY': socket,
                           'DISPLAY': match.group(1), 'DBUS_SESSION_BUS_ADDRESS': bus.group(0)}
    controller(scope, screen, app, key, artifacts, 'wayland', native)
    data = scope.folder / 'desktop-state'
    native_log = read(data / 'core/logs/kubedesk.log')
    assert '"level":"unavailable"' in native_log and '"reason":"portalUnavailable"' in native_log
    assert 'controller_only=true' in native_log and 'client host ready' not in native_log
    peer = until(lambda: device_id(data), 'controller registration ID')
    with sqlite3.connect(f'file:{database}?mode=ro', uri=True) as state:
        assert state.execute('SELECT controller_only FROM devices WHERE id = ?', (peer,)).fetchone() == (1,)
    refused = run(BIN / 'kubedesk', '--data-dir', scope.folder / 'rejected', 'connect',
                  '--server', SERVER, '--duration', '1', peer, env=screen.env,
                  check=False, capture_output=True, text=True)
    assert refused.returncode and 'offline' in refused.stderr.lower(), refused.stderr


def start_wayland_portal(scope, login_env=None, as_user=(), xwayland=False, delayed_consent=False):
    runtime = Path(login_env['XDG_RUNTIME_DIR']) if login_env else scope.folder / 'runtime'
    runtime.mkdir(mode=0o700, exist_ok=True)
    config_home = runtime / 'config'
    portal_config = config_home / 'xdg-desktop-portal-wlr'
    portal_config.mkdir(parents=True)
    config = '[screencast]\nchooser_type=none\noutput_name=HEADLESS-1\n'
    if delayed_consent:
        chooser = runtime / 'screen-chooser'
        chooser.write_text(f'''#!/bin/sh
touch "$XDG_RUNTIME_DIR/screen-chooser.started"
sleep {PORTAL_CONSENT_DELAY}
printf 'HEADLESS-1\\n'
''')
        chooser.chmod(0o755)
        config = f'[screencast]\nchooser_type=simple\nchooser_cmd={chooser}\n'
    (portal_config / 'config').write_text(config)
    sway_config = runtime / 'sway.conf'
    sway_config.write_text(f'''xwayland {'enable' if xwayland else 'disable'}
output HEADLESS-1 mode 1280x1000
default_border none
default_floating_border none
for_window [title="^Input target$"] floating enable, move position 60 620
for_window [title="^Incoming connection$"] floating enable
''')
    env = (login_env or os.environ) | {
        'XDG_RUNTIME_DIR': str(runtime), 'XDG_CONFIG_HOME': str(config_home),
        'XDG_SESSION_TYPE': 'wayland', 'XDG_CURRENT_DESKTOP': 'sway', 'GDK_BACKEND': 'wayland',
        'WLR_BACKENDS': 'headless', 'WLR_HEADLESS_OUTPUTS': '1', 'WLR_RENDERER': 'pixman',
        'WLR_LIBINPUT_NO_DEVICES': '1', 'LIBGL_ALWAYS_SOFTWARE': '1',
    }
    env.pop('DISPLAY', None)
    env.pop('WAYLAND_DISPLAY', None)
    scope.start('sway', *as_user, 'sway', '--config', sway_config, env=env)
    env['WAYLAND_DISPLAY'] = until(lambda: next((path.name for path in runtime.glob('wayland-*')
                                               if path.is_socket()), None), 'sway display socket')
    env['SWAYSOCK'] = str(until(lambda: next(iter(runtime.glob('sway-ipc.*.sock')), None), 'sway IPC'))
    run(*as_user, 'dbus-update-activation-environment', 'WAYLAND_DISPLAY', 'XDG_CURRENT_DESKTOP',
        'XDG_RUNTIME_DIR', 'XDG_CONFIG_HOME', 'XDG_SESSION_TYPE', env=env)
    if not (runtime / 'pipewire-0').is_socket():
        scope.start('pipewire', *as_user, 'pipewire', env=env)
        until(lambda: (runtime / 'pipewire-0').is_socket(), 'PipeWire socket')
        scope.start('wireplumber', *as_user, 'wireplumber', env=env)

    def portal_ready():
        # Let the session bus activate the portal and its sway backend.
        return run(*as_user, 'gdbus', 'call', '--session', '--dest', 'org.freedesktop.portal.Desktop',
                   '--object-path', '/org/freedesktop/portal/desktop', '--method',
                   'org.freedesktop.DBus.Properties.Get', 'org.freedesktop.portal.ScreenCast',
                   'AvailableSourceTypes', env=env, check=False, capture_output=True).returncode == 0

    until(portal_ready, 'ScreenCast interface')
    if xwayland:
        display = runtime / 'xwayland-display'
        # sway gives its commands this compositor's XWayland display.
        run(*as_user, 'swaymsg', 'exec', 'printf "%s" "$DISPLAY" > "$XDG_RUNTIME_DIR/xwayland-display"',
            env=env, capture_output=True)
        env['DISPLAY'] = until(lambda: read(display), 'sway XWayland display')
    return env


def wait_for_delayed_portal_frame(viewer, log, env):
    def received_frame():
        output = read(log)
        assert viewer.poll() is None, output
        return re.search(r'\breceived=[1-9]', output)

    marker = Path(env['XDG_RUNTIME_DIR']) / 'screen-chooser.started'
    until(marker.is_file, 'portal screen chooser')
    started = time.monotonic()
    # The CLI starts printing traffic statistics after the host sends its display list.
    offset = len(read(log))
    until(received_frame, 'decoded frames after delayed portal consent', timeout=45)
    elapsed = time.monotonic() - started
    output = read(log)[offset:]
    assert elapsed >= 20, output
    assert 'session path disconnected' not in output, output
    print(f'Portal delivered frames after {elapsed:.1f}s without a path disconnect.', flush=True)


def portal_host(scope, app, key):
    env = start_wayland_portal(scope, delayed_consent=True)
    pointer = scope.folder / 'wayland-test-pointer'
    run('cc', '-std=c11', '-Wall', '-Wextra', '-Werror', '-o', pointer,
        Path(__file__).with_name('wayland-test-pointer.c'), '-lwayland-client', env=env)
    _, pointer_log = scope.start('wayland-test-pointer', pointer, env=env)
    until(lambda: 'test pointer ready' in read(pointer_log), 'headless Wayland pointer')
    _, portal_calls = scope.start('portal-calls', 'dbus-monitor', '--session',
                                 "type='method_call',interface='org.freedesktop.portal.ScreenCast',member='CreateSession'",
                                 env=env)

    def screenshot():
        return Image.open(io.BytesIO(run('grim', '-o', 'HEADLESS-1', '-', env=env,
                                         capture_output=True).stdout)).convert('RGB')

    def window(matches):
        tree = json.loads(run('swaymsg', '-t', 'get_tree', env=env, capture_output=True).stdout)
        def find(node):
            if matches(node):
                return node
            return next((result for child in node['nodes'] + node['floating_nodes']
                         if (result := find(child))), None)
        return find(tree)

    data = app_data(scope, 'desktop-state')
    prepare_password(scope, data, env)
    _, desktop_log = start_app(scope, app, env, data, key)
    main = until(lambda: window(lambda node: node.get('app_id') == APP_ID), 'Wayland app window')
    peer = until(lambda: device_id(data), 'Wayland host registration')
    native_log = data / 'core/logs/kubedesk.log'
    until(lambda: 'client host ready' in read(native_log), 'Wayland host ready')
    support = json.loads(re.search(r'support=(\{[^\n]*?\})', read(native_log)).group(1))
    assert support == {'backend': 'portal', 'consent': 'eachTime', 'level': 'experimental',
                       'reason': None, 'sessionType': 'wayland', 'viewOnly': True}, support
    scope.start('input-probe', sys.executable, __file__, '--probe', scope.folder / 'probe.jsonl', env=env)
    probe = until(lambda: window(lambda node: node['name'] == 'Input target'), 'test window in sway')['rect']
    snapshot = scope.folder / 'host-frame-wayland.png'
    connection = ['--server', SERVER, '--password', PASSWORD, peer]
    viewer_args = (BIN / 'kubedesk', '--data-dir', scope.folder / 'viewer', 'connect', *connection)
    viewer, viewer_log = scope.start('viewer', *viewer_args, '--snapshot', snapshot, '--duration', '55', env=env)

    def approval_window():
        # GTK's Wayland title bar may keep the application name as the window title.
        return window(lambda node: node.get('app_id') == APP_ID and node['id'] != main['id'])

    approval_node = until(approval_window, 'Wayland first-contact approval')
    approval = approval_node['rect']
    assert 'member=CreateSession' not in read(portal_calls), 'portal opened before app approval'
    time.sleep(5.2)  # First-contact approval is delayed for five seconds.
    _, action_y = image_label(screenshot, 'Reject', top=approval['y'] + 4 * approval['height'] // 5,
                             bottom=approval['y'] + approval['height'], left=approval['x'],
                             right=approval['x'] + approval['width'] // 2)
    action_x = approval['x'] + 3 * approval['width'] // 4
    run('swaymsg', f'seat seat0 cursor set {action_x} {action_y}', env=env, capture_output=True)
    run('swaymsg', 'seat seat0 cursor press button1; seat seat0 cursor release button1',
        env=env, capture_output=True)
    until(lambda: not window(lambda node: node['id'] == approval_node['id']),
          'Wayland app approval accepted')
    until(lambda: 'member=CreateSession' in read(portal_calls), 'portal session after approval')
    wait_for_delayed_portal_frame(viewer, viewer_log, env)
    assert re.search(r'grants=\[View[,\]]', read(native_log)), read(desktop_log)
    assert not re.search(r'grants=\[[^\]]*\bInput\b', read(native_log)), read(native_log)
    current = screenshot()
    current.save(scope.folder / 'host-wayland.png')
    stop(viewer, signal.SIGINT)
    assert viewer.returncode == 0, read(viewer_log)
    with Image.open(snapshot) as captured:
        assert captured.size == current.size, (captured.size, current.size)
        x, y = probe['x'], probe['y']
        for dx, dy in [(20, 22), (320, 45), (160, 148)]:
            for image in (captured, current):
                actual = image.getpixel((x + dx, y + dy))[:3]
                assert max(abs(a - b) for a, b in zip(actual, PROBE_COLOR)) <= 25, (dx, dy, actual)

    again = scope.folder / 'reconnect-wayland.png'
    until(lambda: 'host session ended' in read(native_log), 'first Wayland connection closed')
    time.sleep(2)  # Allow the server to retire the previous connection's registration.
    peer_two, peer_two_log = scope.start('viewer-again', *viewer_args, '--snapshot', again,
                                         '--duration', '25', env=env)
    until(lambda: re.search(r'\breceived=[1-9]', read(peer_two_log)), 'decoded frames after reconnect')
    assert read(portal_calls).count('member=CreateSession') == 1, read(portal_calls)
    stop(peer_two, signal.SIGINT)
    assert peer_two.returncode == 0, read(peer_two_log)


def portal_scenario(app, key, artifacts):
    # Sway must run as an ordinary user with its own session bus.
    user = pwd.getpwnam('desktop-test')
    with tempfile.TemporaryDirectory(prefix='portal-host-') as directory:
        os.chown(directory, user.pw_uid, user.pw_gid)
        result = run('runuser', '-u', user.pw_name, '--', 'dbus-run-session', '--', sys.executable,
                     __file__, '--portal-host', directory, app, key, check=False, timeout=145)
        for name in ('host-wayland.png', 'host-frame-wayland.png', 'reconnect-wayland.png'):
            source = Path(directory) / name
            if source.is_file():
                shutil.copyfile(source, artifacts / name)
        for source, name in [('viewer.log', 'wayland-viewer.log'),
                             ('desktop-state/core/logs/kubedesk.log', 'wayland-host.log')]:
            log = Path(directory) / source
            if log.is_file():
                shutil.copyfile(log, artifacts / name)
    print('PASS wayland-host' if result.returncode == 0 else 'FAIL wayland-host', flush=True)
    return result.returncode == 0


def scenario(job, root, name, artifacts, screen):
    with Scope(root / name) as scope:
        try:
            job(scope)
            print(f'PASS {name}', flush=True)
            return True
        except Exception:
            screen.image().save(artifacts / f'failure-{name}.png')
            print(f'FAIL {name}', file=sys.stderr, flush=True)
            for log in sorted(scope.folder.rglob('*.log')):
                print(f'\n{log.relative_to(scope.folder)}\n{read(log)[-6500:]}', file=sys.stderr)
            traceback.print_exc()
            return False


def main(artifacts, installed=False):
    if 'DBUS_SESSION_BUS_ADDRESS' not in os.environ:
        os.execvp('dbus-run-session', ['dbus-run-session', '--', sys.executable, *sys.argv])
    if installed:
        global APP_ID, APP_NAME
        app = Path('/usr/bin/kubedesk-desktop')
        package_files = run('dpkg-query', '-L', 'kubedesk', text=True, capture_output=True).stdout
        entry, = (Path(line) for line in package_files.splitlines() if line.endswith('.desktop'))
        APP_ID = entry.stem
        APP_NAME = re.search(r'(?m)^Name=(.*)$', read(entry)).group(1)
    else:
        app, = Path('/workspace/apps/desktop/build/linux').glob('*/release/bundle/kubedesk-desktop')
    assert (app.resolve().parent / 'lib/libapp.so').is_file(), 'Flutter release AOT library missing'
    record_ldd(app, artifacts)
    with tempfile.TemporaryDirectory(prefix='desktop-tests-') as directory, Scope(Path(directory)) as lab:
        server_dir = lab.folder / 'server'
        lab.start('server', BIN / 'kubedesk-server', '--data-dir', server_dir, '--http-listen',
                  '127.0.0.1:31119', '--quic-listen', '127.0.0.1:31120', '--public-url', SERVER)
        def health():
            with urllib.request.urlopen(f'{SERVER}/.well-known/kubedesk', timeout=1) as response:
                return response.status == 200
        until(health, 'local server')
        server_info = run(BIN / 'kubedesk-server', '--data-dir', server_dir, 'key', 'show',
                          text=True, capture_output=True).stdout
        key = re.search(r'(?m)^Public key: (\S+)', server_info).group(1)
        x11 = Screen(lab, ':93', '1280x800')
        if installed:
            if not scenario(lambda scope: controller(scope, x11, app, key, artifacts, 1),
                            lab.folder, 'installed-controller', artifacts, x11):
                raise SystemExit(1)
            return
        clip = Screen(lab, ':94', '1280x800')
        scaled = Screen(lab, ':95', '2560x1660', scale=2)
        host = Screen(lab, ':96', '1280x1000')
        results = []
        for index in range(1, 4):
            screen = scaled if index == 3 else x11
            results.append(scenario(lambda scope: controller(scope, screen, app, key, artifacts, index),
                                    lab.folder, f'controller-{index}', artifacts, screen))
            results.append(scenario(lambda scope: controlled(scope, host, clip, app, key, artifacts, index),
                                    lab.folder, f'host-{index}', artifacts, host))
        wayland = Screen(lab, ':97', '1440x1000')
        results.append(scenario(
            lambda scope: wayland_smoke(scope, wayland, app, key, artifacts,
                                        server_dir / 'devices.sqlite3'),
            lab.folder, 'wayland', artifacts, wayland))
        results.append(portal_scenario(app, key, artifacts))
        from service_scenario import exercise
        service_screen = Screen(lab, ':98', '1280x960')
        results.append(scenario(
            lambda scope: exercise(scope, service_screen, app, key, artifacts),
            lab.folder, 'service', artifacts, service_screen))
        if not all(results):
            raise SystemExit(1)


if __name__ == '__main__':
    if len(sys.argv) == 3 and sys.argv[1] == '--probe':
        probe(Path(sys.argv[2]))
    elif len(sys.argv) == 5 and sys.argv[1] == '--portal-host':
        with Scope(Path(sys.argv[2])) as scope:
            try:
                portal_host(scope, Path(sys.argv[3]), sys.argv[4])
            except Exception:
                for log in sorted(scope.folder.rglob('*.log')):
                    print(f'\n{log.relative_to(scope.folder)}\n{read(log)[-6500:]}', file=sys.stderr)
                raise
    else:
        main(Path(sys.argv[1]), '--installed' in sys.argv[2:])
