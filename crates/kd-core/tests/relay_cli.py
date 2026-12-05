"""Check real CLI relay sessions for ten seconds over QUIC and WebSocket.

Run after `cargo build -p kd-cli -p kd-server` with:
    python3 crates/kd-core/tests/relay_cli.py

All services run on loopback. The WebSocket scenario advertises a local silent
UDP socket to exercise QUIC fallback without changing client or server options.
"""

import copy
import http.server
import json
import os
import pathlib
import re
import signal
import socket
import subprocess
import tempfile
import threading
import time
import urllib.request


root = pathlib.Path(__file__).resolve().parents[3]
binaries = pathlib.Path(os.environ.get("CARGO_TARGET_DIR", root / "target")) / "debug"
logs = pathlib.Path(tempfile.mkdtemp(prefix="relay-cli-check-"))
print("logs=" + str(logs), flush=True)
processes = []


def spawn(name, argv, **kwargs):
    log = open(logs / (name + ".log"), "w")
    process = subprocess.Popen(argv, stdout=log, stderr=log, **kwargs)
    processes.append((process, log, name))
    return process


def wait_for(predicate, process, seconds=30):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        if process.poll() is not None:
            raise AssertionError(f"process exited with {process.returncode}")
        time.sleep(0.05)
    raise AssertionError("startup timed out")


def get_document(address):
    try:
        with urllib.request.urlopen(address + "/.well-known/kubedesk", timeout=1) as response:
            return json.load(response)
    except OSError:
        return None


def server_address():
    text = re.sub(r"\x1b\[[\d;]*m", "", (logs / "server.log").read_text())
    match = re.search(r"\bserver listening http=(127\.0\.0\.1:\d+)\b", text)
    return f"http://{match[1]}" if match else None


def stop(process, sig):
    if process.poll() is None:
        process.send_signal(sig)
        process.wait(timeout=10)
    assert process.returncode == 0, process.returncode


try:
    server = spawn("server", [str(binaries / "kubedesk-server"),
        "--data-dir", str(logs / "server-data"), "--http-listen", "127.0.0.1:0",
        "--quic-listen", "127.0.0.1:0", "--public-url", "http://127.0.0.1:0"],
        env={**os.environ, "RUST_LOG": "kd_server=info"})
    address = wait_for(server_address, server)
    document = wait_for(lambda: get_document(address), server)

    for name in ["quic", "ws"]:
        proxy = None
        blackhole = None
        discovery = address
        if name == "ws":
            blackhole = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            blackhole.bind(("127.0.0.1", 0))
            advertised = copy.deepcopy(document)
            advertised["quic"] = f"127.0.0.1:{blackhole.getsockname()[1]}"
            advertised["relay"]["quic"] = advertised["quic"]
            payload = json.dumps(advertised).encode()

            class Discovery(http.server.BaseHTTPRequestHandler):
                def do_GET(self):
                    assert self.path == "/.well-known/kubedesk", self.path
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(payload)))
                    self.end_headers()
                    self.wfile.write(payload)

                def log_message(self, *args):
                    pass

            proxy = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Discovery)
            threading.Thread(target=proxy.serve_forever, daemon=True).start()
            discovery = f"http://127.0.0.1:{proxy.server_port}"

        host = spawn(name + "-host", [str(binaries / "kubedesk"),
            "--data-dir", str(logs / (name + "-host-data")), "serve",
            "--server", discovery, "--id", "device-" + name,
            "--approve", "auto", "--pattern"])
        host_log = logs / (name + "-host.log")
        wait_for(lambda: "Hosting ID=" in host_log.read_text(), host)
        started = time.monotonic()
        result = subprocess.run([str(binaries / "kubedesk"),
            "--data-dir", str(logs / (name + "-viewer-data")), "connect", "device-" + name,
            "--server", discovery, "--path", "relay", "--duration", "15", "--json"],
            capture_output=True, text=True, timeout=45)
        elapsed = time.monotonic() - started
        (logs / (name + "-viewer.stdout")).write_text(result.stdout)
        (logs / (name + "-viewer.stderr")).write_text(result.stderr)
        assert result.returncode == 0, result.stderr
        rows = [json.loads(line) for line in result.stdout.splitlines()]
        summary = rows[-1]
        assert summary["type"] == "summary", summary
        expected = "relay-quic" if name == "quic" else "relay-ws"
        path = summary["path"]
        if isinstance(path, dict):
            path = path["path"]
        assert path == expected, summary
        counts = [row["received_frames"] for row in rows]
        assert counts[-1] >= 30, counts
        samples = [0, *counts[:-1]]
        assert sum(b > a for a, b in zip(samples, samples[1:])) >= 10, counts
        assert all(b >= a for a, b in zip(counts, counts[1:])), counts
        assert elapsed >= 10, elapsed
        wait_for(lambda: "Closed(Normal)" in host_log.read_text(), host)
        print(json.dumps({"transport": name, "elapsed_seconds": round(elapsed, 3),
            "received_per_sample": counts, "summary": summary}, ensure_ascii=False), flush=True)
        stop(host, signal.SIGINT)
        if proxy:
            proxy.shutdown()
            proxy.server_close()
        if blackhole:
            blackhole.close()
    stop(server, signal.SIGTERM)
    print("logs=" + str(logs), flush=True)
finally:
    for process, log, name in reversed(processes):
        if process.poll() is None:
            process.kill()
            process.wait(timeout=10)
        log.close()
