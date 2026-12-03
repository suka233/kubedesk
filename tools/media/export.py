"""Copy built variants to website and README media directories."""

import shutil
import tempfile
from contextlib import ExitStack
from pathlib import Path

from encode import GIF_LIMIT, GIF_MAX_WIDTH, probe
from scene import LOCALES


def published_variants(scene):
    for locale in LOCALES:
        themes = [theme for language, theme in scene.variants if language == locale]
        if themes:
            yield locale, "light" if "light" in themes else themes[0]


def export_plan(scenes, source, site, repo):
    """Resolve an export without modifying either destination."""
    copies = {}
    for scene in scenes:
        if scene.website.source_only:
            continue
        for locale, theme in published_variants(scene):
            suffix = ".en" if locale == "en" else ""
            for extension in scene.formats:
                name = f"{scene.website.slot}{suffix}.{extension}"
                path = source / scene.name / f"{locale}-{theme}" / scene.filename(extension)
                destinations = []
                if extension != "gif":
                    destinations.append(site / "public" / "media" / name)
                if extension in scene.readme:
                    destinations.append(repo / "docs" / "media" / name)
                for destination in destinations:
                    if destination in copies:
                        raise ValueError(f"Multiple scenes export {name}; select one with --only.")
                    copies[destination] = path, scene.canvas
    return copies


def export_media(scenes, source, site, repo):
    copies = export_plan(scenes, source, site, repo)
    checked = set()
    for path, canvas in copies.values():
        if path in checked:
            continue
        if not path.is_file():
            raise ValueError(f"Build {path.relative_to(source)} before exporting.")
        width, height, _ = probe(path)
        if path.suffix == ".gif":
            if width > GIF_MAX_WIDTH or path.stat().st_size > GIF_LIMIT:
                raise ValueError(f"Rebuild {path.relative_to(source)} to meet the README GIF limits.")
            valid_size = width * canvas.height == height * canvas.width
        else:
            valid_size = (width, height) == (canvas.width, canvas.height)
        if not valid_size:
            raise ValueError(f"Rebuild {path.relative_to(source)} for the declared website ratio and size.")
        checked.add(path)

    with ExitStack() as stack:
        directories = {}
        for destination in copies:
            parent = destination.parent
            if parent not in directories:
                parent.mkdir(parents=True, exist_ok=True)
                directory = stack.enter_context(tempfile.TemporaryDirectory(prefix=".media-export-", dir=parent))
                directories[parent] = Path(directory)
        for destination, (source_file, _) in copies.items():
            shutil.copy(source_file, directories[destination.parent] / destination.name)
        for destination in copies:
            (directories[destination.parent] / destination.name).replace(destination)
    return list(copies)
