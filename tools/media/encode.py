"""Encode offscreen frames with FFmpeg and describe the outputs."""

import argparse
import hashlib
import json
import math
import shutil
import subprocess
import tempfile
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path


GIF_LIMIT = 3_000_000
GIF_MAX_WIDTH = 960
FRAME_PATTERN = "frame-%06d.png"
FORMATS = ("gif", "mp4", "webm", "png")


@dataclass(frozen=True)
class GifSettings:
    """Scene limits for frame-rate and size adjustments."""

    min_fps: int = 1
    max_width: int = GIF_MAX_WIDTH
    max_bytes: int = GIF_LIMIT

    def __post_init__(self):
        if any(type(value) is not int or value < 1 for value in (
            self.min_fps, self.max_width, self.max_bytes,
        )):
            raise ValueError("GIF min_fps, max_width and max_bytes must be positive integers.")


@contextmanager
def new_output(destination):
    """Publish a new output directory once all its files are ready."""
    destination.parent.mkdir(parents=True, exist_ok=True)
    if destination.exists() and any(destination.iterdir()):
        raise ValueError(f"Output directory must be empty: {destination}")
    with tempfile.TemporaryDirectory(prefix="media-output-", dir=destination.parent) as temp:
        staged = Path(temp) / "output"
        staged.mkdir()
        yield staged
        staged.replace(destination)


@dataclass(frozen=True)
class Frames:
    directory: Path
    fps: int
    count: int
    poster: int = 0

    @classmethod
    def read(cls, directory):
        metadata = json.loads((directory / "frames.json").read_text())
        fps, count, poster = (metadata[key] for key in ("fps", "frames", "poster"))
        if (
            any(type(value) is not int for value in (fps, count, poster))
            or fps <= 0 or count <= 0 or not 0 <= poster < count
        ):
            raise ValueError(f"Invalid frame metadata in {directory / 'frames.json'}.")
        frames = cls(directory, fps, count, poster)
        for index in range(count):
            if not frames.frame(index).is_file():
                raise ValueError(f"Missing frame: {frames.frame(index)}")
        return frames

    def write(self):
        (self.directory / "frames.json").write_text(json.dumps({
            "fps": self.fps, "frames": self.count, "poster": self.poster,
        }) + "\n")

    def frame(self, index):
        return self.directory / (FRAME_PATTERN % index)

    def input_args(self):
        return [
            "-framerate", str(self.fps), "-start_number", "0", "-start_number_range", "1",
            "-t", f"{self.count / self.fps:.9f}", "-i", str(self.directory / FRAME_PATTERN),
        ]


@dataclass(frozen=True)
class Canvas:
    """Fit square-pixel source frames to a declared output size."""

    width: int
    height: int
    fit: str
    pad_color: str | None

    def filters(self):
        fill = "increase" if self.fit == "crop" else "decrease"
        if self.fit == "crop":
            finish = f"crop={self.width}:{self.height}"
        else:
            color = self.pad_color.removeprefix("#")
            finish = f"pad={self.width}:{self.height}:(ow-iw)/2:(oh-ih)/2:color=0x{color}"
        return (
            f"format=rgba,scale={self.width}:{self.height}:flags=lanczos:"
            f"force_original_aspect_ratio={fill},{finish},setsar=1"
        )


def ffmpeg(*args):
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin", "-y",
        "-filter_threads", "2", "-filter_complex_threads", "2", *args,
    ], check=True)


def probe(path):
    result = subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0",
        "-show_entries", "stream=width,height:format=duration", "-of", "json", str(path),
    ], text=True)
    metadata = json.loads(result)
    stream = metadata["streams"][0]
    duration = metadata["format"].get("duration", "N/A")
    return stream["width"], stream["height"], None if duration == "N/A" else float(duration)


def file_entry(path, root):
    width, height, duration = probe(path)
    with path.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    return {
        "file": path.relative_to(root).as_posix(),
        "width": width,
        "height": height,
        "duration_seconds": 0.0 if path.suffix == ".png" else duration,
        "bytes": path.stat().st_size,
        "sha256": digest,
    }


def write_manifest(path, entries):
    path.write_text(json.dumps(
        {"files": sorted(entries, key=lambda entry: entry["file"])},
        indent=2,
        ensure_ascii=False,
    ) + "\n", encoding="utf-8")


def video_args(frames, output, canvas=None):
    """Encode reproducible H.264 MP4 or VP9 WebM from square-pixel PNG frames."""
    if output.suffix == ".mp4":
        codec = [
            "-c:v", "libx264", "-preset", "medium", "-crf", "22", "-threads:v", "1",
            "-x264-params", "lookahead-threads=1:sliced-threads=0",
            "-flags:v", "+bitexact", "-fflags", "+bitexact", "-movflags", "+faststart",
        ]
    elif output.suffix == ".webm":
        codec = ["-c:v", "libvpx-vp9", "-crf", "30", "-b:v", "0", "-row-mt", "1"]
    else:
        raise ValueError(f"Unsupported video format: {output.suffix}")
    filters = canvas.filters() if canvas else "pad=ceil(iw/2)*2:ceil(ih/2)*2"
    return [
        *frames.input_args(), "-an", "-vf", filters,
        "-pix_fmt", "yuv420p", *codec, "-map_metadata", "-1", str(output),
    ]


def gif_args(frames, output, fps, width, height, canvas=None):
    fit = f"{canvas.filters()}," if canvas else ""
    filters = (
        f"[0:v]fps={fps}:round=up:start_time=0,{fit}"
        f"scale={width}:{height}:flags=lanczos,split[frames][colors];"
        "[colors]palettegen=stats_mode=diff[palette];"
        "[frames][palette]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle"
    )
    return [*frames.input_args(), "-filter_complex", filters, "-an", "-loop", "0", str(output)]


def gif_variants(fps, width, height, *, exact_ratio=False, max_width=GIF_MAX_WIDTH, min_fps=1):
    if min_fps > fps:
        raise ValueError(f"GIF minimum of {min_fps} fps exceeds the recording's {fps} fps.")
    divisor = math.gcd(width, height)
    step_width, step_height = (width // divisor, height // divisor) if exact_ratio else (1, 1)
    columns, rows = width // step_width, height // step_height
    capped = min(columns, max_width // step_width)
    if capped == 0:
        raise ValueError("The GIF ratio cannot fit within the width limit.")
    columns, rows = capped, max(1, rows * capped // columns)
    yield fps, columns * step_width, rows * step_height
    while fps > min_fps:
        fps = max(min_fps, fps * 2 // 3)
        yield fps, columns * step_width, rows * step_height
    while columns > 1 or rows > 1:
        columns, rows = max(1, columns * 3 // 4), max(1, rows * 3 // 4)
        yield fps, columns * step_width, rows * step_height


def encode_gif(frames, output, limit=GIF_LIMIT, canvas=None, *, max_width=GIF_MAX_WIDTH, min_fps=1):
    width, height = (canvas.width, canvas.height) if canvas else probe(frames.frame(0))[:2]
    variants = gif_variants(
        frames.fps, width, height, exact_ratio=canvas is not None,
        max_width=max_width, min_fps=min_fps,
    )
    for fps, gif_width, gif_height in variants:
        ffmpeg(*gif_args(frames, output, fps, gif_width, gif_height, canvas))
        if output.stat().st_size <= limit:
            if (fps, gif_width, gif_height) == (frames.fps, width, height):
                return None
            adjustment = {
                "from": {"fps": frames.fps, "width": width, "height": height},
                "to": {"fps": fps, "width": gif_width, "height": gif_height},
                "limit_bytes": limit,
            }
            print(f"GIF {output.name}: {width}x{height} at {frames.fps} fps"
                  f" → {gif_width}x{gif_height} at {fps} fps ({output.stat().st_size} bytes)")
            return adjustment
    output.unlink()
    raise ValueError(f"{output.name} cannot meet the {limit}-byte GIF limit.")


def encode_still(source, output, canvas=None):
    if canvas:
        ffmpeg("-i", str(source), "-vf", canvas.filters(), "-frames:v", "1", str(output))
    else:
        shutil.copyfile(source, output)


def encode_media(
    frames, directory, root, name, formats=FORMATS, *, still="poster.png", canvas=None,
    gif=GifSettings(),
):
    directory.mkdir(parents=True, exist_ok=True)
    for extension in formats:
        output = directory / (still if extension == "png" else f"{name}.{extension}")
        adjustment = None
        if extension == "png":
            encode_still(frames.frame(frames.poster), output, canvas)
        elif extension == "gif":
            adjustment = encode_gif(
                frames, output, limit=gif.max_bytes, canvas=canvas,
                max_width=gif.max_width, min_fps=gif.min_fps,
            )
        else:
            ffmpeg(*video_args(frames, output, canvas))
        entry = file_entry(output, root)
        if adjustment:
            entry["gif_adjustment"] = adjustment
        yield entry


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("frames", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--formats", nargs="+", choices=FORMATS, default=FORMATS)
    args = parser.parse_args()
    try:
        frames = Frames.read(args.frames)
        with new_output(args.output) as output:
            entries = encode_media(frames, output, output, args.frames.resolve().name, args.formats)
            write_manifest(output / "manifest.json", entries)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
