#!/usr/bin/env python3
"""Sign every executable and nested bundle with stable certificate requirements."""
import os
import pathlib
import plistlib
import runpy
import subprocess
import sys
import tempfile

if len(sys.argv) != 2 or not (pathlib.Path(sys.argv[1]) / 'Contents/Info.plist').is_file():
    raise SystemExit('Usage: tools/macos/sign-dev.sh <app bundle>')
app = pathlib.Path(sys.argv[1]).resolve()
cert, key = os.environ['KD_DEVSIGN_CERT'], os.environ['KD_DEVSIGN_KEY']
audit = runpy.run_path(str(pathlib.Path(__file__).with_name('audit-bundle.py')))
audit['audit'](app)
with (app / 'Contents/Info.plist').open('rb') as file:
    identifier = plistlib.load(file)['CFBundleIdentifier']
fingerprint = subprocess.check_output(['openssl', 'x509', '-in', cert, '-noout', '-fingerprint', '-sha1'], text=True).strip().split('=')[1].replace(':', '')
with tempfile.TemporaryDirectory(prefix='app-sign-') as temp:
    temp = pathlib.Path(temp)
    args = ['rcodesign', 'sign', '--pem-source', cert, '--pem-source', key, '--timestamp-url', 'none', '--code-signature-flags', 'runtime']
    scopes = {'': identifier}
    for bundle in app.rglob('*'):
        if bundle.is_symlink() or bundle.suffix not in ['.app', '.framework']:
            continue
        info = bundle / ('Contents/Info.plist' if bundle.suffix == '.app' else 'Resources/Info.plist')
        if info.is_file():
            with info.open('rb') as file:
                scopes[str(bundle.relative_to(app))] = plistlib.load(file)['CFBundleIdentifier']
    for binary in audit['binaries'](app):
        relative = str(binary.relative_to(app))
        owner = max((scope for scope in scopes if not scope or relative.startswith(scope + '/')), key=len)
        binary_id = scopes[owner]
        if binary.name == 'kubedesk':
            binary_id = identifier + '.cli'
        elif binary.suffix == '.dylib':
            binary_id = identifier + '.' + binary.stem.removeprefix('lib').replace('_', '-')
        scopes[relative] = binary_id
    for index, (scope, binary_id) in enumerate(scopes.items()):
        requirement = temp / str(index)
        subprocess.run(['csreq', '-r', f'=identifier "{binary_id}" and certificate leaf = H"{fingerprint}"', '-b', str(requirement)], check=True)
        prefix = scope + ':' if scope else ''
        args += ['--binary-identifier', prefix + binary_id, '--code-requirements-file', prefix + str(requirement), '--code-signature-flags', prefix + 'runtime']
    entitlements = subprocess.run(['codesign', '-d', '--entitlements', ':-', str(app)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    values = plistlib.loads(entitlements.stdout) if entitlements.stdout.strip() else {}
    # Self-signed certificates have no Apple Team ID. Keep this exception on the
    # development UI only; the statically linked host needs no exception.
    values['com.apple.security.cs.disable-library-validation'] = True
    values.pop('com.apple.security.get-task-allow', None)
    path = temp / 'entitlements.plist'
    path.write_bytes(plistlib.dumps(values))
    args += ['--entitlements-xml-file', str(path)]
    agent_entitlements = temp / 'agent-entitlements.plist'
    agent_entitlements.write_bytes(plistlib.dumps({
        'com.apple.security.device.audio-input': True,
        'com.apple.security.device.camera': True,
    }))
    for scope in scopes:
        relative = pathlib.Path(scope)
        if 'LoginItems' in relative.parts and (relative.suffix == '.app' or relative.name == 'kubedesk-agent'):
            args += ['--entitlements-xml-file', scope + ':' + str(agent_entitlements)]
    subprocess.run([*args, str(app)], check=True)
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
subprocess.run(['codesign', '-dvvv', str(app)], check=True)
subprocess.run(['codesign', '-dr', '-', str(app)], check=True)
