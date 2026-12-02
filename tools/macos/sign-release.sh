#!/bin/sh
# Developer ID signing and notarization use the caller's own account profiles.
set -eu
if [ "${1:-}" = --help ] || [ "$#" -ne 1 ]; then
  cat <<'USAGE'
Usage: tools/macos/sign-release.sh <app bundle>
Required environment:
  KD_RELEASE_IDENTITY  Developer ID Application identity in the signing keychain.
  KD_NOTARY_PROFILE    Profile previously stored by xcrun notarytool store-credentials.
The script signs all nested code with hardened runtime, notarizes a ZIP, and
staples the ticket. Configure credentials outside the checkout. Development
DMGs use sign-dev.sh and do not require an Apple developer account.
USAGE
  exit 0
fi
: "${KD_RELEASE_IDENTITY:?Set the Developer ID Application identity}"
: "${KD_NOTARY_PROFILE:?Set the notarytool keychain profile}"
task_app=$1
test -d "$task_app/Contents"
task_root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
python3 "$task_root/tools/macos/audit-bundle.py" "$task_app"
task_tmp=$(mktemp -d "${TMPDIR:-/tmp}/app-notary.XXXXXXXX")
trap 'rm -rf "$task_tmp"' EXIT INT TERM
# Sign code from the inside out. The enclosing bundle seals all nested signatures.
python3 - "$task_app" "$KD_RELEASE_IDENTITY" "$task_root" <<'PY'
import pathlib, runpy, subprocess, sys
app, identity, root = pathlib.Path(sys.argv[1]), sys.argv[2], pathlib.Path(sys.argv[3])
audit = runpy.run_path(str(root / 'tools/macos/audit-bundle.py'))
objects = list(audit['binaries'](app)) + [p for p in app.rglob('*') if not p.is_symlink() and p.suffix in ['.app', '.framework']] + [app]
for path in sorted(set(objects), key=lambda p: len(p.parts), reverse=True):
    args = ['codesign', '--force', '--sign', identity, '--timestamp', '--options', 'runtime']
    if path == app or 'LoginItems' in path.relative_to(app).parts and (
        path.suffix == '.app' or path.name == 'kubedesk-agent'
    ):
        args += ['--entitlements', str(root / 'apps/desktop/macos/Runner/Release.entitlements')]
    subprocess.run([*args, str(path)], check=True)
PY
codesign --verify --deep --strict "$task_app"
ditto -c -k --keepParent "$task_app" "$task_tmp/application.zip"
xcrun notarytool submit "$task_tmp/application.zip" --keychain-profile "$KD_NOTARY_PROFILE" --wait
xcrun stapler staple "$task_app"
