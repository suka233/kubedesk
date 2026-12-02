#!/usr/bin/env python3
"""Resolve static codec archives, building the pinned decoder when necessary."""
import hashlib
import json
import os
import pathlib
import shlex
import shutil
import subprocess
import sys
import tarfile
import urllib.request

root = pathlib.Path(__file__).resolve().parents[2]
output = root / 'target/macos-deps' / os.uname().machine
environment = {}

def pkg_value(package, variable):
    return subprocess.check_output(['pkg-config', f'--variable={variable}', package], text=True).strip()

for codec, package, library in [('VPX', 'vpx', 'libvpx.a'), ('DAV1D', 'dav1d', 'libdav1d.a')]:
    libdir = os.environ.get(f'KD_{codec}_LIB_DIR')
    includedir = os.environ.get(f'KD_{codec}_INCLUDE_DIR')
    if bool(libdir) != bool(includedir):
        raise SystemExit(f'Set both KD_{codec}_LIB_DIR and KD_{codec}_INCLUDE_DIR')
    if not libdir:
        libdir, includedir = pkg_value(package, 'libdir'), pkg_value(package, 'includedir')
    if not (pathlib.Path(libdir) / library).is_file() and codec == 'DAV1D' and f'KD_{codec}_LIB_DIR' not in os.environ:
        version = '1.5.4'
        digest = '2abfb0c89212e6e4733a54e0ae509ec00a5b845a6360946f918806e14aedb011'
        prefix = output / f'dav1d-{version}'
        libdir, includedir = str(prefix / 'lib'), str(prefix / 'include')
        environment['KD_DAV1D_LICENSE'] = str(output / f'source-{version}/COPYING')
        if not (prefix / 'lib' / library).is_file():
            meson = os.environ.get('MESON') or shutil.which('meson')
            if not meson:
                raise SystemExit('Static dav1d is missing. Install Meson (or set MESON), or supply KD_DAV1D_LIB_DIR/KD_DAV1D_INCLUDE_DIR containing libdav1d.a.')
            output.mkdir(parents=True, exist_ok=True)
            archive = output / f'dav1d-{version}.tar.bz2'
            if not archive.exists():
                url = f'https://code.videolan.org/videolan/dav1d/-/archive/{version}/dav1d-{version}.tar.bz2'
                with urllib.request.urlopen(url, timeout=60) as response:
                    archive.write_bytes(response.read())
            if hashlib.sha256(archive.read_bytes()).hexdigest() != digest:
                raise SystemExit('dav1d source SHA-256 mismatch')
            source = output / f'source-{version}'
            if not source.exists():
                with tarfile.open(archive) as tar:
                    tar.extractall(output, filter='data')
                (output / f'dav1d-{version}').rename(source)
            build = output / f'build-{version}'
            build_env = dict(os.environ, MACOSX_DEPLOYMENT_TARGET='13.0')
            if not (build / 'build.ninja').exists():
                subprocess.run([meson, 'setup', str(build), str(source), '--prefix', str(prefix), '--libdir', 'lib', '--default-library=static', '--buildtype=release', '-Denable_tools=false', '-Denable_tests=false'], env=build_env, stdout=sys.stderr, check=True)
            subprocess.run([meson, 'compile', '-C', str(build)], env=build_env, stdout=sys.stderr, check=True)
            subprocess.run([meson, 'install', '-C', str(build), '--no-rebuild'], env=build_env, stdout=sys.stderr, check=True)
    if not (pathlib.Path(libdir) / library).is_file():
        raise SystemExit(f'Missing required static codec archive: {library}. Set KD_{codec}_LIB_DIR/KD_{codec}_INCLUDE_DIR.')
    environment[f'KD_{codec}_LIB_DIR'] = str(pathlib.Path(libdir).resolve())
    environment[f'KD_{codec}_INCLUDE_DIR'] = str(pathlib.Path(includedir).resolve())
    environment[f'KD_{codec}_STATIC'] = '1'

if '--shell' in sys.argv:
    print('\n'.join(f'export {name}={shlex.quote(value)}' for name, value in environment.items()))
else:
    print(json.dumps(environment))
