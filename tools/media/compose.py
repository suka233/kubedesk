"""Put a transparent device frame around a clip or place two clips side by side."""

import argparse
import json
import subprocess
import tempfile
from dataclasses import dataclass
from pathlib import Path
from xml.etree import ElementTree

from encode import FRAME_PATTERN, Frames, ffmpeg, new_output, probe


@dataclass(frozen=True)
class Screen:
    x: int
    y: int
    width: int
    height: int

    def validate(self, canvas_width, canvas_height):
        if (
            any(type(value) is not int for value in (self.x, self.y, self.width, self.height))
            or self.x < 0 or self.y < 0 or self.width <= 0 or self.height <= 0
            or self.x + self.width > canvas_width or self.y + self.height > canvas_height
        ):
            raise ValueError("The screen must be a positive pixel rectangle inside the template.")


def open_template(path):
    data = json.loads(path.read_text(encoding="utf-8"))
    image = path.parent / data["image"]
    if image.suffix.lower() not in (".png", ".svg"):
        raise ValueError("Template image must be PNG or SVG.")
    return image, Screen(**data["screen"])


def svg_size(path):
    root = ElementTree.parse(path).getroot()
    try:
        width, height = (int(root.attrib[key].removesuffix("px")) for key in ("width", "height"))
    except (KeyError, ValueError):
        raise ValueError("Set positive integer width and height on the SVG root.") from None
    if width <= 0 or height <= 0:
        raise ValueError("Set positive integer width and height on the SVG root.")
    return width, height


def frame_filters(screen, canvas_width, canvas_height):
    screen.validate(canvas_width, canvas_height)
    return (
        f"[0:v]scale={screen.width}:{screen.height}:force_original_aspect_ratio=decrease,"
        f"pad={screen.width}:{screen.height}:(ow-iw)/2:(oh-ih)/2:black,setsar=1,format=rgba,"
        f"pad={canvas_width}:{canvas_height}:{screen.x}:{screen.y}:black@0[canvas];"
        "[1:v]format=rgba[frame];[canvas][frame]overlay=format=auto[out]"
    )


def write_frames(output, fps, inputs, filters, poster=0):
    with new_output(output) as staged:
        ffmpeg(
            *inputs, "-filter_complex", filters, "-map", "[out]", "-an", "-start_number", "0",
            str(staged / FRAME_PATTERN),
        )
        count = len(list(staged.glob("frame-*.png")))
        if count == 0:
            raise ValueError("The composition produced no frames.")
        Frames(staged, fps, count, poster).write()
    return Frames(output, fps, count, poster)


def frame_clip(frames, template, output):
    image, screen = open_template(template)
    with tempfile.TemporaryDirectory(prefix="media-template-") as temp:
        if image.suffix.lower() == ".svg":
            width, height = svg_size(image)
            screen.validate(width, height)
            raster = Path(temp) / "frame.png"
            subprocess.run([
                "node", str(Path(__file__).with_name("rasterize.mjs")),
                str(image), str(raster), str(width), str(height),
            ], check=True)
            image = raster
        width, height, _ = probe(image)
        return write_frames(
            output, frames.fps, [*frames.input_args(), "-i", str(image)],
            frame_filters(screen, width, height), frames.poster,
        )


def side_by_side(left, right, output, *, height, fps):
    if height <= 0 or fps <= 0:
        raise ValueError("Height and FPS must be positive.")
    inputs = []
    for path in (left, right):
        inputs.extend(Frames.read(path).input_args() if path.is_dir() else ["-i", str(path)])
    fit = f"setpts=PTS-STARTPTS,fps={fps},scale=-1:{height},setsar=1,format=rgba"
    filters = f"[0:v]{fit}[left];[1:v]{fit}[right];[left][right]hstack=shortest=1[out]"
    return write_frames(output, fps, inputs, filters)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    frame = commands.add_parser("frame", help="Overlay a PNG or SVG frame on a PNG sequence.")
    frame.add_argument("frames", type=Path)
    frame.add_argument("--template", type=Path, required=True)
    frame.add_argument("--output", type=Path, required=True)
    pair = commands.add_parser("side-by-side", help="Pair two videos or PNG sequences.")
    pair.add_argument("left", type=Path)
    pair.add_argument("right", type=Path)
    pair.add_argument("--height", type=int, default=720)
    pair.add_argument("--fps", type=int, default=30)
    pair.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.command == "frame":
            frame_clip(Frames.read(args.frames), args.template, args.output)
        else:
            side_by_side(args.left, args.right, args.output, height=args.height, fps=args.fps)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
