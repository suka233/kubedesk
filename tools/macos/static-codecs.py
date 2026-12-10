#!/usr/bin/env python3
"""Build or resolve pinned static codec archives for one macOS architecture."""
import argparse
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
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--arch', choices=('arm64', 'x86_64'), default=os.uname().machine)
parser.add_argument('--shell', action='store_true')
args = parser.parse_args()
target = root / os.environ.get('CARGO_TARGET_DIR', 'target') / 'macos-deps'
sources = target / 'sources'
deployment = os.environ.get('MACOSX_DEPLOYMENT_TARGET') or '13.0'
output = target / args.arch / deployment
build_env = dict(os.environ, MACOSX_DEPLOYMENT_TARGET=deployment)


def extract_source(source, extension, url, digest):
    if source.is_dir():
        return
    sources.mkdir(parents=True, exist_ok=True)
    archive = sources / (source.name + extension)
    if not archive.exists():
        with urllib.request.urlopen(url, timeout=60) as response:
            archive.write_bytes(response.read())
    if hashlib.sha256(archive.read_bytes()).hexdigest() != digest:
        raise SystemExit(f'{archive.name}: source SHA-256 mismatch')
    with tarfile.open(archive) as tar:
        tar.extractall(sources, filter='data')


def build_vpx(source, prefix):
    build = prefix / 'build'
    build.mkdir(parents=True, exist_ok=True)
    configure = [str(source / 'configure'), f'--target={args.arch}-darwin20-gcc',
                 f'--prefix={prefix}', '--enable-pic', '--enable-static', '--disable-shared',
                 '--disable-examples', '--disable-tools', '--disable-docs', '--disable-unit-tests']
    subprocess.run(configure, cwd=build, env=build_env, stdout=sys.stderr, check=True)
    subprocess.run(['make', 'BUILD_ROOT=.', '-j', str(os.cpu_count() or 1), 'install'],
                   cwd=build, env=build_env, stdout=sys.stderr, check=True)


def build_dav1d(source, prefix):
    meson = os.environ.get('MESON') or shutil.which('meson')
    if not meson:
        raise SystemExit('Install Meson or set KD_DAV1D_LIB_DIR/KD_DAV1D_INCLUDE_DIR.')
    build = prefix / 'build'
    prefix.mkdir(parents=True, exist_ok=True)
    cross = prefix / 'macos.ini'
    cpu = 'aarch64' if args.arch == 'arm64' else 'x86_64'
    cross.write_text(f"""[binaries]
c = ['clang', '-arch', '{args.arch}']
ar = 'ar'
strip = 'strip'

[host_machine]
system = 'darwin'
cpu_family = '{cpu}'
cpu = '{cpu}'
endian = 'little'

[properties]
needs_exe_wrapper = true
""")
    if not (build / 'build.ninja').exists():
        subprocess.run([meson, 'setup', str(build), str(source), '--cross-file', str(cross),
                        '--prefix', str(prefix), '--libdir', 'lib', '--default-library=static',
                        '--buildtype=release', '-Denable_tools=false', '-Denable_tests=false'],
                       env=build_env, stdout=sys.stderr, check=True)
    subprocess.run([meson, 'compile', '-C', str(build)], env=build_env, stdout=sys.stderr, check=True)
    subprocess.run([meson, 'install', '-C', str(build), '--no-rebuild'],
                   env=build_env, stdout=sys.stderr, check=True)


def build_opus(source, prefix):
    build = prefix / 'build'
    subprocess.run(['cmake', '-S', str(source), '-B', str(build), '-G', 'Ninja',
                    f'-DCMAKE_OSX_ARCHITECTURES={args.arch}', f'-DCMAKE_OSX_DEPLOYMENT_TARGET={deployment}',
                    f'-DCMAKE_INSTALL_PREFIX={prefix}', '-DCMAKE_INSTALL_LIBDIR=lib',
                    '-DCMAKE_BUILD_TYPE=Release', '-DCMAKE_POSITION_INDEPENDENT_CODE=ON', '-DBUILD_SHARED_LIBS=OFF',
                    '-DOPUS_BUILD_SHARED_LIBRARY=OFF', '-DOPUS_BUILD_TESTING=OFF', '-DOPUS_BUILD_PROGRAMS=OFF'],
                   env=build_env, stdout=sys.stderr, check=True)
    subprocess.run(['cmake', '--build', str(build)], env=build_env, stdout=sys.stderr, check=True)
    subprocess.run(['cmake', '--install', str(build)], env=build_env, stdout=sys.stderr, check=True)


environment = {}
for codec, package, version, extension, url, digest, license_name, build in [
    ('VPX', 'libvpx', '1.16.0', '.tar.gz',
     'https://codeload.github.com/webmproject/libvpx/tar.gz/refs/tags/v{version}',
     '7a479a3c66b9f5d5542a4c6a1b7d3768a983b1e5c14c60a9396edc9b649e015c', 'LICENSE', build_vpx),
    ('DAV1D', 'dav1d', '1.5.4', '.tar.bz2',
     'https://code.videolan.org/videolan/dav1d/-/archive/{version}/dav1d-{version}.tar.bz2',
     '2abfb0c89212e6e4733a54e0ae509ec00a5b845a6360946f918806e14aedb011', 'COPYING', build_dav1d),
    ('OPUS', 'opus', '1.6.1', '.tar.gz',
     'https://ftp.osuosl.org/pub/xiph/releases/opus/opus-{version}.tar.gz',
     '6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1', 'COPYING', build_opus),
]:
    library = f'lib{codec.lower()}.a'
    libdir = os.environ.get(f'KD_{codec}_LIB_DIR')
    includedir = os.environ.get(f'KD_{codec}_INCLUDE_DIR')
    needs_headers = codec != 'OPUS'
    if needs_headers and bool(libdir) != bool(includedir):
        raise SystemExit(f'Set both KD_{codec}_LIB_DIR and KD_{codec}_INCLUDE_DIR')
    if libdir:
        libdir = root / libdir
        license_path = os.environ.get(f'KD_{codec}_LICENSE', libdir.parent / license_name)
    else:
        source = sources / f'{package}-{version}'
        prefix = output / source.name
        libdir, includedir = prefix / 'lib', prefix / 'include'
        license_path = source / license_name
        if not (libdir / library).is_file():
            extract_source(source, extension, url.format(version=version), digest)
            print(f'Building {source.name} for {args.arch}', file=sys.stderr, flush=True)
            build(source, prefix)
    archive = libdir / library
    if not archive.is_file() or subprocess.run(['lipo', str(archive), '-verify_arch', args.arch]).returncode:
        raise SystemExit(f'Required {args.arch} static codec archive is missing or incompatible: {archive}')
    environment[f'KD_{codec}_LIB_DIR'] = str(libdir.resolve())
    environment[f'KD_{codec}_LICENSE'] = str((root / license_path).resolve())
    if needs_headers:
        environment[f'KD_{codec}_INCLUDE_DIR'] = str((root / includedir).resolve())
        environment[f'KD_{codec}_STATIC'] = '1'

if args.shell:
    print('\n'.join(f'export {name}={shlex.quote(value)}' for name, value in environment.items()))
else:
    print(json.dumps(environment))
