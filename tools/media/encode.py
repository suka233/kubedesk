"""Encode offscreen frames with FFmpeg and describe the outputs."""

import argparse
import hashlib
import json
import shutil
import subprocess
import tempfile
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path


GIF_LIMIT = 3_000_000
FRAME_PATTERN = "frame-%06d.png"
FORMATS = ("gif", "mp4", "webm", "png")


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


def video_args(frames, output):
    """Use hardware H.264 on macOS and VP9 for WebM."""
    if output.suffix == ".mp4":
        codec = [
            "-c:v", "h264_videotoolbox", "-allow_sw", "0",
            "-b:v", "4M", "-movflags", "+faststart",
        ]
    elif output.suffix == ".webm":
        codec = ["-c:v", "libvpx-vp9", "-crf", "30", "-b:v", "0", "-row-mt", "1"]
    else:
        raise ValueError(f"Unsupported video format: {output.suffix}")
    return [
        *frames.input_args(), "-an", "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2",
        "-pix_fmt", "yuv420p", *codec, "-map_metadata", "-1", str(output),
    ]


def gif_args(frames, output, fps, width, height):
    filters = (
        f"[0:v]fps={fps}:round=up:start_time=0,scale={width}:{height}:flags=lanczos,split[frames][colors];"
        "[colors]palettegen=stats_mode=diff[palette];"
        "[frames][palette]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle"
    )
    return [*frames.input_args(), "-filter_complex", filters, "-an", "-loop", "0", str(output)]


def gif_variants(fps, width, height):
    yield fps, width, height
    while fps > 1:
        fps = max(1, fps * 2 // 3)
        yield fps, width, height
    while width > 1 or height > 1:
        width, height = max(1, width * 3 // 4), max(1, height * 3 // 4)
        yield fps, width, height


def encode_gif(frames, output, limit=GIF_LIMIT):
    width, height, _ = probe(frames.frame(0))
    for fps, gif_width, gif_height in gif_variants(frames.fps, width, height):
        ffmpeg(*gif_args(frames, output, fps, gif_width, gif_height))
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


def encode_media(frames, directory, root, name, formats=FORMATS, *, still="poster.png"):
    directory.mkdir(parents=True, exist_ok=True)
    for extension in formats:
        output = directory / (still if extension == "png" else f"{name}.{extension}")
        adjustment = None
        if extension == "png":
            shutil.copyfile(frames.frame(frames.poster), output)
        elif extension == "gif":
            adjustment = encode_gif(frames, output)
        else:
            ffmpeg(*video_args(frames, output))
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
