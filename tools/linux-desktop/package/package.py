#!/usr/bin/env python3
"""Package the release bundle built on Ubuntu 22.04."""

import gzip
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from email.utils import format_datetime

import tomli


ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
ARCHITECTURES = {"amd64": ("x86_64", "x64"), "arm64": ("aarch64", "arm64")}
MAINTAINER = "KubeDesk <noreply@usekube.com>"
GREP_ENV = {**os.environ, "LC_ALL": "C"}
OPTIONAL_LIBRARIES = ("libpipewire-", "libasound.so")


def run(*args, **kwargs):
    return subprocess.run(args, check=True, text=True, **kwargs)


def read_toml(path):
    with path.open("rb") as stream:
        return tomli.load(stream)


def install(source, destination):
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, destination)
    destination.chmod(0o644)


def desktop_files(directory, brand):
    app_id = brand["application_id"]
    entry = directory / f"usr/share/applications/{app_id}.desktop"
    entry.parent.mkdir(parents=True)
    template = (HERE / "kubedesk.desktop.in").read_text()
    entry.write_text(template.replace("@PRODUCT_NAME@", brand["product_name"])
                     .replace("@APPLICATION_ID@", app_id))
    run("desktop-file-validate", entry)
    source = ROOT / "apps/desktop/macos/Runner/Assets.xcassets/AppIcon.appiconset"
    for icon in sorted(source.glob("app_icon_*.png")):
        size = icon.stem.split("_")[-1]
        install(icon, directory / f"usr/share/icons/hicolor/{size}x{size}/apps/{app_id}.png")
    return entry


def verify_optional_libraries(path):
    dynamic = run("readelf", "-d", path, capture_output=True).stdout
    for line in dynamic.splitlines():
        if "(NEEDED)" in line and any(name in line for name in OPTIONAL_LIBRARIES):
            raise SystemExit(f"{path} has an optional library dependency: {line.strip()}")
    return dynamic


def verify_bundle(bundle, brand):
    sdk = bundle / "lib/libkd_flutter.so"
    dynamic = verify_optional_libraries(sdk)
    print(dynamic, end="", flush=True)
    symbols = run("readelf", "--dyn-syms", "--wide", sdk, capture_output=True).stdout
    for line in symbols.splitlines():
        fields = line.split()
        if len(fields) >= 8 and fields[6] == "UND" and fields[7].startswith(("snd_", "pw_")):
            raise SystemExit(f"{sdk} has an undefined dynamic symbol: {fields[7]}")
    linked = run("ldd", sdk, capture_output=True).stdout
    print(linked, end="", flush=True)
    if "not found" in linked or any(
        name in dynamic + linked
        for name in ("libvpx.so", "libdav1d.so", "libopus.so", *OPTIONAL_LIBRARIES)
    ):
        raise SystemExit("Unexpected SDK library dependency")
    for path in [bundle / "kubedesk-desktop", *sorted((bundle / "lib").glob("*.so*"))]:
        if path != sdk:
            verify_optional_libraries(path)
    for key in ("default_server", "server_public_key", "update_channel_url", "update_public_key"):
        value = brand.get(key)
        if value:
            run("grep", "-aFq", "--", value, sdk, env=GREP_ENV)
            print(f"Embedded brand field: {key}", flush=True)


def notices(destination, codec_prefix, bundle, engine_arch):
    install(ROOT / "LICENSE", destination / "LICENSE")
    for license_file in sorted((codec_prefix / "licenses").iterdir()):
        install(license_file, destination / license_file.name)
    flutter = Path(shutil.which("flutter")).resolve().parents[1]
    install(flutter / "LICENSE", destination / "flutter.LICENSE")
    engine = flutter / f"bin/cache/artifacts/engine/linux-{engine_arch}-release"
    for license_file in sorted(engine.glob("LICENSE*")):
        install(license_file, destination / f"engine-{license_file.name}")
    install(bundle / "data/flutter_assets/NOTICES.Z", destination / "flutter-assets.NOTICES.Z")
    lock = read_toml(ROOT / "Cargo.lock")
    opus = next(item["version"] for item in lock["package"] if item["name"] == "opusic-sys")
    sources = Path(os.environ["CARGO_HOME"]) / "registry/src"
    install(next(sources.glob(f"*/opusic-sys-{opus}/opus/COPYING")), destination / "opus.LICENSE")


def build_deb(scratch, bundle, brand, codec_prefix, arch, engine_arch, version, output):
    stage = scratch / "debian/kubedesk"
    payload = stage / "opt/kubedesk"
    shutil.copytree(bundle, payload, symlinks=True)
    for name in ("kubedesk-agent", "kubedesk-approval"):
        binary = Path(os.environ["CARGO_TARGET_DIR"]) / "release" / name
        verify_optional_libraries(binary)
        install(binary, payload / name)
        (payload / name).chmod(0o755)
    run("strip", "--strip-unneeded", payload / "kubedesk-approval")
    unit = "kubedesk-agent.service"
    install(HERE / unit, stage / "usr/lib/systemd/system" / unit)
    launcher = stage / "usr/bin/kubedesk-desktop"
    launcher.parent.mkdir(parents=True)
    launcher.symlink_to("/opt/kubedesk/kubedesk-desktop")
    desktop_files(stage, brand)

    doc = stage / "usr/share/doc/kubedesk"
    notices(doc, codec_prefix, bundle, engine_arch)
    (doc / "copyright").write_text(
        "Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/\n"
        "Upstream-Name: KubeDesk\n\n"
        "Files: *\nCopyright: 2026 KubeDesk contributors\nLicense: Apache-2.0\n"
        " See /usr/share/common-licenses/Apache-2.0 for the full license text.\n"
        " See the accompanying license and notice files for third-party components.\n"
    )
    timestamp = int(os.environ.get("SOURCE_DATE_EPOCH", datetime.now(timezone.utc).timestamp()))
    date = format_datetime(datetime.fromtimestamp(timestamp, timezone.utc))
    changelog = (f"kubedesk ({version}) unstable; urgency=medium\n\n"
                 f"  * Upstream desktop release.\n\n -- {MAINTAINER}  {date}\n")
    (doc / "changelog.gz").write_bytes(gzip.compress(changelog.encode(), mtime=0))
    install(HERE / "lintian-overrides", stage / "usr/share/lintian/overrides/kubedesk")

    # Point dpkg-shlibdeps at the package's private libraries for ELF analysis.
    (scratch / "debian/control").write_text(
        f"Source: kubedesk\nMaintainer: {MAINTAINER}\n\n"
        f"Package: kubedesk\nArchitecture: {arch}\n"
    )
    size = run("du", "-sk", stage, capture_output=True).stdout.split()[0]
    control = stage / "DEBIAN/control"
    control.parent.mkdir()
    for name in ("postinst", "prerm", "postrm"):
        install(HERE / name, control.parent / name)
        (control.parent / name).chmod(0o755)
    libraries = sorted((payload / "lib").glob("*.so"))
    result = run("dpkg-shlibdeps", "-O", f"-S{stage}", f"-l{payload / 'lib'}",
                 payload / "kubedesk-desktop", payload / "kubedesk-agent",
                 payload / "kubedesk-approval", *libraries, cwd=scratch, capture_output=True)
    if result.stderr:
        print(result.stderr, end="", flush=True)
    depends = result.stdout.strip().removeprefix("shlibs:Depends=")
    if not depends or result.stdout.count("shlibs:Depends=") != 1:
        raise SystemExit("dpkg-shlibdeps did not calculate dependencies")
    # Commands, certificates, and dynamically loaded graphics drivers do not
    # necessarily appear in ELF metadata.
    dependencies = depends.split(", ")
    detected = {dependency.split()[0] for dependency in dependencies}
    for name in ("xdg-utils", "libglib2.0-bin", "ca-certificates", "libegl1", "libgles2",
                 "libegl-mesa0", "libgl1-mesa-dri", "libdrm2", "libgbm1"):
        if name not in detected:
            dependencies.append(name)
    depends = ", ".join(dependencies)
    control.write_text(
        f"Package: kubedesk\nVersion: {version}\nSection: net\nPriority: optional\n"
        f"Architecture: {arch}\nMaintainer: {MAINTAINER}\nInstalled-Size: {size}\n"
        f"Depends: {depends}\n"
        "Recommends: libpipewire-0.3-0, libasound2\n"
        "Description: Desktop remote control client\n"
        " KubeDesk connects to remote devices for screen sharing, remote control,\n"
        " file transfer and chat.\n"
    )
    run("dpkg-deb", "--build", "--root-owner-group", stage, output)
    run("dpkg-deb", "-f", output, "Depends", "Recommends")
    run("lintian", "--allow-root", "--fail-on", "error", output)


def build_appimage(scratch, bundle, brand, codec_prefix, arch, engine_arch, version, output):
    appdir = scratch / "KubeDesk.AppDir"
    shutil.copytree(bundle, appdir, symlinks=True)
    entry = desktop_files(appdir, brand)
    app_id = brand["application_id"]
    (appdir / "AppRun").symlink_to("kubedesk-desktop")
    (appdir / entry.name).symlink_to(entry.relative_to(appdir))
    (appdir / f"{app_id}.png").symlink_to(f"usr/share/icons/hicolor/256x256/apps/{app_id}.png")
    doc = appdir / "usr/share/doc/kubedesk"
    notices(doc, codec_prefix, bundle, engine_arch)
    run("sh", HERE / "appimage.sh", arch, version, appdir, doc, output)


def main(codec_prefix, output):
    arch = run("dpkg", "--print-architecture", capture_output=True).stdout.strip()
    arch_name, engine_arch = ARCHITECTURES[arch]
    version = read_toml(ROOT / "Cargo.toml")["workspace"]["package"]["version"]
    brand = read_toml(Path(os.environ["KD_BRAND_FILE"]))
    bundle = ROOT / f"apps/desktop/build/linux/{engine_arch}/release/bundle"
    verify_bundle(bundle, brand)
    run("strip", "--strip-unneeded", bundle / "kubedesk-desktop",
        bundle / "lib/libkd_texture_plugin.so")
    with tempfile.TemporaryDirectory(prefix="kubedesk-packages-") as temp:
        scratch = Path(temp)
        stem = f"KubeDesk-{version}-linux-{arch_name}"
        deb = scratch / f"{stem}.deb"
        image = scratch / f"{stem}.AppImage"
        build_deb(scratch, bundle, brand, codec_prefix, arch, engine_arch, version, deb)
        build_appimage(scratch, bundle, brand, codec_prefix, arch_name, engine_arch, version, image)
        for path in (deb, image):
            shutil.copy2(path, output / path.name)
            sums = run("sha256sum", path.name, cwd=output, capture_output=True).stdout
            (output / f"{path.name}.sha256").write_text(sums)


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]))
