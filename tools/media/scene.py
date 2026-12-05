"""Discover scene declarations and their publication settings."""

import json
import re
from dataclasses import dataclass
from pathlib import Path

from encode import DEFAULT_FORMATS, FORMATS, Canvas, GifSettings, WebpSettings


LOCALES = ("zh", "en")
THEMES = ("light", "dark")


@dataclass(frozen=True)
class Website:
    slot: str
    ratio: str
    canvas: Canvas
    source_only: bool


@dataclass(frozen=True)
class Scene:
    name: str
    variants: tuple[tuple[str, str], ...]
    formats: tuple[str, ...]
    website: Website
    readme: tuple[str, ...]
    still: str
    app: str | None
    source: str | None
    template: Path | None
    command: tuple[str, ...]
    captures: tuple[str, ...]
    browser_dependencies: tuple[str, ...]
    gif: GifSettings
    webp: WebpSettings

    @property
    def canvas(self):
        return None if self.website.source_only else self.website.canvas

    def filename(self, extension):
        return self.still if extension == "png" else f"{self.name}.{extension}"


def identifier(value):
    return isinstance(value, str) and re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", value) is not None


def website_settings(data, formats):
    slot, ratio, width, height = (data[key] for key in ("slot", "ratio", "width", "height"))
    fit, color = data["fit"], data.get("pad_color")
    source_only = data.get("source_only", False)
    if not identifier(slot) or type(source_only) is not bool:
        raise ValueError("Set a website slot name and a boolean source_only flag.")
    match = re.fullmatch(r"([1-9][0-9]*):([1-9][0-9]*)", ratio)
    if (
        not match or type(width) is not int or type(height) is not int or width <= 0 or height <= 0
        or width * int(match[2]) != height * int(match[1])
    ):
        raise ValueError("Website dimensions must be positive integers matching the declared ratio.")
    if fit not in ("crop", "pad") or (fit == "pad" and not re.fullmatch(r"#[0-9a-fA-F]{6}", color or "")):
        raise ValueError("Use crop or pad for fit, with a #RRGGBB pad_color for padding.")
    videos = {"mp4", "webm"}.intersection(formats)
    if videos and not source_only and ("png" not in formats or width % 2 or height % 2):
        raise ValueError("Website videos need even dimensions and a PNG poster.")
    return Website(slot, ratio, Canvas(width, height, fit, color), source_only)


def read_scene(path, root):
    data = json.loads(path.read_text(encoding="utf-8"))
    name = path.stem
    app, source = data.get("app"), data.get("source")
    template = root / data["template"] if "template" in data else None
    command = data.get("command", [])
    captures = tuple(data.get("captures", []))
    browser_dependencies = data.get("browser_dependencies", [])
    variants = tuple(tuple(pair) for pair in data["variants"])
    formats = tuple(data.get("formats", ["png"] if captures else DEFAULT_FORMATS))
    still = data.get("still", "poster.png")
    readme = tuple(data.get("readme", []))

    if not identifier(name) or sum(map(bool, (app, command, captures))) != 1:
        raise ValueError("Set one capture method: app, command, or captures.")
    if app and app not in ("desktop", "mobile"):
        raise ValueError("Use desktop or mobile for a Flutter app.")
    if source is not None and (not app or not identifier(source)):
        raise ValueError("A source must name a Flutter recording in the same app.")
    if not isinstance(command, list) or any(not isinstance(token, str) or not token for token in command):
        raise ValueError("List the recorder command and its arguments as strings.")
    if (not isinstance(browser_dependencies, list) or (browser_dependencies and not app)
            or any(not identifier(name) for name in browser_dependencies)
            or len(set(browser_dependencies)) != len(browser_dependencies)):
        raise ValueError("List distinct browser scene names in a Flutter scene's browser_dependencies.")
    if not variants or len(set(variants)) != len(variants) or any(
        len(pair) != 2 or pair[0] not in LOCALES or pair[1] not in THEMES for pair in variants
    ):
        raise ValueError("List distinct language and theme pairs in variants.")
    if not formats or len(set(formats)) != len(formats) or any(fmt not in FORMATS for fmt in formats):
        raise ValueError("List distinct supported output formats.")
    gif = GifSettings(**data.get("gif", {}))
    if "gif" in data and "gif" not in formats:
        raise ValueError("GIF settings require gif in formats.")
    webp = WebpSettings(**data.get("webp", {}))
    if "webp" in data and "webp" not in formats:
        raise ValueError("WebP settings require webp in formats.")
    if not re.fullmatch(r"[a-z0-9-]+\.png", still):
        raise ValueError("The still filename must be a PNG basename.")
    if captures and (
        formats != ("png",) or still.removesuffix(".png") not in captures
        or any(not identifier(page) for page in captures) or len(set(captures)) != len(captures)
    ):
        raise ValueError("Browser scenes must name their PNG captures and select one as still.")
    if any(fmt not in ("gif", "png", "webp") or fmt not in formats for fmt in readme) or len(set(readme)) != len(readme):
        raise ValueError("README formats must be a subset of the scene's GIF, PNG and WebP outputs.")
    website = website_settings(data["website"], formats)
    if website.source_only and readme:
        raise ValueError("A source-only scene supplies frames for another scene's export.")
    if not website.source_only and not {"mp4", "webm", "png"}.intersection(formats):
        raise ValueError("Website exports require an MP4, WebM, or PNG.")
    return Scene(
        name, variants, formats, website, readme, still, app, source, template, tuple(command),
        captures, tuple(browser_dependencies), gif, webp,
    )


def discover_scenes(directory, root):
    scenes = {}
    for path in sorted(directory.glob("*.json")):
        try:
            scene = read_scene(path, root)
        except (KeyError, TypeError, ValueError) as error:
            raise ValueError(f"{path.name}: {error}") from error
        scenes[scene.name] = scene
    for scene in scenes.values():
        for dependency in scene.browser_dependencies:
            if dependency not in scenes or not scenes[dependency].captures:
                raise ValueError(f"{scene.name}.json: {dependency!r} must name a browser capture scene.")
    return scenes
