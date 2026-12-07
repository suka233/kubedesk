"""Verify local TLS, one-time sign-in, and relay evidence without logging secrets."""

import base64
import json
import ssl
import sys
import time
from urllib.error import HTTPError
from urllib.request import HTTPSHandler, ProxyHandler, Request, build_opener


def retry(check):
    deadline = time.monotonic() + 90
    while True:
        try:
            return check()
        except OSError:
            if time.monotonic() >= deadline:
                raise
            time.sleep(1)


def verify_https(request, url, mode):
    assert retry(lambda: request("/healthz")).strip() == b"ok"
    discovery = json.loads(request("/.well-known/kubedesk"))
    assert ("tls_binding" in discovery) == (mode == "self-signed")
    host = url.removeprefix("https://")
    assert discovery["quic"] == discovery["relay"]["quic"] == f"{host}:443"
    assert discovery["ws"] == discovery["relay"]["ws"] == f"wss://{host}/kd/ws"
    assert b"<html" in request("/admin/").lower()
    print("Verified HTTPS /healthz, discovery, and the admin console.")


def verify_login(request, url, email):
    lines = sys.stdin.read().splitlines()
    assert len(lines) == 3 and lines[0] == f"Administrator created: {email}"
    assert lines[1].startswith("Password: ")
    password = lines[1].removeprefix("Password: ")
    assert len(password) == 43 and len(base64.urlsafe_b64decode(password + "=")) == 32
    prefix = f"Sign-in link: {url}/admin/#login="
    assert lines[2].startswith(prefix)
    payload = {"token": lines[2].removeprefix(prefix)}

    mode = json.loads(request("/api/v1/auth/admin-login-mode"))
    assert mode["mode"] == "qr"
    session = json.loads(request("/api/v1/auth/login-link", payload))
    assert session["user"]["admin_trusted"] is True
    user = json.loads(request("/api/v1/auth/me", access=session["access_token"]))
    assert user["username"] == email and user["role"] == "admin"
    assert user["admin_trusted"] is True and user["admin_login_link"] is True
    try:
        request("/api/v1/auth/login-link", payload)
    except HTTPError as error:
        assert error.code == 410
        assert json.load(error)["error"]["code"] == "login_link_used"
    else:
        raise AssertionError("The login link was accepted twice")
    print(json.dumps({"admin_trusted": True, "admin_login_link": True,
                      "regular_sign_in": "qr", "reuse_status": 410}))


def verify_frames():
    events = [json.loads(line) for line in sys.stdin if line.strip()]
    summaries = [event for event in events if event.get("type") == "summary"]
    assert len(summaries) == 1
    summary = summaries[0]
    assert summary["path"] in {"relay-quic", "relay-ws"}
    assert summary["received_frames"] > 0
    print(json.dumps(summary))


def main():
    command = sys.argv[1]
    if command == "frames":
        verify_frames()
        return

    url, ca_file = sys.argv[2:4]
    context = ssl.create_default_context(cafile=ca_file)
    opener = build_opener(ProxyHandler({}), HTTPSHandler(context=context))

    def request(path, data=None, access=None):
        headers = {}
        if data is not None:
            headers["Content-Type"] = "application/json"
            data = json.dumps(data).encode()
        if access is not None:
            headers["Authorization"] = f"Bearer {access}"
        with opener.open(Request(url + path, data, headers), timeout=3) as response:
            return response.read()

    if command == "root":
        sys.stdout.buffer.write(retry(lambda: request("/roots/0")))
    elif command == "ready":
        verify_https(request, url, sys.argv[4])
    elif command == "login":
        verify_login(request, url, sys.argv[4])
    else:
        raise ValueError("Unknown verification command")


if __name__ == "__main__":
    main()
