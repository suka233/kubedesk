"""Regenerate the synthetic AV1 decoder fixture with an installed SVT-AV1 CLI."""

from pathlib import Path
import subprocess
import tempfile


def frame(index):
    y = bytes(
        32 + ((x // 8 + row // 8 + index) % 4) * 48
        for row in range(64)
        for x in range(64)
    )
    return y + bytes([96 + index * 4]) * 1024 + bytes([160 - index * 4]) * 1024


with tempfile.TemporaryDirectory() as directory:
    source = Path(directory) / "source.yuv"
    source.write_bytes(b"".join(frame(index) for index in range(4)))
    subprocess.run(
        [
            "SvtAv1EncApp", "-i", str(source), "-b",
            str(Path(__file__).with_name("screen-av1.ivf")),
            "-w", "64", "-h", "64", "-n", "4", "--fps-num", "30",
            "--fps-denom", "1", "--preset", "12", "--crf", "18",
            "--pred-struct", "1", "--lookahead", "0", "--enable-tf", "0",
            "--keyint", "120", "--lp", "1", "--color-primaries", "1",
            "--transfer-characteristics", "1", "--matrix-coefficients", "1",
            "--color-range", "0", "--progress", "0",
        ],
        check=True,
    )
