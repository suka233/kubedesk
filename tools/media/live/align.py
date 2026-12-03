"""Use matching flashes from a shared clock to align two recorded timelines."""

import json
import subprocess
from pathlib import Path

from encode import ffmpeg


class AlignmentError(ValueError):
    """The recordings lack a stable shared timeline."""


def marker_frames(pixels):
    onsets = []
    length = 0
    for frame, (red, green, blue) in enumerate(zip(pixels[::3], pixels[1::3], pixels[2::3])):
        length = length + 1 if red > 180 and green < 100 and blue > 180 else 0
        if length == 2:
            onsets.append(frame - 1)
    return onsets


def cuts(left, right, offsets, lead_frames):
    if len(left) != len(offsets) or len(right) != len(offsets):
        raise AlignmentError(f"Expected {len(offsets)} synchronization flashes. Found {left} and {right}.")
    left_origins = [index - offset for index, offset in zip(left, offsets)]
    right_origins = [index - offset for index, offset in zip(right, offsets)]
    deltas = [r - l for l, r in zip(left, right)]
    shift = (min(deltas) + max(deltas)) // 2
    residual = max(abs(delta - shift) for delta in deltas)
    drift = max(max(values) - min(values) for values in (left_origins, right_origins))
    if residual > 1 or drift > 2:
        raise AlignmentError(f"Unstable recording clocks. Flash offsets are {deltas}, timeline spread is {drift} frames.")
    left_start = (min(left_origins) + max(left_origins)) // 2 + lead_frames
    return left_start, left_start + shift, residual


def measure(path):
    probe = subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0", "-count_packets",
        "-show_entries", "stream=nb_read_packets:format=duration", "-of", "json", str(path),
    ])
    result = json.loads(probe)
    duration = float(result["format"]["duration"])
    count = int(result["streams"][0]["nb_read_packets"])
    return {"duration": duration, "frames": count, "fps": round(count / duration, 3)}


def align(work, config):
    sources = [work / "controller.webm", work / "desktop.mkv"]
    fps, width, height = (config[key] for key in ("fps", "width", "height"))
    normalize = f"fps={fps}:start_time=0"
    marker = f"crop=8:8:{width - 20}:{height - 20},scale=1:1,format=rgb24"
    starts = []
    for source in sources:
        rgb = subprocess.check_output([
            "ffmpeg", "-v", "error", "-nostdin", "-filter_threads", "2", "-i", str(source),
            "-an", "-vf", f"{normalize},{marker}", "-f", "rawvideo", "-",
        ])
        starts.append(marker_frames(rgb))
    offsets = [offset * fps // 1000 for offset in config["timing"]["offsets"]]
    begin_left, begin_right, residual = cuts(*starts, offsets, config["lead"] * fps // 1000)
    count = config["duration"] * fps // 1000
    print(json.dumps({
        "locale": config["locale"], "markerFrames": starts, "trimFrames": [begin_left, begin_right],
        "maxMarkerResidualFrames": residual, "controller": measure(sources[0]), "desktop": measure(sources[1]),
    }))

    labels = ("网页控制端", "被控端屏幕") if config["locale"] == "zh" else ("Web controller", "Controlled desktop")
    outputs = []
    for source, begin, label in zip(sources, (begin_left, begin_right), labels):
        output = Path(work, f"{source.stem}-aligned.mkv")
        filters = (
            f"{normalize},trim=start_frame={begin}:end_frame={begin + count},setpts=PTS-STARTPTS,"
            f"crop={width}:{height - 32}:0:0,pad=960:1080:16:80:color=0x101827,setsar=1,"
            f"drawtext=font=Noto Sans CJK SC:text={label}:x=16:y=24:fontsize=31:fontcolor=0xeaf0f7"
        )
        ffmpeg("-i", str(source), "-an", "-vf", filters, "-c:v", "ffv1", "-threads:v", "2", str(output))
        outputs.append(output)
    return outputs
