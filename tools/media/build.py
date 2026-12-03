"""Generate localized demonstration media in target/media."""

import argparse
import fcntl
import json
import os
import sqlite3
import subprocess
import tempfile
from dataclasses import dataclass
from itertools import product
from pathlib import Path

from admin import capture_admin
from compose import frame_clip
from encode import FORMATS, Frames, encode_media, file_entry, write_manifest


HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
TARGET = ROOT / "target"
OUTPUT = TARGET / "media"
LOCALES = ("zh", "en")
THEMES = ("light", "dark")
ALL_VARIANTS = tuple(product(LOCALES, THEMES))


@dataclass(frozen=True)
class Scene:
    app: str
    variants: tuple
    formats: tuple
    source: str | None = None
    template: Path | None = None


SCENES = {
    "desktop-fraud": Scene("desktop", (("zh", "light"), ("en", "dark")), FORMATS),
    "desktop-connect": Scene("desktop", (("zh", "light"),), FORMATS),
    "mobile-home": Scene("mobile", ALL_VARIANTS, ("png",)),
    "desktop-framed": Scene(
        "desktop", (("zh", "light"),), ("mp4",),
        source="desktop-connect", template=HERE / "templates" / "desktop.json",
    ),
}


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


def record_flutter(app, name, locale, theme, font, staging):
    capture = staging / "captures" / f"{name}-{locale}-{theme}"
    path = capture / name
    if not (path / "frames.json").exists():
        print(f"Recording {name} ({locale}-{theme})", flush=True)
        subprocess.run(
            [
                "flutter", "test", "--no-pub", "--reporter", "expanded",
                "--dart-define=KD_PRODUCT_NAME=KubeDesk", "test/media/scenes_test.dart",
            ],
            cwd=ROOT / "apps" / app, check=True,
            env={
                **os.environ,
                "KD_MEDIA_DIR": str(capture),
                "KD_MEDIA_SCENE": name,
                "KD_MEDIA_LOCALE": locale,
                "KD_MEDIA_THEME": theme,
                "KD_MEDIA_FONT": str(font),
            },
        )
    return Frames.read(path)


def render_scene(name, scene, variants, font, staging, assets):
    for locale, theme in variants:
        variant = f"{locale}-{theme}"
        frames = record_flutter(scene.app, scene.source or name, locale, theme, font, staging)
        if scene.template:
            frames = frame_clip(frames, scene.template, staging / "composites" / name / variant)
        directory = assets / name / variant
        yield from encode_media(
            frames, directory, assets, name, scene.formats,
            still="home.png" if scene.app == "mobile" else "poster.png",
        )


def publish(assets, entries):
    """Publish completed files and merge the manifest with earlier variants."""
    with (TARGET / ".media.lock").open("a") as lock:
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


def build(args):
    font = font_path()
    selected = [args.only] if args.only else [*SCENES, "admin"]
    TARGET.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="media-build-", dir=TARGET) as temp:
        staging = Path(temp)
        assets = staging / "assets"
        assets.mkdir()
        entries = []
        if any(name in SCENES for name in selected):
            subprocess.run(["flutter", "pub", "get", "--enforce-lockfile"], cwd=ROOT, check=True)
        for name in selected:
            if name == "admin":
                variants = variants_for(ALL_VARIANTS, args.locale, args.theme)
                files = capture_admin(assets / "admin", variants, font)
                if len(files) != 2 * len(variants):
                    raise ValueError("Admin capture did not produce both screenshots for every variant.")
                entries.extend(file_entry(path, assets) for path in files)
            else:
                scene = SCENES[name]
                variants = variants_for(scene.variants, args.locale, args.theme)
                entries.extend(render_scene(name, scene, variants, font, staging, assets))
        publish(assets, entries)
    print(f"Wrote {len(entries)} media files. Manifest: {OUTPUT.relative_to(ROOT) / 'manifest.json'}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--only", choices=[*SCENES, "admin"], help="Generate one scene.")
    parser.add_argument("--locale", choices=[*LOCALES, "all"], help="Override the scene language.")
    parser.add_argument("--theme", choices=[*THEMES, "all"], help="Override the scene theme.")
    try:
        build(parser.parse_args())
    except (ValueError, OSError, RuntimeError, sqlite3.Error, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Media build failed: {error}\n")


if __name__ == "__main__":
    main()
