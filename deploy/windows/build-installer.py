#!/usr/bin/env python3
"""Build branded Windows binaries and an NSIS installer from the same inputs."""

import hashlib
import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import tomllib


ROOT = Path(__file__).resolve().parents[2]


def nsis_string(value: str) -> str:
    return value.replace("$", "$$").replace('"', '$\\"').replace("\n", "$\\n").replace("\r", "$\\r")


def payload_manifest(stage: Path) -> list[dict[str, str | int]]:
    return [
        {"path": p.relative_to(stage).as_posix(), "bytes": p.stat().st_size,
         "sha256": hashlib.sha256(p.read_bytes()).hexdigest()}
        for p in sorted(stage.rglob("*")) if p.is_file()
    ]


def write_payload_check(build: Path, files: list[dict[str, str | int]]) -> Path:
    include = build / "payload.nsh"
    digest = hashlib.sha256(json.dumps(files).encode()).hexdigest()
    # Sizes are checked on every launch; hashes only right after extraction.
    sizes = ['!macro CheckPayloadSizes']
    hashes = ['!macro CheckPayloadHashes']
    installs = ['!macro InstallPayloadFiles']
    for item in files:
        path = nsis_string(str(item["path"]).replace("/", "\\"))
        if item["path"] != "kubedesk-agent.exe":
            installs.append(f'  !insertmacro InstallPayloadFile "{path}"')
        sizes += [
            '  ClearErrors',
            f'  FileOpen $2 "$PayloadDir\\{path}" r',
            '  IfErrors invalid_payload',
            '  FileSeek $2 0 END $3',
            '  FileClose $2',
            f'  StrCmp $3 "{item["bytes"]}" 0 invalid_payload',
        ]
        hashes += [
            f'  StrCpy $0 "$PayloadDir\\{path}"',
            f'  StrCpy $1 "{item["bytes"]}"',
            '  Call HashPayloadFile',
            f'  StrCmp $0 "{item["sha256"]}" +2',
            '  Goto invalid_payload',
        ]
    lines = [f'!define KD_PAYLOAD_HASH "{digest}"', *sizes, '!macroend',
             *hashes, '!macroend', *installs, '!macroend', '']
    include.write_text("\n".join(lines), encoding="utf-8")
    return include


def main() -> None:
    env = os.environ.copy()
    brand_file = Path(env.get("KD_BRAND_FILE", ROOT / "config/brand.example.toml")).resolve()
    env["KD_BRAND_FILE"] = str(brand_file)
    brand = tomllib.loads(brand_file.read_text())
    version = tomllib.loads((ROOT / "Cargo.toml").read_text())["workspace"]["package"]["version"]
    desktop = env.get("KD_DESKTOP_APP_DIR")
    if not desktop:
        raise SystemExit("Set KD_DESKTOP_APP_DIR to a Windows Flutter release directory")
    source = Path(desktop).resolve()
    expected = env.get("KD_DESKTOP_APP_EXE", "KubeDesk.exe")
    executables = [p for p in source.iterdir() if p.is_file() and p.name.casefold() == expected.casefold()]
    if len(executables) != 1 or not (source / "data").is_dir():
        raise SystemExit("KD_DESKTOP_APP_DIR must contain the desktop executable and data directory")
    desktop_exe = executables[0].name

    # The build script in kd-core validates the brand before anything is packaged.
    env["KD_OPUS_LIB_DIR"] = env.get("KD_OPUS_LIB_DIR") or env.get("KD_VPX_LIB_DIR", "")
    subprocess.run(["sh", "scripts/xwin.sh", "build", "-p", "kd-agent", "-p", "kd-cli", "--release"], cwd=ROOT, env=env, check=True)
    target = Path(env.get("CARGO_TARGET_DIR", ROOT / "target")).resolve()
    build = target / "windows-installer"
    stage = build / "stage"
    if stage.exists():
        shutil.rmtree(stage)
    stage.mkdir(parents=True)
    binary_dir = target / "x86_64-pc-windows-msvc/release"
    for name in ("kubedesk-agent.exe", "kubedesk.exe"):
        binary = binary_dir / name
        data = binary.read_bytes()
        if data[:2] != b"MZ":
            raise SystemExit(f"Not a Windows executable: {name}")
        for field, value in brand.items():
            if value and value.encode() not in data:
                raise SystemExit(f"Embedded build configuration is missing {field} in {name}")
        shutil.copy2(binary, stage / name)
    (stage / "brand.json").write_text(json.dumps(brand, ensure_ascii=False, indent=2) + "\n")
    for name in ("firewall.ps1", "verify-uninstall.ps1", "verify-user-channels.ps1",
                 "agent.example.toml", "virtual-display-driver.ps1"):
        shutil.copy2(ROOT / "deploy/windows" / name, stage / name)
    driver_package = env.get("KD_VIRTUAL_DISPLAY_DIR")
    if driver_package:
        # The installed driver manager checks catalog trust and can sign the bundled catalog locally.
        driver_source = Path(driver_package).resolve()
        driver_stage = stage / "virtual-display"
        driver_stage.mkdir()
        for extension in ("inf", "dll", "cat"):
            name = f"KubeDeskVirtualDisplay.{extension}"
            file = driver_source / name
            if not file.is_file():
                raise SystemExit(f"KD_VIRTUAL_DISPLAY_DIR is missing {name}")
            shutil.copy2(file, driver_stage / name)
    # A separate directory prevents case-insensitive collisions with the CLI.
    shutil.copytree(source, stage / "desktop")
    files = payload_manifest(stage)
    agent = next(item for item in files if item["path"] == "kubedesk-agent.exe")
    output = build / f'{brand["product_name"]}-{version}-windows.exe'
    definitions = {
        "KD_PRODUCT_NAME": brand["product_name"],
        "KD_APP_ID": brand["application_id"],
        "KD_VERSION": version,
        "KD_FILE_VERSION": ".".join((re.findall(r"\d+", version) + ["0"] * 4)[:4]),
        "KD_STAGE_DIR": str(stage),
        "KD_OUTPUT_FILE": str(output),
        "KD_DESKTOP_EXE": desktop_exe,
        "KD_PAYLOAD_CHECK": str(write_payload_check(build, files)),
        "KD_AGENT_HASH": str(agent["sha256"]),
        "KD_AGENT_BYTES": str(agent["bytes"]),
    }
    if driver_package:
        definitions["KD_VIRTUAL_DISPLAY_DRIVER"] = "1"
    include = build / "brand.nsh"
    include.write_text("".join(f'!define {key} "{nsis_string(value)}"\n' for key, value in definitions.items()))
    subprocess.run([env.get("MAKENSIS", "makensis"), "-WX", "-V2", f"-DKD_DEFINES={include}", str(ROOT / "deploy/windows/installer.nsi")], cwd=ROOT, check=True)
    manifest = {
        "installer": output.name, "bytes": output.stat().st_size,
        "sha256": hashlib.sha256(output.read_bytes()).hexdigest(),
        "version": version, "desktop_included": True,
        "format": "windows-portable-installer",
        "files": files,
    }
    (build / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(json.dumps({**{key: value for key, value in manifest.items() if key != "files"},
                      "installer": os.path.relpath(output, ROOT)}))


if __name__ == "__main__":
    main()
