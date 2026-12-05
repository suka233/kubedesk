"""Generate localized demonstration media in target/media."""

import argparse
import fcntl
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
from itertools import product
from pathlib import Path

from admin import capture_browser
from compose import frame_clip
from encode import Frames, encode_media, encode_still, file_entry, write_manifest
from export import export_media
from scene import LOCALES, THEMES, discover_scenes


HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
TARGET = ROOT / "target"
OUTPUT = TARGET / "media"
LOCK = TARGET / ".media.lock"


def variants_for(defaults, locale, theme):
    if locale is None and theme is None:
        return defaults

    def select(requested, all_values, default_values):
        if requested == "all":
            return all_values
        if requested:
            return (requested,)
        return tuple(dict.fromkeys(default_values))

    languages = select(locale, LOCALES, [lang for lang, _ in defaults])
    themes = select(theme, THEMES, [color for _, color in defaults])
    return tuple(product(languages, themes))


def record_frames(scene, locale, theme, font, staging, assets):
    name = scene.source or scene.name
    capture = staging / "captures" / (scene.app or "command") / f"{name}-{locale}-{theme}"
    path = capture / name
    if not (path / "frames.json").exists():
        print(f"Recording {name} ({locale}-{theme})", flush=True)
        if scene.app:
            command = [
                "flutter", "test", "--no-pub", "--reporter", "expanded",
                "--dart-define=KD_PRODUCT_NAME=KubeDesk", "test/media/scenes_test.dart",
            ]
            directory = ROOT / "apps" / scene.app
        else:
            command, directory = scene.command, ROOT
        subprocess.run(
            command, cwd=directory, check=True,
            env={
                **os.environ,
                "KD_MEDIA_DIR": str(capture),
                "KD_MEDIA_SCENE": name,
                "KD_MEDIA_LOCALE": locale,
                "KD_MEDIA_THEME": theme,
                "KD_MEDIA_FONT": str(font),
                "KD_MEDIA_ASSETS": str(assets),
            },
        )
    encoded = assets / scene.name / f"{locale}-{theme}" / "manifest.json"
    if scene.command and encoded.is_file() and not path.exists():
        return None
    return Frames.read(path)


def render_scene(scene, variants, font, staging, assets):
    for locale, theme in variants:
        variant = f"{locale}-{theme}"
        frames = record_frames(scene, locale, theme, font, staging, assets)
        directory = assets / scene.name / variant
        if frames is None:
            # A standalone command can use the media encoder in its own container.
            entries = json.loads((directory / "manifest.json").read_text())["files"]
            expected = [directory / scene.filename(fmt) for fmt in scene.formats]
            if (sorted(entry["file"] for entry in entries) !=
                    sorted(path.relative_to(assets).as_posix() for path in expected)
                    or not all(path.is_file() for path in expected)):
                raise ValueError(f"Incomplete media from {scene.name} ({variant}).")
            yield from entries
            continue
        if scene.template:
            frames = frame_clip(frames, scene.template, staging / "composites" / scene.name / variant)
        yield from encode_media(
            frames, directory, assets, scene.name, scene.formats, still=scene.still, canvas=scene.canvas,
            gif=scene.gif, webp=scene.webp,
        )


def render_browser(scenes, font, staging, assets):
    screenshots = staging / "browser"
    schedule = {}
    for scene, variants in scenes:
        for locale, theme in variants:
            schedule.setdefault(locale, {}).setdefault(theme, {})[scene.name] = scene.captures
    capture_browser(screenshots, schedule, font)
    for scene, variants in scenes:
        for locale, theme in variants:
            folder = Path(scene.name) / f"{locale}-{theme}"
            (assets / folder).mkdir(parents=True, exist_ok=True)
            for page in scene.captures:
                relative = folder / f"{page}.png"
                canvas = scene.canvas if relative.name == scene.still else None
                encode_still(screenshots / relative, assets / relative, canvas)
                yield file_entry(assets / relative, assets)


def publish(assets, entries):
    """Publish completed files and merge the manifest with earlier variants."""
    with LOCK.open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        manifest = OUTPUT / "manifest.json"
        prior = json.loads(manifest.read_text())["files"] if manifest.is_file() else []
        merged = {
            entry["file"]: entry for entry in prior if (OUTPUT / entry["file"]).is_file()
        }
        for entry in entries:
            relative = entry["file"]
            destination = OUTPUT / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            (assets / relative).replace(destination)
            merged[relative] = entry
        write_manifest(assets / manifest.name, merged.values())
        (assets / manifest.name).replace(manifest)


def font_path():
    value = os.environ.get("KD_MEDIA_FONT")
    if not value or not Path(value).is_file():
        raise ValueError("Set KD_MEDIA_FONT to a local Noto Sans SC TTF or OTF file.")
    return Path(value).resolve()


def build(catalog, locale, theme, *, only=None):
    scenes = [catalog[only]] if only else catalog.values()
    jobs = [(scene, variants_for(scene.variants, locale, theme)) for scene in scenes]
    browser = {scene.name: dict.fromkeys(variants) for scene, variants in jobs if scene.captures}
    for scene, variants in jobs:
        for dependency in scene.browser_dependencies:
            browser.setdefault(dependency, {}).update(dict.fromkeys(variants))
    font = font_path() if os.environ.get("KD_MEDIA_FONT") or any(
        scene.app or scene.captures for scene in scenes
    ) else ""
    TARGET.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="media-build-", dir=TARGET) as temp:
        staging = Path(temp)
        assets = staging / "assets"
        assets.mkdir()
        entries = []
        if browser:
            screenshots = [(catalog[name], tuple(variants)) for name, variants in browser.items()]
            entries.extend(render_browser(screenshots, font, staging, assets))
        if any(scene.app for scene in scenes):
            subprocess.run(["flutter", "pub", "get", "--enforce-lockfile"], cwd=ROOT, check=True)
        for scene, variants in jobs:
            if scene.app:
                entries.extend(render_scene(scene, variants, font, staging, assets))
        for scene, variants in jobs:
            if scene.command:
                entries.extend(render_scene(scene, variants, font, staging, assets))
        publish(assets, entries)
    print(f"Wrote {len(entries)} media files. Manifest: {OUTPUT.relative_to(ROOT) / 'manifest.json'}")


def main():
    arguments = sys.argv[1:]
    exporting = arguments[:1] == ["export"]
    parser = argparse.ArgumentParser(description=__doc__, epilog="Run %(prog)s export --help to export media.")
    operation = "export" if exporting else "build"
    try:
        scenes = discover_scenes(HERE / "scenes", ROOT)
        parser.add_argument("--only", choices=list(scenes), help=f"Select one scene to {operation}.")
        if exporting:
            parser.prog += " export"
            parser.epilog = None
            parser.description = "Copy generated media into the website and README repositories."
            parser.add_argument("--site-root", type=Path, required=True, help="Website repository root.")
            parser.add_argument("--repo-root", type=Path, required=True, help="README repository root.")
            args = parser.parse_args(arguments[1:])
            selected = [scenes[args.only]] if args.only else scenes.values()
            if not OUTPUT.is_dir():
                raise ValueError("Generate media before exporting.")
            with LOCK.open("a") as lock:
                fcntl.flock(lock, fcntl.LOCK_SH)
                files = export_media(selected, OUTPUT, args.site_root, args.repo_root)
            for path in files:
                print(path)
            print(f"Exported {len(files)} media files.")
        else:
            parser.add_argument("--locale", choices=[*LOCALES, "all"], help="Override the scene language.")
            parser.add_argument("--theme", choices=[*THEMES, "all"], help="Override the scene theme.")
            args = parser.parse_args(arguments)
            build(scenes, args.locale, args.theme, only=args.only)
    except (ValueError, OSError, RuntimeError, sqlite3.Error, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Media {operation} failed: {error}\n")


if __name__ == "__main__":
    main()
