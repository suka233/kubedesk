#!/usr/bin/env python3
"""Reject external native dependencies in a distributable application."""
import pathlib
import plistlib
import subprocess
import sys

MAGIC = {b'\xcf\xfa\xed\xfe', b'\xfe\xed\xfa\xcf', b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca'}

def binaries(app):
    for path in app.rglob('*'):
        if not path.is_file() or path.is_symlink():
            continue
        with path.open('rb') as file:
            if file.read(4) in MAGIC:
                yield path

def audit(app):
    with (app / 'Contents/Info.plist').open('rb') as file:
        info = plistlib.load(file)
    main = app / 'Contents/MacOS' / info['CFBundleExecutable']
    linked = subprocess.check_output(['otool', '-L', str(main)], text=True)
    if '@rpath/FlutterMacOS.framework/' not in linked:
        raise SystemExit('The desktop main executable must be the Flutter runner')
    cli = app / 'Contents/Helpers/kubedesk'
    if not cli.is_file() or cli.resolve() == main.resolve():
        raise SystemExit('The CLI must be embedded separately from the Flutter runner')
    count = 0
    for path in binaries(app):
        count += 1
        lines = subprocess.check_output(['otool', '-L', str(path)], text=True).splitlines()
        for line in lines:
            if not line.startswith('\t'):
                continue
            dependency = line.strip().split(' (', 1)[0]
            if dependency.startswith(('/System/', '/usr/lib/', '@rpath/', '@loader_path/', '@executable_path/')):
                continue
            raise SystemExit(f'External library in {path.relative_to(app)}: {dependency}')
    if count == 0:
        raise SystemExit('No Mach-O code found')
    print(f'Native dependency audit passed: {count} Mach-O files')

if __name__ == '__main__':
    audit(pathlib.Path(sys.argv[1]))
