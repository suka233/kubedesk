#!/usr/bin/env python3
"""Package the macOS test executables without launching either application."""

import argparse
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import tempfile
import tomllib

TOOLS = Path(__file__).resolve().parent
ROOT = TOOLS.parents[2]


def sign_host(app, identifier, cert, key, staging):
    # Same certificate-leaf requirement and runtime flags as tools/macos/sign-dev.py.
    # That script audits the full desktop distribution, including its Flutter runner.
    certificate = subprocess.check_output(
        ["openssl", "x509", "-in", cert, "-noout", "-fingerprint", "-sha1"], text=True
    )
    fingerprint = certificate.strip().partition("=")[2].replace(":", "")
    if not re.fullmatch(r"[0-9a-fA-F]{40}", fingerprint):
        raise ValueError("Could not determine the signing certificate's fingerprint")
    requirement = staging / "requirement"
    subprocess.run(
        ["csreq", "-r", f'=identifier "{identifier}" and certificate leaf = H"{fingerprint}"',
         "-b", requirement],
        check=True,
    )
    subprocess.run(
        ["rcodesign", "sign", "--pem-source", cert, "--pem-source", key,
         "--timestamp-url", "none", "--code-signature-flags", "runtime",
         "--binary-identifier", identifier, "--code-requirements-file", requirement, app],
        check=True,
    )


def copy_host(cli, executable, identifier):
    links = subprocess.check_output(["otool", "-L", cli], text=True).splitlines()
    for line in links:
        if line.startswith("\t") and not line.lstrip().startswith(("/usr/lib/", "/System/")):
            raise ValueError("Build the release CLI with static codecs before packaging it")
    # This CLI option exits before opening a data directory or starting a node.
    build = json.loads(subprocess.check_output([cli, "--print-build-config"], timeout=10))
    if build["application_id"] != identifier:
        raise ValueError("The release CLI and the requested brand have different application IDs")
    shutil.copy2(cli, executable)


def build(args):
    output = args.output.resolve()
    if output.suffix != ".app" or any(parent.name == "Applications" for parent in output.parents):
        raise ValueError("Choose a new .app path in a scratch directory")
    if output.exists() or args.output.is_symlink():
        raise ValueError("The output bundle already exists")
    with args.brand.open("rb") as source:
        brand = tomllib.load(source)
    identifier = brand["application_id"]
    if not re.fullmatch(r"[A-Za-z0-9.-]+", identifier):
        raise ValueError("The brand has an invalid application_id")
    if args.bundle == "host":
        name, binary = f'{brand["product_name"]} Test Host', "kubedesk"
    else:
        name = binary = "TestWindows"
        identifier += ".e2e.testwindows"
        if args.second:
            name = "TestWindows Second"
            identifier += ".second"

    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".app-build-", dir=output.parent) as temporary:
        staging = Path(temporary)
        app = staging / output.name
        executable = app / "Contents/MacOS" / binary
        executable.parent.mkdir(parents=True)
        (app / "Contents/Resources").mkdir()
        info = {
            "CFBundleDisplayName": name,
            "CFBundleName": name,
            "CFBundleExecutable": binary,
            "CFBundleIdentifier": identifier,
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "LSMinimumSystemVersion": "13.0",
            "NSHighResolutionCapable": True,
        }
        if args.bundle == "host":
            info["LSUIElement"] = True
        with (app / "Contents/Info.plist").open("wb") as file:
            plistlib.dump(info, file)

        if args.bundle == "host":
            # Pass only paths to the same PEM inputs used by the development signer.
            os.environ["KD_DEVSIGN_CERT"] = str(args.cert.resolve(strict=True))
            os.environ["KD_DEVSIGN_KEY"] = str(args.key.resolve(strict=True))
            copy_host(args.cli.resolve(strict=True), executable, identifier)
            sign_host(app, identifier, os.environ["KD_DEVSIGN_CERT"], os.environ["KD_DEVSIGN_KEY"], staging)
        else:
            subprocess.run(
                ["swiftc", "-parse-as-library", "-target", f"{platform.machine()}-apple-macosx13.0",
                 "-module-cache-path", staging / "module-cache",
                 TOOLS / "TestWindows.swift", "-o", executable],
                check=True,
            )
            subprocess.run(["codesign", "--force", "--sign", "-", app], check=True)
        subprocess.run(["codesign", "--verify", "--strict", app], check=True)
        app.rename(output)
    print(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    bundles = parser.add_subparsers(dest="bundle", required=True)
    host = bundles.add_parser("host", help="Sign a release CLI as a background app")
    host.add_argument("output", type=Path)
    host.add_argument("cert", type=Path)
    host.add_argument("key", type=Path)
    host.add_argument("cli", type=Path)
    host.add_argument("brand", type=Path, nargs="?", default=ROOT / "config/brand.official.toml")
    windows = bundles.add_parser("windows", help="Compile and ad-hoc sign TestWindows")
    windows.add_argument("output", type=Path)
    windows.add_argument("--second", action="store_true", help="Build a second fixture with its own bundle identifier")
    windows.add_argument("brand", type=Path, nargs="?", default=ROOT / "config/brand.official.toml")
    try:
        build(parser.parse_args())
    except (OSError, ValueError, KeyError) as error:
        parser.exit(1, f"{error}\n")
    except subprocess.SubprocessError:
        parser.exit(1, "Bundle creation failed. See the build or signing tool output.\n")


if __name__ == "__main__":
    main()
