#!/usr/bin/env python3
"""Build a branded, signed macOS app and an Applications-link DMG."""
import os
import json
import pathlib
import plistlib
import shutil
import subprocess
import tempfile
import tomllib

root = pathlib.Path(__file__).resolve().parents[2]
brand_path = pathlib.Path(os.environ.get('KD_BRAND_FILE', root / 'config/brand.example.toml')).resolve()
brand = tomllib.loads(brand_path.read_text())
version = tomllib.loads((root / 'Cargo.toml').read_text())['workspace']['package']['version']
product, identifier = brand['product_name'], brand['application_id']
if not product or any(c in product for c in '\n\r/\\:$#"') or not all(c.isascii() and (c.isalnum() or c in '._-') for c in identifier):
    raise SystemExit('Invalid package identity')
for name in ['KD_DEVSIGN_CERT', 'KD_DEVSIGN_KEY']:
    if not os.environ.get(name):
        raise SystemExit(f'Set {name} to the stable development signing material')
environment = dict(os.environ, KD_BRAND_FILE=str(brand_path), KD_VPX_STATIC='1', KD_DAV1D_STATIC='1')
environment.update(json.loads(subprocess.check_output(['python3', str(root / 'tools/macos/static-codecs.py')], env=environment, text=True)))
generated = root / 'apps/desktop/macos/Runner/Configs/Brand.generated.xcconfig'
try:
    generated.write_text(f'PRODUCT_NAME = {product}\nPRODUCT_BUNDLE_IDENTIFIER = {identifier}\nMACOSX_DEPLOYMENT_TARGET = 13.0\n')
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
subprocess.run([str(root / 'tools/macos/sign-dev.sh'), str(app)], env=environment, check=True)
output = root / 'target/macos'
output.mkdir(parents=True, exist_ok=True)
image = output / f'{product}-{version}.dmg'
with tempfile.TemporaryDirectory(prefix='app-dmg-') as staging:
    staging = pathlib.Path(staging)
    subprocess.run(['ditto', str(app), str(staging / app.name)], check=True)
    (staging / 'Applications').symlink_to('/Applications')
    subprocess.run(['hdiutil', 'create', '-ov', '-format', 'UDZO', '-volname', product,
                    '-srcfolder', str(staging), str(image)], check=True)
print(image.relative_to(root))
