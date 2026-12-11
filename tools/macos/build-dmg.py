#!/usr/bin/env python3
"""Build a signed macOS app, an Applications-link DMG and an update ZIP."""
import os
import pathlib
import plistlib
import subprocess
import sys
import tempfile
import tomllib

root = pathlib.Path(__file__).resolve().parents[2]
architectures = os.environ.get('ARCHS', 'arm64 x86_64').split()
if not architectures or len(set(architectures)) != len(architectures) or set(architectures) - {'arm64', 'x86_64'}:
    raise SystemExit('Set ARCHS to arm64, x86_64, or "arm64 x86_64"')
brand_path = pathlib.Path(os.environ.get('KD_BRAND_FILE', root / 'config/brand.example.toml')).resolve()
brand = tomllib.loads(brand_path.read_text())
version = tomllib.loads((root / 'Cargo.toml').read_text())['workspace']['package']['version']
product, identifier = brand['product_name'], brand['application_id']
if not product or any(c in product for c in '\n\r/\\:$#"') or not all(c.isascii() and (c.isalnum() or c in '._-') for c in identifier):
    raise SystemExit('Invalid package identity')
release = bool(os.environ.get('KD_RELEASE_IDENTITY') or os.environ.get('KD_NOTARY_PROFILE'))
signing_settings = (['KD_RELEASE_IDENTITY', 'KD_NOTARY_PROFILE'] if release
                    else ['KD_DEVSIGN_CERT', 'KD_DEVSIGN_KEY'])
for name in signing_settings:
    if not os.environ.get(name):
        raise SystemExit(f'Set {name} before packaging the app')
target = root / os.environ.get('CARGO_TARGET_DIR', 'target')
environment = dict(os.environ, KD_BRAND_FILE=str(brand_path), CARGO_TARGET_DIR=str(target),
                   FLUTTER_XCODE_ARCHS=' '.join(architectures), FLUTTER_XCODE_ONLY_ACTIVE_ARCH='NO')
generated = root / 'apps/desktop/macos/Runner/Configs/Brand.generated.xcconfig'
try:
    generated.write_text(f'PRODUCT_NAME = {product}\nPRODUCT_BUNDLE_IDENTIFIER = {identifier}\n')
    subprocess.run(['flutter', 'build', 'macos', '--release', '--build-name', version,
                    '--dart-define', f'KD_PRODUCT_NAME={product}', '--dart-define', f'KD_APPLICATION_ID={identifier}',
                    '--dart-define', f'KD_VERSION={version}'], cwd=root / 'apps/desktop', env=environment, check=True)
finally:
    generated.unlink(missing_ok=True)
app = root / 'apps/desktop/build/macos/Build/Products/Release' / (product + '.app')
with (app / 'Contents/Info.plist').open('rb') as file:
    actual = plistlib.load(file)
if actual['CFBundleIdentifier'] != identifier or actual['CFBundleShortVersionString'] != version:
    raise SystemExit('Built bundle identity does not match the brand/version')
engine = app / 'Contents/Frameworks/FlutterMacOS.framework/Versions/A/FlutterMacOS'
engine_load_commands = subprocess.check_output(['otool', '-arch', 'all', '-l', str(engine)], text=True)
host_rpath = '/usr/local/lib/.'
if any(line.strip().startswith(f'path {host_rpath} (offset ') for line in engine_load_commands.splitlines()):
    subprocess.run(['install_name_tool', '-delete_rpath', host_rpath, str(engine)], check=True)
subprocess.run([sys.executable, str(root / 'tools/macos/audit-bundle.py'), str(app), '--archs', *architectures], check=True)
signer = 'sign-release.sh' if release else 'sign-dev.sh'
subprocess.run([str(root / 'tools/macos' / signer), str(app)], env=environment, check=True)
output = target / 'macos'
output.mkdir(parents=True, exist_ok=True)
suffix = f'-{architectures[0]}' if len(architectures) == 1 else ''
image = output / f'{product}-{version}{suffix}.dmg'
archive = output / f'{product}-{version}{suffix}-app.zip'
with tempfile.TemporaryDirectory(prefix='app-dmg-', dir=output) as staging:
    staging = pathlib.Path(staging)
    subprocess.run(['ditto', str(app), str(staging / app.name)], check=True)
    (staging / 'Applications').symlink_to('/Applications')
    subprocess.run(['hdiutil', 'create', '-ov', '-format', 'UDZO', '-volname', product,
                    '-srcfolder', str(staging), str(image)], check=True)
    zipped = staging / archive.name
    subprocess.run(['ditto', '-c', '-k', '--keepParent', str(app), str(zipped)], check=True)
    zipped.replace(archive)
for package in (image, archive):
    print(package.relative_to(root) if package.is_relative_to(root) else package)
