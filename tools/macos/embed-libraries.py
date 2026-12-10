#!/usr/bin/env python3
"""Embed statically linked Rust libraries, CLI and the independently identified host."""
import os
import pathlib
import plistlib
import shutil
import subprocess
import sys

root, target, profile, output, *architectures = sys.argv[1:]
output = pathlib.Path(output)
target = pathlib.Path(target)
app = output.parent.parent
contents = app / 'Contents'
identifier = os.environ['PRODUCT_BUNDLE_IDENTIFIER']
product = os.environ['PRODUCT_NAME']
version = os.environ.get('FLUTTER_BUILD_NAME', '0.1.1')

def embed(name, destination):
    inputs = [target / {'arm64': 'aarch64-apple-darwin', 'x86_64': 'x86_64-apple-darwin'}[arch]
              / profile / name for arch in architectures]
    destination.parent.mkdir(parents=True, exist_ok=True)
    if len(inputs) == 1:
        shutil.copy2(inputs[0], destination)
    else:
        subprocess.run(['lipo', '-create', *map(str, inputs), '-output', str(destination)], check=True)
    if name.endswith('.dylib'):
        subprocess.run(['install_name_tool', '-id', '@rpath/' + name, str(destination)], check=True)
    subprocess.run(['codesign', '--force', '--sign', '-', str(destination)], check=True)

for name in ['libkd_flutter.dylib', 'libkd_sdk.dylib']:
    embed(name, output / name)
embed('kubedesk', contents / 'Helpers/kubedesk')
helper = contents / 'Library/LoginItems' / f'{product} Agent.app'
embed('kubedesk-agent', helper / 'Contents/MacOS/kubedesk-agent')
with (helper / 'Contents/Info.plist').open('wb') as file:
    plistlib.dump({
        'CFBundleIdentifier': identifier + '.agent',
        'CFBundleName': product + ' Agent',
        'CFBundleDisplayName': product + ' Agent',
        'CFBundleExecutable': 'kubedesk-agent',
        'CFBundleIconFile': 'AppIcon',
        'CFBundlePackageType': 'APPL',
        'CFBundleShortVersionString': version,
        'CFBundleVersion': os.environ.get('FLUTTER_BUILD_NUMBER', '2'),
        'LSMinimumSystemVersion': os.environ.get('MACOSX_DEPLOYMENT_TARGET', '13.0'),
        'LSUIElement': True,
        'NSMicrophoneUsageDescription': 'The microphone is used during voice calls you start or answer.',
        'NSCameraUsageDescription': 'Your camera is shared when you allow a remote camera view.',
        'NSCameraUseContinuityCameraDeviceType': True,
        'NSHighResolutionCapable': True,
    }, file)
# System Settings and the permission guide show the agent by its own bundle icon.
(helper / 'Contents/Resources').mkdir(parents=True, exist_ok=True)
shutil.copy2(contents / 'Resources/AppIcon.icns', helper / 'Contents/Resources/AppIcon.icns')
licenses = contents / 'Resources/licenses'
licenses.mkdir(parents=True, exist_ok=True)
for name, codec in [('dav1d', 'DAV1D'), ('libvpx', 'VPX'), ('opus', 'OPUS')]:
    path = os.environ.get(f'KD_{codec}_LICENSE')
    if path and pathlib.Path(path).is_file():
        shutil.copy2(path, licenses / (name + '.txt'))
for pattern in ['libvpx*.dylib', 'libdav1d*.dylib']:
    for stale in output.glob(pattern):
        stale.unlink()
subprocess.run([sys.executable, str(pathlib.Path(root) / 'tools/macos/audit-bundle.py'), str(app)], check=True)
