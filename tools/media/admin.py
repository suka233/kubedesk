"""Seed and capture browser pages on an isolated local Docker server."""

import base64
import hashlib
import http.client
import json
import os
import secrets
import sqlite3
import subprocess
import tempfile
import time
from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path


HERE = Path(__file__).resolve().parent
SERVER_IMAGE = "kubedesk-server:media"
PLATFORMS = {"windows": 1, "macos": 2, "linux": 3, "android": 4}
QR_CAPTURES = {"login-qr", "login-qr-approved", "login-qr-devices"}


def docker(*args, env=None):
    return subprocess.check_output(["docker", *args], text=True, env=env).strip()


def require_local_docker():
    endpoint = os.environ.get("DOCKER_HOST") if not os.environ.get("DOCKER_CONTEXT") else None
    if not endpoint:
        endpoint = docker("context", "inspect", "--format", '{{(index .Endpoints "docker").Host}}')
    if not endpoint.startswith("unix:///"):
        raise ValueError("Select a local Unix-socket Docker context for media capture.")


def wait_for_server(container):
    address = docker("port", container, "8080/tcp")
    host, port = address.rsplit(":", 1)
    if host != "127.0.0.1":
        raise ValueError("The demo server must publish its port on the loopback interface.")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        with closing(http.client.HTTPConnection(host, int(port), timeout=1)) as connection:
            try:
                connection.request("GET", "/healthz")
                if connection.getresponse().status == 200:
                    return f"http://{address}"
            except (OSError, http.client.HTTPException):
                pass
        time.sleep(0.25)
    subprocess.run(["docker", "logs", "--tail", "20", container], check=False)
    raise RuntimeError("The local demo container did not become ready.")


def seed_database(path, demo, locale, totp_key):
    """Populate the server's own migrated database while the container is stopped."""
    epoch = demo["epoch"]
    mia, leo = demo["people"]
    with closing(sqlite3.connect(path)) as db, db:
        db.execute("PRAGMA foreign_keys = ON")
        admin = db.execute("SELECT id FROM users WHERE role = 'admin'").fetchone()
        if admin is None:
            raise ValueError("Demo bootstrap did not create an administrator.")
        owners = {mia["username"]: admin[0], leo["username"]: "demo-leo"}
        db.execute(
            """UPDATE users SET username = ?, display_name = ?, created_at = ?,
               totp_secret = ?, totp_last_step = -1 WHERE id = ?""",
            (mia[locale], mia[locale], epoch, base64.b32encode(totp_key).decode(), admin[0]),
        )
        db.execute(
            """INSERT INTO users (id, username, password_hash, display_name, role, disabled, created_at)
               VALUES (?, ?, '', ?, 'user', 1, ?)
               ON CONFLICT(id) DO UPDATE SET username = excluded.username,
                 display_name = excluded.display_name""",
            (owners[leo["username"]], leo[locale], leo[locale], epoch),
        )
        db.execute("DELETE FROM audit_events")
        db.execute("DELETE FROM sessions")
        db.execute("DELETE FROM devices")
        keys = {}
        for offset, device in enumerate(demo["devices"]):
            device_id = device["id"]
            pending = device["platform"] == "linux"
            key = keys[device_id] = hashlib.sha256(device_id.encode()).digest()
            db.execute(
                """INSERT INTO devices
                   (id, pubkey, name, platform, created_at, last_seen_at, owner_id, pending_approval)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?)""",
                (
                    device_id, key, device[locale], PLATFORMS[device["platform"]], epoch,
                    epoch + (4 - offset) * 60_000,
                    None if pending else owners[device["owner"]], pending,
                ),
            )

        mac, windows, phone, server = (device["id"] for device in demo["devices"])
        sessions = [
            (mac, windows, mia, "direct", 12, 35_600_000),
            (windows, mac, leo, "relay", 8, 18_200_000),
            (phone, windows, mia, "direct", 4, 7_450_000),
        ]
        audit = [(
            "demo-approval", epoch, "device_registered", {"device_id": server}, server,
            {"pending_approval": True},
        )]
        for index, (source, target, person, route, minutes, byte_count) in enumerate(sessions, 1):
            session_id = f"demo-session-{index}"
            started = epoch + 600_000 * index
            ended = started + 60_000 * minutes
            user_id = owners[person["username"]]
            db.execute(
                """INSERT INTO sessions
                   (id, controller_device_id, controller_user_id, device_id, device_key,
                    controller_connection, device_connection, path, started_at, ended_at, bytes, confirmed)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)""",
                (session_id, source, user_id, target, keys[target], index, index + 3,
                 route, started, ended, byte_count),
            )
            actor = {"user_id": user_id, "username": person[locale]}
            audit.extend([
                (f"{session_id}-start", started, "session_start", actor, target,
                 {"session_id": session_id, "path": route}),
                (f"{session_id}-end", ended, "session_end", actor, target,
                 {"session_id": session_id, "path": route, "duration_ms": ended - started}),
            ])

        db.executemany(
            "INSERT INTO audit_events (id, at, type, actor, device_id, detail) VALUES (?, ?, ?, ?, ?, ?)",
            [(event_id, at, event, json.dumps(actor), device, json.dumps(detail))
             for event_id, at, event, actor, device, detail in audit],
        )

    started = datetime.fromtimestamp(epoch / 1000 + 117 * 60, timezone.utc)
    return [{
        "id": "demo-session-active",
        "controller": {"device_id": mac, "user": {"id": owners[mia["username"]], "username": mia[locale]}},
        "device_id": windows,
        "path": "direct",
        "started_at": started.isoformat(),
        "ended_at": None,
        "bytes": 4_200_000,
    }]


def capture_browser(output, schedule, font):
    require_local_docker()
    image = os.environ.get("KD_MEDIA_SERVER_IMAGE") or SERVER_IMAGE
    try:
        docker("image", "inspect", "--format", "{{.Id}}", image)
    except subprocess.CalledProcessError:
        raise ValueError(
            f"Local image {image!r} is missing. Build the server image as described in the media README."
        ) from None

    demo = json.loads(subprocess.check_output(["dart", str(HERE / "demo_data.dart")], text=True))
    schedules = {False: {}, True: {}}
    for locale, themes in schedule.items():
        for theme, scenes in themes.items():
            for scene, pages in scenes.items():
                for page in pages:
                    selection = schedules[page in QR_CAPTURES]
                    selection.setdefault(locale, {}).setdefault(theme, {}).setdefault(scene, []).append(page)
    if schedules[True] and demo["server"] not in {"server.desk.usekube.com", "example.com"}:
        raise ValueError("QR captures require a demonstration server address.")
    for qr_mode, selection in schedules.items():
        if selection:
            capture_server(output, selection, font, demo, image, qr_mode=qr_mode)


def capture_server(output, schedule, font, demo, image, *, qr_mode):
    name = f"media-console-{secrets.token_hex(6)}"
    password = secrets.token_urlsafe(24)
    totp_key = secrets.token_bytes(20)
    # Published traffic arrives from the Docker network, outside the QR server's allowed networks.
    allowlist = "127.0.0.1/32,::1/128" if qr_mode else "0.0.0.0/0,::/0"
    with tempfile.TemporaryDirectory(prefix="media-console-", dir=output.parent) as temp:
        try:
            docker(
                "run", "--detach", "--pull=never", "--name", name,
                "--publish", "127.0.0.1::8080/tcp", "--user", f"{os.getuid()}:{os.getgid()}",
                "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
                "--mount", f"type=bind,source={temp},target=/data",
                "--env", "KD_BOOTSTRAP_ADMIN", image,
                "--data-dir", "/data", "--http-listen", "0.0.0.0:8080", "--web-root", "/opt/web",
                "--public-url", f"https://{demo['server']}",
                "--admin-allowlist", allowlist,
                env={**os.environ, "KD_BOOTSTRAP_ADMIN": f"{demo['people'][0]['username']}:{password}"},
            )
            wait_for_server(name)
            docker("stop", "--time", "2", name)
            for locale, captures in schedule.items():
                active = seed_database(Path(temp) / "devices.sqlite3", demo, locale, totp_key)
                docker("start", name)
                origin = wait_for_server(name)
                subprocess.run(
                    ["node", str(HERE / "admin.mjs")], check=True, text=True,
                    input=json.dumps({
                        "origin": origin,
                        "locale": locale,
                        "captures": captures,
                        "qrMode": qr_mode,
                        "server": demo["server"],
                        "username": demo["people"][0][locale],
                        "password": password,
                        "totpKey": totp_key.hex(),
                        "epoch": demo["epoch"],
                        "output": str(output),
                        "font": str(font),
                        "devices": demo["devices"],
                        "active": active,
                    }),
                )
                docker("stop", "--time", "2", name)
        finally:
            subprocess.run(
                ["docker", "rm", "--force", "--volumes", name],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False,
            )
