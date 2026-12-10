#!/usr/bin/env python3
"""Check architectures and native dependencies in a distributable application."""
import argparse
import pathlib
import plistlib
import subprocess

MAGIC = {b'\xce\xfa\xed\xfe', b'\xfe\xed\xfa\xce', b'\xcf\xfa\xed\xfe', b'\xfe\xed\xfa\xcf',
         b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca', b'\xca\xfe\xba\xbf', b'\xbf\xba\xfe\xca'}

def binaries(app):
    for path in app.rglob('*'):
        if not path.is_file() or path.is_symlink():
            continue
        with path.open('rb') as file:
            if file.read(4) in MAGIC:
                yield path

def audit(app, architectures=()):
    with (app / 'Contents/Info.plist').open('rb') as file:
        info = plistlib.load(file)
    main = app / 'Contents/MacOS' / info['CFBundleExecutable']
    linked = subprocess.check_output(['otool', '-arch', 'all', '-L', str(main)], text=True)
    if '@rpath/FlutterMacOS.framework/' not in linked:
        raise SystemExit('The desktop main executable must be the Flutter runner')
    cli = app / 'Contents/Helpers/kubedesk'
    if not cli.is_file() or cli.resolve() == main.resolve():
        raise SystemExit('The CLI must be embedded separately from the Flutter runner')
    count = 0
    for path in binaries(app):
        count += 1
        if architectures:
            actual = subprocess.check_output(['lipo', '-archs', str(path)], text=True).split()
            if set(actual) != set(architectures):
                raise SystemExit(f'Wrong architectures in {path.relative_to(app)}: {" ".join(actual)}; expected {" ".join(architectures)}')
        lines = subprocess.check_output(['otool', '-arch', 'all', '-L', str(path)], text=True).splitlines()
        for line in lines:
            if not line.startswith('\t'):
                continue
            dependency = line.strip().split(' (', 1)[0]
            if dependency.startswith(('/System/', '/usr/lib/', '@rpath/', '@loader_path/', '@executable_path/')):
                continue
            raise SystemExit(f'External library in {path.relative_to(app)}: {dependency}')
    if count == 0:
        raise SystemExit('No Mach-O code found')
    checked = f' ({" ".join(architectures)})' if architectures else ''
    print(f'Native dependency audit passed: {count} Mach-O files{checked}')

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=pathlib.Path)
    parser.add_argument('--archs', nargs='+', choices=('arm64', 'x86_64'), default=())
    args = parser.parse_args()
    audit(args.app, args.archs)
