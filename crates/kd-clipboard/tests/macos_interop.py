"""Opt-in native test. Replaces the system clipboard and requires Xcode tools."""
from pathlib import Path
import queue
import struct
import subprocess
import sys
import tempfile
import threading
import zlib


def main():
    if sys.platform != "darwin":
        raise SystemExit("this test requires macOS")
    repository = Path(__file__).resolve().parents[3]
    subprocess.run(["cargo", "build", "-p", "kd-clipboard", "--example", "clip_demo"], cwd=repository, check=True)
    binary = repository / "target/debug/examples/clip_demo"
    consumer = Path(__file__).with_name("macos_consumer.swift")
    with tempfile.TemporaryDirectory(prefix="clipboard-interop-") as temporary:
        root = Path(temporary)
        source = root / "source"
        (source / "子目录").mkdir(parents=True)
        (source / "中文验证.txt").write_text("剪贴板延迟传输验证\n", encoding="utf-8")
        (source / "子目录/数据.bin").write_bytes(bytes(range(256)) * 4)
        process = subprocess.Popen([str(binary), "put-files-deferred", str(source)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        lines, messages = [], queue.Queue()

        def collect():
            for line in process.stdout:
                lines.append(line)
                messages.put(line)

        reader = threading.Thread(target=collect, daemon=True)
        reader.start()
        try:
            while "Ready." not in messages.get(timeout=30):
                pass
            assert not any("fetch index=" in line for line in lines), "files were fetched before consumption"
            subprocess.run(["swift", str(consumer), str(source)], check=True, timeout=45)
            subprocess.run(["swift", str(consumer), str(source)], check=True, timeout=45)
            assert sum("fetch index=" in line for line in lines) == 2, "provider cache did not prevent repeated downloads"
            print("".join(lines), end="")
        finally:
            process.stdin.write("\n")
            process.stdin.flush()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
            reader.join(timeout=1)
        assert process.returncode == 0

        def chunk(kind, data):
            return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

        png = root / "image.png"
        png.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 2, 2, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress((b"\0" + b"\x12\x34\x56\xff" * 2) * 2)) + chunk(b"IEND", b""))
        subprocess.run([str(binary), "put-image", str(png)], check=True, timeout=15)
        subprocess.run(["swift", str(consumer), "image"], check=True, timeout=45)
        snapshot = subprocess.check_output([str(binary), "dump"], text=True, timeout=15)
        assert "Image: PNG" in snapshot and "Files:" not in snapshot
        print(snapshot, end="")


if __name__ == "__main__":
    main()
