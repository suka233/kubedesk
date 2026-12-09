#!/usr/bin/env python3
"""Exercise the Linux system service in a container without logind."""

import json
import math
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import struct
import subprocess
import sys
import time
import wave

from PIL import Image

from scenarios import (BIN, PASSWORD, PROBE_COLOR, SERVER, Screen, read, read_events, run,
                       start_wayland_portal, stop, until, wait_for_delayed_portal_frame)

SOCKET = '/run/kubedesk/panel.sock'
STATE = Path('/var/lib/kubedesk')
APPROVAL = '^Remote connection request$'


def _panel(commands):
    with socket.socket(socket.AF_UNIX) as client:
        client.settimeout(3)
        client.connect(SOCKET)
        with client.makefile('rb') as stream:
            def send(message):
                body = json.dumps(message).encode()
                client.sendall(struct.pack('!I', len(body)) + body)

            def receive():
                size = stream.read(4)
                if len(size) != 4:
                    raise ConnectionError('Panel closed the connection')
                return json.loads(stream.read(struct.unpack('!I', size)[0]))

            send({'Hello': {'version': 1, 'fraud_warnings_supported': True}})
            snapshot = receive()['State']
            replies = []
            for call_id, command in enumerate(commands, 1):
                send({'Call': {'id': call_id, 'command': command}})
                while True:
                    reply = receive().get('Reply')
                    if reply and reply['id'] == call_id:
                        replies.append(reply['result'])
                        break
            return {'snapshot': snapshot, 'replies': replies}


def _as_user(user):
    return ['setpriv', '--reuid', user, '--regid', user, '--init-groups']


def _user_panel(user, commands=(), *, refused=False):
    result = run(*_as_user(user), sys.executable, __file__, '--panel',
                 input=json.dumps(commands), text=True, capture_output=True, check=False)
    if refused:
        assert result.returncode == 3, result.stderr
        return
    assert result.returncode == 0, result.stderr
    return json.loads(result.stdout)


def _write_seat(path, value):
    temp = path.with_suffix('.tmp')
    temp.write_text(json.dumps(value))
    temp.replace(path)


def _helper_pids(service):
    children = set()
    for task in Path(f'/proc/{service.pid}/task').glob('*'):
        children.update(read(task / 'children').split())
    return [int(pid) for pid in children if
            b'\0helper\0--fd\0' in _proc_args(pid)]


def _proc_args(pid):
    try:
        return Path(f'/proc/{pid}/cmdline').read_bytes()
    except FileNotFoundError:
        return b''


def _status_ids(pid, field):
    status = read(Path(f'/proc/{pid}/status'))
    return next((list(map(int, line.split()[1:])) for line in status.splitlines()
                 if line.startswith(field + ':')), None)


def _wait_helper(service, uid, gid, supplementary, previous=None):
    def ready():
        assert service.poll() is None, 'Root service stopped'
        for pid in _helper_pids(service):
            if pid != previous and _status_ids(pid, 'Uid') == [uid] * 4:
                assert _status_ids(pid, 'Gid') == [gid] * 4
                assert supplementary in _status_ids(pid, 'Groups')
                return pid
        return None

    helper = until(ready, f'helper under uid {uid}')
    if previous:
        until(lambda: not Path(f'/proc/{previous}').exists(), 'previous helper gone')
    return helper


def _target(scope, screen, name):
    ledger = scope.folder / f'input-{name}.jsonl'
    scope.start(f'input-{name}', sys.executable, Path(__file__).with_name('scenarios.py'),
                '--probe', ledger, env=screen.env)
    probe = until(lambda: screen.command('xdotool', 'search', '--onlyvisible',
                  '--name', '^Input target$').stdout.splitlines(), 'input target window')[0].decode()
    geometry = screen.geometry(probe)
    return ledger, geometry['X'], geometry['Y']


def _remote(scope, screen, target, peer, viewer_dir, evidence, name, *, approve=False):
    ledger, x, y = target
    expected = f'Service input {name}'
    snapshot = evidence / f'{name}-frame.png'
    snapshot.unlink(missing_ok=True)
    previous_events = len(read_events(ledger))
    process, log = scope.start(name, BIN / 'kubedesk', '--data-dir', viewer_dir,
        'connect', '--server', SERVER, '--password', PASSWORD, peer, '--duration', '5',
        '--test-tap', str(x + 180), str(y + 105), '--test-text', expected, '--snapshot', snapshot)
    if approve:
        window = until(lambda: screen.command('xdotool', 'search', '--onlyvisible', '--name',
                      APPROVAL).stdout.splitlines(), 'background approval').pop().decode()
        screen.image().save(evidence / 'approval.png')
        bounds = screen.geometry(window)
        time.sleep(5.2)
        screen.click((bounds['X'] + 3 * bounds['Width'] // 4, bounds['Y'] + bounds['Height'] - 18))
    deadline = time.monotonic() + 25
    while process.poll() is None:
        assert time.monotonic() < deadline, read(log)
        if not approve:
            assert screen.command('xdotool', 'search', '--onlyvisible', '--name',
                                  APPROVAL).returncode != 0, 'Unexpected approval window'
        time.sleep(0.15)
    assert process.returncode == 0, read(log)
    events = read_events(ledger)[previous_events:]
    assert any(expected in event.get('text', '') for event in events), events
    assert any(event.get('clicked') for event in events), events
    with Image.open(snapshot) as captured:
        assert captured.size == screen.image().size, captured.size
        for point in [(x + 20, y + 22), (x + 320, y + 45), (x + 160, y + 148)]:
            actual = captured.getpixel(point)[:3]
            assert max(abs(a - b) for a, b in zip(actual, PROBE_COLOR)) <= 25, (point, actual)
    screen.image().save(evidence / f'{name}-screen.png')


def _deny(scope, screen, peer, viewer_dir, password, name, reason):
    process, log = scope.start(name, BIN / 'kubedesk', '--data-dir', viewer_dir,
        'connect', '--server', SERVER, '--password', password, peer, '--duration', '3')
    assert process.wait(timeout=15) != 0, read(log)
    assert reason in read(log), read(log)
    assert screen.command('xdotool', 'search', '--onlyvisible', '--name', APPROVAL).returncode != 0


def _set_mode(mode):
    return {'kind': 'ApprovalMode', 'mode': mode}


def _clipboard(scope, host_env, viewer_screen, peer, viewer_dir, display, as_user=(), delayed_consent=False):
    process, log = scope.start(f'{display}-clipboard', BIN / 'kubedesk', '--data-dir', viewer_dir,
        'connect', '--server', SERVER, '--password', PASSWORD, peer, '--duration', '55' if delayed_consent else '30',
        '--snapshot', scope.folder / f'{display}-clipboard.png', '--test-clipboard', env=viewer_screen.env)
    if delayed_consent:
        wait_for_delayed_portal_frame(process, log, host_env)

    def clipboard_ready():
        output = read(log)
        assert process.poll() is None, output
        return 'Clipboard synchronization enabled' in output and re.search(r'\breceived=[1-9]', output)

    until(clipboard_ready, 'service clipboard channel and decoded frames')
    outgoing = f'example viewer to {display} service'
    viewer_screen.offer(scope, f'{display}-viewer-clipboard', outgoing)
    def host_text():
        reply = run(*as_user, 'xclip', '-selection', 'clipboard', '-out', env=host_env,
                    check=False, capture_output=True, text=True, timeout=2)
        return reply.stdout
    until(lambda: host_text() == outgoing, 'clipboard reached the login helper')
    incoming = f'example {display} service to viewer'
    offer, _ = scope.start(f'{display}-helper-clipboard', *as_user, 'xclip', '-selection', 'clipboard',
                           '-in', '-quiet', env=host_env, stdin=subprocess.PIPE)
    offer.stdin.write(incoming.encode())
    offer.stdin.close()
    until(lambda: viewer_screen.clipboard() == incoming, 'clipboard returned from the login helper')
    stop(process, signal.SIGINT)
    stop(offer)
    assert process.returncode == 0, read(log)
    print(f'PASS {display} clipboard synchronized in both directions through the login helper.', flush=True)


def _audio(scope, user, env, peer, viewer_dir, helper):
    prefix = _as_user(user)
    runtime = Path(env['XDG_RUNTIME_DIR'])
    scope.start('service-pipewire', *prefix, 'pipewire', env=env)
    until((runtime / 'pipewire-0').is_socket, 'user PipeWire socket')
    scope.start('service-wireplumber', *prefix, 'wireplumber', env=env)
    sink = 'example-output'
    run(*prefix, 'pw-cli', 'create-node', 'adapter',
        f'{{ factory.name=support.null-audio-sink node.name={sink} object.linger=true '
        'media.class=Audio/Sink audio.position=[ FL FR ] }', env=env, capture_output=True)

    def properties():
        reply = run(*prefix, 'pw-dump', env=env, check=False, capture_output=True)
        if reply.returncode:
            return {}
        return {entry['id']: entry.get('info', {}).get('props', {})
                for entry in json.loads(reply.stdout)}

    sink_id = until(lambda: next((node for node, props in properties().items()
                                 if props.get('node.name') == sink), None), 'test audio sink')
    until(lambda: run(*prefix, 'wpctl', 'set-default', str(sink_id), env=env,
                      check=False, capture_output=True).returncode == 0, 'default test audio sink')
    tone = runtime / 'tone.wav'
    with wave.open(str(tone), 'wb') as audio:
        audio.setparams((2, 2, 48_000, 0, 'NONE', 'not compressed'))
        second = b''.join(struct.pack('<hh', int(6000 * math.sin(2 * math.pi * 440 * n / 48_000)),
                                     int(3000 * math.sin(2 * math.pi * 660 * n / 48_000)))
                          for n in range(48_000))
        audio.writeframes(second * 12)
    _, tone_log = scope.start('service-tone', *prefix, 'pw-cat', '--playback',
                              f'--target={sink_id}', tone, env=env)
    recording, log = scope.start('service-audio', BIN / 'kubedesk', '--data-dir', viewer_dir,
        'record', '--server', SERVER, '--password', PASSWORD, peer, '--audio', '--duration', '7',
        scope.folder / 'service-audio.webm')

    def monitor():
        assert recording.poll() is None, read(log)
        objects = properties()
        for props in objects.values():
            if props.get('media.name') != 'Desktop audio':
                continue
            client = objects.get(int(props.get('client.id', -1)), {})
            if str(client.get('pipewire.sec.pid')) == str(helper):
                return props
        return None

    props = until(monitor, 'PipeWire monitor in the login helper', 15)
    assert props['stream.capture.sink'] in (True, 'true'), props
    assert recording.wait(timeout=20) == 0, read(log)
    assert 'Saved recording' in read(log), read(log)
    assert 'error:' not in read(tone_log), read(tone_log)
    assert any(b'A_OPUS' in path.read_bytes() for path in scope.folder.glob('service-audio*.webm'))
    print('PASS the user helper captured the default PipeWire output when recording audio.', flush=True)


def _password(password):
    return {'kind': 'SetPassword', 'password': password}


def _fixture_user(name, uid, extra_group):
    run('useradd', '--create-home', '--uid', str(uid), '--user-group',
        '--groups', extra_group, name)
    return int(run('id', '-g', name, text=True, capture_output=True).stdout)


def _user_bus(scope, user, uid):
    runtime = Path('/run/user') / str(uid)
    run('install', '-d', '-m', '0700', '-o', user, '-g', user, runtime)
    address = f'unix:path={runtime}/bus'
    env = os.environ | {'HOME': f'/home/{user}', 'USER': user, 'XDG_RUNTIME_DIR': str(runtime)}
    scope.start(f'bus-{user}', *_as_user(user), 'dbus-daemon', '--session',
                '--nofork', '--nopidfile', f'--address={address}', env=env)
    until((runtime / 'bus').is_socket, f'{user} session bus')
    return runtime, address


def exercise(scope, screen, app, key, artifacts):
    evidence = artifacts / 'service'
    evidence.mkdir(exist_ok=True)
    try:
        _exercise(scope, screen, app, key, evidence)
    finally:
        for file in scope.folder.glob('*.log'):
            shutil.copyfile(file, evidence / file.name)
        for file in scope.folder.glob('input-*.jsonl'):
            shutil.copyfile(file, evidence / file.name)
        for file in scope.folder.glob('*-clipboard.png'):
            shutil.copyfile(file, evidence / file.name)
        for file in scope.folder.glob('service-audio*.webm'):
            shutil.copyfile(file, evidence / file.name)
        native_log = Path('/home/desktop-user/client/core/logs/kubedesk.log')
        if native_log.is_file():
            shutil.copyfile(native_log, evidence / 'panel-native.log')


def _exercise(scope, screen, app, key, evidence):
    user, admin = 'desktop-user', 'desktop-admin'
    user_uid, admin_uid = 1101, 1102
    run('groupadd', '--force', 'sudo')
    run('groupadd', 'desktop-extra')
    extra_gid = int(run('getent', 'group', 'desktop-extra', text=True, capture_output=True)
                    .stdout.split(':')[2])
    user_gid = _fixture_user(user, user_uid, 'desktop-extra')
    admin_gid = _fixture_user(admin, admin_uid, 'sudo,desktop-extra')
    runtime, bus = _user_bus(scope, user, user_uid)
    _user_bus(scope, admin, admin_uid)
    refused = run(*_as_user(user), BIN / 'kubedesk-agent', 'service', check=False,
                  text=True, capture_output=True)
    assert refused.returncode != 0 and 'requires root' in refused.stderr
    refused = run(*_as_user(user), BIN / 'kubedesk-agent', 'helper', '--fd', '0', '--drm',
                  check=False, text=True, capture_output=True)
    assert refused.returncode != 0 and 'DRM helper requires root' in refused.stderr

    second = Screen(scope, ':99', '1120x740')
    first_target = _target(scope, screen, 'first')
    second_target = _target(scope, second, 'second')
    seat = scope.folder / 'seat.json'
    first = {'id': 'first', 'uid': user_uid, 'name': user, 'display': screen.env['DISPLAY']}
    next_seat = {'id': 'second', 'uid': admin_uid, 'name': admin, 'display': second.env['DISPLAY']}
    _write_seat(seat, first)
    STATE.mkdir(mode=0o700)
    (STATE / 'agent.toml').write_text(f'server = "{SERVER}"\n')
    service_env = os.environ | {'KD_TEST_SEAT_FILE': str(seat)}
    service, _ = scope.start('agent', BIN / 'kubedesk-agent', 'service', env=service_env)
    helper = _wait_helper(service, user_uid, user_gid, extra_gid)
    assert _status_ids(service.pid, 'Uid') == [0] * 4
    assert STATE.stat().st_mode & 0o777 == 0o700
    assert (STATE / 'identity.key').stat().st_uid == 0

    def online():
        state = _panel(())['snapshot']
        return state if state['status'] == 'online' and not state.get('desktop_unavailable') else None

    peer = until(online, 'service registered and attached')['device_id']
    enabled = _panel([_password(PASSWORD), _set_mode('alwaysConfirm')])
    assert all('Ok' in reply for reply in enabled['replies']), enabled
    drm_capture = {'kind': 'DrmCapture', 'enabled': True}
    ordinary = _user_panel(user, [_password('example-change-password'), _set_mode('passwordDirect'), drm_capture])
    assert ordinary['snapshot']['settings_read_only'] is True
    assert ordinary['snapshot']['has_fixed_password'] is True
    assert ordinary['snapshot']['drm_capture'] is False
    assert all(reply['Err']['code'] == 'permission_denied' for reply in ordinary['replies']), ordinary
    _user_panel(admin, refused=True)
    print(f'PASS root service and helper under uid {user_uid}. Ordinary panel is read-only.', flush=True)

    viewer = scope.folder / 'viewer'
    _remote(scope, screen, first_target, peer, viewer, evidence, 'confirmed', approve=True)
    assert 'User' in read(scope.folder / 'agent.log')
    assert 'Ok' in _panel([_set_mode('fixedPasswordDirect')])['replies'][0]
    _remote(scope, screen, first_target, peer, viewer, evidence, 'unattended')
    assert 'Automatic' in read(scope.folder / 'agent.log')
    _clipboard(scope, screen.env, second, peer, viewer, 'X11')
    login_env = os.environ | {'HOME': f'/home/{user}', 'USER': user, 'XDG_RUNTIME_DIR': str(runtime),
                              'DBUS_SESSION_BUS_ADDRESS': bus}
    _audio(scope, user, login_env, peer, viewer, helper)
    print('PASS unattended fixed password captured video and injected input without a prompt.', flush=True)

    # GTK can activate the portal on this bus as soon as the X11 panel starts.
    wayland = start_wayland_portal(scope, login_env, _as_user(user), xwayland=True, delayed_consent=True)

    # The regular user's Flutter application uses this same service instead of hosting again.
    data = Path('/home/desktop-user/client')
    app_env = screen.env | {'KD_DATA_DIR': str(data), 'KD_SERVER': SERVER, 'KD_SERVER_KEY': key,
                            'HOME': str(data.parent), 'USER': user, 'XDG_RUNTIME_DIR': str(runtime),
                            'DBUS_SESSION_BUS_ADDRESS': bus}
    desktop, desktop_log = scope.start('panel-app', *_as_user(user), app, env=app_env)
    until(screen.apps, 'Flutter service panel window')
    native = data / 'core/logs/kubedesk.log'
    until(lambda: 'local service control panel connected' in read(native), 'Flutter attached to service')
    assert 'client host ready' not in read(native), read(desktop_log)
    screen.image().save(evidence / 'panel.png')
    stop(desktop)

    _write_seat(seat, first | {'locked': True})
    helper = _wait_helper(service, user_uid, user_gid, extra_gid, helper)
    until(online, 'locked X11 helper')
    _remote(scope, screen, first_target, peer, viewer, evidence, 'locked-unattended')
    assert 'Ok' in _panel([_set_mode('passwordDirect')])['replies'][0]
    otp = _panel(())['snapshot']['one_time_password']
    confirmation = 'linux_desktop_confirmation_unavailable'
    _deny(scope, screen, peer, viewer, otp, 'locked-otp-denied', confirmation)
    assert 'Ok' in _panel([_set_mode('alwaysConfirm')])['replies'][0]
    _deny(scope, screen, peer, viewer, PASSWORD, 'locked-confirm-denied', confirmation)

    assert 'Ok' in _panel([_set_mode('fixedPasswordDirect')])['replies'][0]
    old_session, old_log = scope.start('before-switch', BIN / 'kubedesk', '--data-dir', viewer,
        'connect', '--server', SERVER, '--password', PASSWORD, peer, '--duration', '30')
    until(lambda: _panel(())['snapshot']['sessions'], 'active session before switching')
    _write_seat(seat, next_seat)
    helper = _wait_helper(service, admin_uid, admin_gid, extra_gid, helper)
    assert old_session.wait(timeout=12) != 0, read(old_log)
    until(online, 'second X11 helper')
    _user_panel(user, refused=True)
    changed = _user_panel(admin, [_set_mode('fixedPasswordDirect'), _password(PASSWORD)])
    assert changed['snapshot']['settings_read_only'] is False
    assert all('Ok' in reply for reply in changed['replies']), changed
    _remote(scope, second, second_target, peer, viewer, evidence, 'switched')
    os.kill(helper, signal.SIGKILL)
    helper = _wait_helper(service, admin_uid, admin_gid, extra_gid, helper)
    until(online, 'restarted helper')
    _remote(scope, second, second_target, peer, viewer, evidence, 'recovered')
    print(f'PASS switched to uid {admin_uid} and replaced a crashed helper.', flush=True)

    _write_seat(seat, next_seat | {'greeter': True})
    helper = _wait_helper(service, admin_uid, admin_gid, extra_gid, helper)
    until(online, 'X11 greeter helper')
    _remote(scope, second, second_target, peer, viewer, evidence, 'x11-greeter')

    _write_seat(seat, next_seat | {'greeter': True, 'wayland': True})
    def disabled():
        state = _panel(())['snapshot']
        return state if 'Wayland sign-in' in state.get('desktop_unavailable', '') else None

    state = until(disabled, 'Wayland greeter status')
    assert state['status'] == 'online' and state['device_id'] == peer
    until(lambda: not _helper_pids(service), 'no helper for Wayland greeter')
    _deny(scope, second, peer, viewer, PASSWORD, 'greeter-unavailable', 'linux_wayland_sign_in')
    print('PASS disabled DRM left the Wayland greeter unavailable.', flush=True)

    assert 'Ok' in _panel([drm_capture])['replies'][0]
    root_helper = _wait_helper(service, 0, 0, 0)
    assert b'\0--drm\0' in _proc_args(root_helper)
    assert _panel(())['snapshot']['drm_capture'] is True
    assert 'drm_capture = true' in (STATE / 'agent.toml').read_text()

    if not Path('/dev/dri').exists():
        _write_seat(seat, next_seat | {'wayland': True, 'display': 'wayland-test'})
        portal = _wait_helper(service, admin_uid, admin_gid, extra_gid, root_helper)
        until(online, 'unlocked Wayland helper')
        process, log = scope.start('portal-fallback', BIN / 'kubedesk', '--data-dir', viewer,
            'connect', '--server', SERVER, '--password', PASSWORD, peer, '--duration', '30')
        assert process.wait(timeout=35) != 0, read(log)
        agent_log = read(scope.folder / 'agent.log')
        assert 'desktop portal could not open; trying DRM helper' in agent_log, agent_log
        assert 'DRM capture: /dev/dri' in agent_log, agent_log
        _wait_helper(service, admin_uid, admin_gid, extra_gid, portal)
        print('PASS an approved portal request tried DRM, reported the missing device, and restored the user helper.', flush=True)

    _write_seat(seat, next_seat | {'greeter': True, 'wayland': True})
    assert 'Ok' in _panel([drm_capture | {'enabled': False}])['replies'][0]
    until(disabled, 'Wayland greeter after disabling DRM')
    until(lambda: not _helper_pids(service), 'DRM helper retired')
    assert _panel(())['snapshot']['drm_capture'] is False
    print('PASS the administrator setting started and retired the root DRM helper.', flush=True)

    _write_seat(seat, next_seat | {'tty': True})
    until(lambda: 'no supported graphical desktop' in
          _panel(())['snapshot'].get('desktop_unavailable', ''), 'text console')
    _deny(scope, second, peer, viewer, PASSWORD, 'tty-unavailable', 'linux_text_console')
    _write_seat(seat, None)
    until(lambda: 'No active local session' in
          _panel(())['snapshot'].get('desktop_unavailable', ''), 'no active graphical session')
    _deny(scope, second, peer, viewer, PASSWORD, 'session-unavailable', 'linux_no_graphical_session')
    print('PASS unavailable desktops returned their distinct CLI error codes.', flush=True)

    _write_seat(seat, first | {'wayland': True, 'display': wayland['WAYLAND_DISPLAY'],
                               'xwayland_display': wayland['DISPLAY']})
    assert 'Ok' in _panel([drm_capture])['replies'][0]
    helper = _wait_helper(service, user_uid, user_gid, extra_gid)
    until(online, 'Wayland and XWayland helper')
    scope.start('xwayland-service-probe', *_as_user(user), sys.executable,
                Path(__file__).with_name('scenarios.py'), '--probe',
                runtime / 'service-probe.jsonl', env=wayland | {'GDK_BACKEND': 'x11'})
    until(lambda: run(*_as_user(user), 'xdotool', 'search', '--onlyvisible', '--name', '^Input target$',
                      env=wayland, check=False, capture_output=True).returncode == 0, 'XWayland test window')
    agent_log = scope.folder / 'agent.log'
    before = len(read(agent_log))
    _clipboard(scope, wayland, second, peer, viewer, 'XWayland', _as_user(user), delayed_consent=True)
    assert _helper_pids(service) == [helper], read(agent_log)[before:]
    assert 'desktop portal could not open; trying DRM helper' not in read(agent_log)[before:]
    print('PASS delayed portal consent kept the original service helper and delivered frames.', flush=True)

    stop(service)
    assert service.returncode == 0 and not Path(SOCKET).exists()


if __name__ == '__main__' and sys.argv[1:] == ['--panel']:
    try:
        print(json.dumps(_panel(json.load(sys.stdin))))
    except OSError:
        raise SystemExit(3)
