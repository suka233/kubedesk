"""Drive the CLI and observe X11 inside a private Docker network."""

import contextlib
import json
import math
import re
import struct
import subprocess
import threading
import time
import uuid

IMAGE = "kubedesk-collab-test:local"
SERVER = "http://server:8080"
PASSWORD = "collaboration-test-password"
HOST = "collaboration-host"
TONES = {"a": 400, "b": 650, "c": 1050, "host": 1500}
WAV = "call.wav"
HOST_LOG = "host.log"

ALLOW_VOICE = """
import json
import os
from urllib.request import Request, urlopen

root = 'http://127.0.0.1:8080/api/v1'
username, password = os.environ['KD_BOOTSTRAP_ADMIN'].split(':', 1)

def call(path, method='GET', body=None, token=None):
    headers = {'Content-Type': 'application/json'}
    if token:
        headers['Authorization'] = f'Bearer {token}'
    with urlopen(Request(root + path, method=method, headers=headers,
                         data=None if body is None else json.dumps(body).encode()), timeout=5) as reply:
        return json.load(reply)

token = call('/auth/login', 'POST', {'username': username, 'password': password})['access_token']
policy = call('/policies/global', token=token)
policy['permissions']['voice'] = True
assert call('/policies/global', 'PUT', policy, token)['permissions']['voice']
"""

DESKTOP = """
Xvfb :99 -screen 0 1280x800x24 -nolisten tcp >/tmp/xvfb.log 2>&1 &
for attempt in $(seq 1 100); do
    if xdpyinfo >/dev/null 2>&1; then exec "$@"; fi
    sleep 0.05
done
cat /tmp/xvfb.log >&2
exit 1
"""


def docker(*args, **options):
    return subprocess.run(
        ("docker", *args), text=True, check=True, timeout=12, **options
    )


def wait_for(condition, description, timeout=8):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = condition()
        if value:
            return value
        time.sleep(0.015)
    raise AssertionError(f"timed out waiting for {description}")


class Output:
    def __init__(self, *args, parse=lambda line: line, stdin=False):
        self.lines = []
        self.process = subprocess.Popen(
            ("docker", "exec", *(("-i",) if stdin else ()), *args),
            stdin=subprocess.PIPE if stdin else subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            bufsize=1,
        )

        def read():
            for line in self.process.stdout:
                self.lines.append((time.monotonic(), parse(line.rstrip())))

        threading.Thread(target=read, daemon=True).start()

    def wait(self, predicate, description, after=0, timeout=8):
        def find():
            for at, line in tuple(self.lines):
                if at >= after and predicate(line):
                    return line
            if self.process.poll() is not None:
                raise AssertionError(f"process exited {self.process.returncode}: {description}")
            return None

        return wait_for(find, description, timeout)

    def stop(self):
        if self.process.stdin and not self.process.stdin.closed:
            self.process.stdin.close()
        if self.process.poll() is None:
            self.process.terminate()
        with contextlib.suppress(subprocess.TimeoutExpired, ProcessLookupError):
            self.process.wait(timeout=2)


class Viewer(Output):
    def __init__(self, container, label, legacy=False, view_only=False, tone=None):
        self.seq = 0
        args = (
            container, "kubedesk", "--data-dir", f"/tmp/viewer-{label}", "connect", HOST,
            "--server", SERVER, "--path", "relay", "--password", PASSWORD,
            "--collab-script", "-", "--device-name", label,
        )
        super().__init__(*args, *(("--legacy-presence",) if legacy else ()),
                         *(("--view-only",) if view_only else ()),
                         *(("--voice-tone", str(tone), "--voice-output", WAV) if tone else ()),
                         parse=json.loads, stdin=True)
        self.ready = self.event("ready", lambda _: True)
        assert self.ready["collaboration"] == (not legacy)

    def event(self, kind, predicate, after=0):
        return self.wait(
            lambda line: line["event"] == kind and predicate(line["data"]),
            f"{kind} event",
            after,
        )["data"]

    def state(self, predicate, after=0):
        return self.event("presence", predicate, after)

    def participant(self, name, after=0):
        state = self.state(
            lambda state: any(p["display_name"] == name for p in state["participants"]), after
        )
        return next(p["id"] for p in state["participants"] if p["display_name"] == name)

    def queue(self, op, **arguments):
        self.seq += 1
        self.process.stdin.write(json.dumps({"id": self.seq, "op": op, **arguments}) + "\n")
        self.process.stdin.flush()
        return self.seq

    def command(self, op, ok=True, **arguments):
        request = self.queue(op, **arguments)
        reply = self.event("result", lambda data: data["id"] == request)
        assert reply["ok"] == ok, f"{op}: {reply}"
        return reply


class Lab:
    def __init__(self, pattern=False):
        self.prefix = f"collab-{uuid.uuid4().hex[:10]}"
        self.containers = {}
        self.viewers = {}
        self.logs = None
        self.host = None
        self.pattern = pattern

    def start_container(self, name, *command, alias=None, environment=()):
        container = f"{self.prefix}-{name}"
        docker(
            "run", "-d", "--init", "--network", self.prefix, "--name", container,
            *(("--network-alias", alias) if alias else ()),
            *(option for value in environment for option in ("--env", value)),
            IMAGE, *command,
            stdout=subprocess.DEVNULL,
        )
        self.containers[name] = container

    def start(self):
        docker("network", "create", "--internal", self.prefix, stdout=subprocess.DEVNULL)
        self.start_container(
            "server", "kubedesk-server", "--data-dir", "/tmp/server", "--http-listen",
            "0.0.0.0:8080", "--public-url", SERVER, alias="server",
            environment=(f"KD_BOOTSTRAP_ADMIN=test-admin:{uuid.uuid4().hex}",),
        )
        def healthy():
            return subprocess.run(
                ("docker", "exec", self.containers["server"], "python3", "-c",
                 "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/.well-known/kubedesk', timeout=1).read()"),
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5,
            ).returncode == 0
        wait_for(healthy, "server discovery", 30)
        self.x("server", "python3", "-c", ALLOW_VOICE)
        self.start_container(
            "host", "sh", "-c", DESKTOP, "desktop", "sleep", "infinity",
        )
        self.host = Output(
            self.containers["host"], "kubedesk", "--data-dir", "/tmp/host",
            "serve", "--server", SERVER, "--id", HOST, "--approve", "auto", "--password",
            PASSWORD, "--permissions", "view,input,clipboard,restart,annotation,chat,voice",
            "--no-chat-echo", "--log-file", HOST_LOG,
            "--voice-tone", str(TONES["host"]), "--voice-output", WAV,
            *(("--pattern", "--pattern-two-displays") if self.pattern else ()),
            stdin=True,
        )
        for name in ("a", "b", "c"):
            self.start_container(name, "sh", "-c", DESKTOP, "desktop", "sleep", "infinity")
        self.host.wait(lambda line: f"Hosting ID={HOST} " in line, "host registration", timeout=40)
        if self.pattern:
            return
        self.logs = Output(
            self.containers["host"], "stdbuf", "-oL", "xev", "-name", "Collaboration Event Log",
            "-geometry", "1280x800+0+0", "-bw", "0", "-event", "keyboard", "-event", "button",
        )
        self.logs.wait(lambda line: "Outer window is" in line, "X event window")
        self.x("host", "xdotool", "search", "--name", "Collaboration Event Log", "windowfocus")

    def x(self, container, *args, **kw):
        return docker("exec", self.containers[container], *args, capture_output=True, **kw).stdout

    def viewer(self, name, legacy=False, view_only=False):
        if name not in self.containers:
            self.start_container(name, "sh", "-c", DESKTOP, "desktop", "sleep", "infinity")
        tone = TONES.get(name) if not legacy and not self.pattern else None
        viewer = Viewer(self.containers[name], name.upper(), legacy, view_only, tone)
        self.viewers[name] = viewer
        return viewer

    def host_command(self, command):
        self.host.process.stdin.write(command + "\n")
        self.host.process.stdin.flush()

    def close_viewer(self, name):
        viewer = self.viewers.pop(name)
        viewer.command("close")
        viewer.stop()

    def spectrum(self, name):
        data = subprocess.run(
            ("docker", "exec", self.containers[name], "cat", WAV),
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False, timeout=5,
        ).stdout[44:]
        count = 19200
        end = len(data) // 2 * 2
        if end < count * 2:
            return {}
        samples = struct.unpack(f"<{count}h", data[end - count * 2:end])
        levels = {}
        for source, frequency in TONES.items():
            angle = math.tau * frequency / 48000
            coefficient = 2 * math.cos(angle)
            previous = before = 0.0
            for sample in samples:
                previous, before = sample + coefficient * previous - before, previous
            energy = previous ** 2 + before ** 2 - coefficient * previous * before
            levels[source] = 2 * math.sqrt(max(0, energy)) / (32768 * count)
        return levels

    def hears(self, listener, sources):
        def matches():
            levels = self.spectrum(listener)
            return levels and all(
                levels[name] >= 0.065 if name in sources else levels[name] <= 0.025
                for name in TONES
            )
        try:
            wait_for(matches, f"{listener} to hear {', '.join(sources)} only")
        except AssertionError as error:
            raise AssertionError(f"{error}. Measured {self.spectrum(listener)}") from error

    def position(self):
        pos = self.x("host", "xdotool", "getmouselocation", "--shell")
        return tuple(int(re.search(fr"^{key}=(\d+)$", pos, re.M)[1]) for key in ("X", "Y"))

    def moved(self, x, y):
        wait_for(lambda: self.position() == (x, y), f"pointer at {(x, y)}")

    def count(self, kind, after):
        return sum(1 for at, line in tuple(self.logs.lines) if at >= after and line.startswith(f"{kind} event"))

    def click(self, after):
        wait_for(lambda: self.count("ButtonRelease", after) == 1, "one injected click")
        assert self.count("ButtonPress", after) == 1
        coordinate = self.logs.wait(lambda line: "root:(" in line, "click coordinates", after)
        return tuple(map(int, re.search(r"root:\((\d+),(\d+)\)", coordinate).groups()))

    def put(self, name, text):
        docker("exec", "-i", self.containers[name], "sh", "-c",
               "xclip -selection clipboard -in >/dev/null 2>&1", input=text,
               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def get(self, name):
        output = subprocess.run(
            ("docker", "exec", self.containers[name], "xclip", "-selection", "clipboard", "-out"),
            text=True, capture_output=True, timeout=3,
        )
        return output.stdout if output.returncode == 0 else ""

    def stop(self):
        for viewer in self.viewers.values():
            viewer.stop()
        if self.logs:
            self.logs.stop()
        if self.host:
            self.host.stop()
        if self.containers:
            subprocess.run(("docker", "rm", "-f", *self.containers.values()),
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=20)
        subprocess.run(("docker", "network", "rm", self.prefix),
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=12)


def run(lab):
    outcomes = []

    def check(label, test):
        try:
            test()
        except (AssertionError, OSError, KeyError, ValueError, subprocess.SubprocessError) as error:
            print(f"FAIL {label} ({error})", flush=True)
            outcomes.append(False)
        else:
            print(f"PASS {label}", flush=True)
            outcomes.append(True)

    def single():
        a = lab.viewer("a")
        assert a.participant("A") == a.state(lambda state: state["self_id"] is not None)["self_id"]
        instant = time.monotonic()
        a.command("move", x=110, y=111)
        a.command("click")
        assert lab.click(instant) == (110, 111)
        lab.moved(110, 111)

    def pointer():
        a, b, c = lab.viewers["a"], lab.viewer("b"), lab.viewer("c")
        a.state(lambda state: len(state["participants"]) == 4)
        instant = time.monotonic()
        a.command("move", x=140, y=141)
        lab.moved(140, 141)
        b.command("move", x=320, y=240)
        for viewer in (a, c):
            event = viewer.event("pointer", lambda event: event["participant_id"] == b.participant("B") and event["point"], instant)
            assert abs(event["point"]["x"] - 320 / 1279) < 0.002
            assert abs(event["point"]["y"] - 240 / 799) < 0.002
        assert lab.position() == (140, 141)

    def blocked():
        a, b, c = (lab.viewers[name] for name in "abc")
        a.command("move", x=141, y=142)
        lab.moved(141, 142)
        instant = time.monotonic()
        b.command("click")
        for viewer in (a, b, c):
            viewer.event("signal", lambda event: event["participant_id"] == b.participant("B"), instant)
        b.event("notice", lambda event: event["kind"] == 3 and event["participant"]["id"] == a.participant("A"), instant)
        assert lab.count("ButtonPress", instant) == 0
        assert lab.position() == (141, 142)

    def takeover():
        b, c = (lab.viewers[name] for name in "bc")
        time.sleep(1.6)
        instant = time.monotonic()
        b.command("click")
        c.state(lambda state: state["holder_id"] == b.participant("B"), instant)
        assert lab.click(instant) == (320, 240)
        assert lab.position() == (320, 240)
        time.sleep(0.1)
        assert lab.count("ButtonPress", instant) == 1

    def lock_and_answer():
        a, b = (lab.viewers[name] for name in "ab")
        b.command("give_back")
        a.command("request")
        a.command("lock")
        mark = time.monotonic()
        b.command("click")
        a.event("signal", lambda event: event["participant_id"] == b.participant("B"), mark)
        assert lab.count("ButtonPress", mark) == 0
        b.command("request")
        a.event("notice", lambda event: event["kind"] == 4, mark)
        a.command("answer", participant_id=b.participant("B"), accept=True)
        b.state(lambda state: state["mode"] == 1 and state["holder_id"] == b.participant("B"), mark)

    def disconnect():
        a, b = (lab.viewers[name] for name in "ab")
        b.command("give_back")
        a.command("request")
        mark = time.monotonic()
        a.command("lock")
        b.state(lambda state: state["mode"] == 2 and state["holder_id"] == a.participant("A"), mark)
        a.command("close")
        a.stop()
        b.state(lambda state: state["mode"] == 0 and len(state["participants"]) == 3, mark)

    def release():
        b, c = (lab.viewers[name] for name in "bc")
        b.command("request")
        b.command("lock")
        mark = time.monotonic()
        b.command("key", code="ShiftLeft", down=True)
        lab.logs.wait(lambda line: "keysym 0xffe1, Shift_L" in line, "Shift down", mark)
        c.command("request")
        mark = time.monotonic()
        b.command("answer", participant_id=c.participant("C"), accept=True)
        c.state(lambda state: state["holder_id"] == c.participant("C"), mark)
        wait_for(lambda: lab.count("KeyRelease", mark) == 1, "Shift release during transfer")
        lab.logs.wait(lambda line: "keysym 0xffe1, Shift_L" in line, "Shift release", mark)

    def clipboard():
        b, c = (lab.viewers[name] for name in "bc")
        b.command("clipboard", enabled=True)
        c.command("clipboard", enabled=True)
        lab.put("host", "host to holder")
        wait_for(lambda: lab.get("c") == "host to holder", "host clipboard on C")
        assert lab.get("b") != "host to holder"
        lab.put("b", "non-holder contents")
        time.sleep(0.25)
        assert lab.get("host") == "host to holder"
        lab.put("c", "holder to host")
        wait_for(lambda: lab.get("host") == "holder to host", "C clipboard on host")
        assert lab.get("b") == "non-holder contents"

    def legacy():
        c = lab.viewers["c"]
        c.command("lock")
        joined = time.monotonic()
        a = lab.viewer("a", legacy=True)
        legacy_id = c.participant("A", joined)
        original = lab.position()
        mark = time.monotonic()
        a.command("move", x=501, y=505)
        a.command("click")
        c.event("signal", lambda event: event["participant_id"] == legacy_id, mark)
        assert lab.position() == original
        assert lab.count("ButtonPress", mark) == 0
        assert all(line["event"] != "presence" for _, line in a.lines)

    def lock_screen():
        reply = lab.viewers["b"].command("lock_screen", ok=False)
        assert "only the current operator" in reply["error"]

    def strokes():
        old = lab.viewers["a"]
        old.command("close")
        old.stop()
        a = lab.viewer("a")
        b, c = (lab.viewers[name] for name in "bc")
        for viewer in (a, b):
            viewer.event("annotation_state", lambda state: state["available"])
        assert all(viewer.ready["shared_annotation"] for viewer in (a, b, c))
        a_id, b_id = a.participant("A"), b.participant("B")
        mark = time.monotonic()
        a.command("annotation_start", x=0.2, y=0.3, rgba=0x24A0FFFF)
        b.command("annotation_start", x=0.6, y=0.7, rgba=0x41B840FF)
        for viewer, author, color in ((a, a_id, 0x24A0FFFF), (b, b_id, 0x41B840FF)):
            viewer.command("annotation_points", points=[{"x": 0.4, "y": 0.5}])
            viewer.command("annotation_end")
            start = c.event(
                "annotation",
                lambda event: event["kind"] == "start" and event["participant_id"] == author,
                mark,
            )
            assert start["style"]["rgba"] == color
            for kind in ("points", "end"):
                c.event(
                    "annotation",
                    lambda event: event["kind"] == kind
                    and event["stroke_id"] == start["stroke_id"]
                    and event["participant_id"] == author,
                    mark,
                )

    def snapshot():
        ids = {lab.viewers[name].participant(name.upper()) for name in "ab"}
        d = lab.viewer("d", view_only=True)
        assert d.ready["shared_annotation"]
        snapshot = d.event(
            "annotation",
            lambda event: event["kind"] == "snapshot" and len(event["strokes"]) == 2,
        )
        assert {stroke["participant_id"] for stroke in snapshot["strokes"]} == ids
        assert all(len(stroke["points"]) == 2 for stroke in snapshot["strokes"])
        d.command("annotation_start", ok=False, x=0.1, y=0.1, rgba=0x24A0FFFF)

    def clears():
        a, b, c, d = (lab.viewers[name] for name in "abcd")
        c.command("give_back")
        a.command("request")
        operator = a.participant("A")
        a.state(lambda state: state["holder_id"] == operator)
        reply = b.command("annotation_clear_all", ok=False)
        assert "only the current operator" in reply["error"]
        mark = time.monotonic()
        a.command("annotation_clear_all")
        for viewer in (a, b, c, d):
            viewer.event(
                "annotation",
                lambda event: event["kind"] == "clear" and event["all"]
                and event["participant_id"] == operator,
                mark,
            )

    def group_chat():
        viewers = tuple(lab.viewers[name] for name in "abc")
        for viewer in viewers:
            assert viewer.ready["group_chat"]
            viewer.event("group_chat_state", lambda state: state is not None)
        mark = time.monotonic()
        texts = {"A": "A wrote first", "B": "B wrote second", "C": "C wrote third",
                 "Local": "Host wrote locally"}
        authors = {name: viewer.participant(name) for name, viewer in zip("ABC", viewers)}
        authors["Local"] = 0
        for name, viewer in zip("ABC", viewers):
            viewer.command("chat", text=texts[name])
        lab.host.process.stdin.write(f"group-chat {texts['Local']}\n")
        lab.host.process.stdin.flush()
        for viewer in viewers:
            for name, value in texts.items():
                message = viewer.event("group_chat", lambda event: event["text"] == value, mark)
                assert message["sender"]["id"] == authors[name], f"wrong author for {value}: {message}"
                assert message["sender"]["display_name"] == name
                assert 0 <= message["sender"]["color"] < 8 and message["sent_at_ms"] > 0
        for value in texts.values():
            lab.host.wait(
                lambda line: line.startswith("{") and (
                    (event := json.loads(line))["event"] == "host_group_chat"
                    and event["data"]["message"]["text"] == value
                ),
                "host group event", mark,
            )

    def legacy_chat():
        a, c = (lab.viewers[name] for name in "ac")
        mark = time.monotonic()
        e = lab.viewer("e", legacy=True)
        assert not e.ready["group_chat"]
        assert c.participant("E", mark)
        a.command("chat", text="Message for legacy")
        e.event("chat", lambda event: event["text"] == "A：Message for legacy", mark)
        assert not any(
            line["event"] == "chat" and line["data"]["text"] == "A：A wrote first"
            for _, line in e.lines
        )
        e.command("chat", text="Message from legacy")
        c.event(
            "group_chat",
            lambda event: event["text"] == "Message from legacy"
            and event["sender"]["id"] == c.participant("E"),
            mark,
        )

    def rate_limit():
        time.sleep(1.05)
        a, b, c = (lab.viewers[name] for name in "abc")
        mark = time.monotonic()
        replies = [a.queue("chat", text=f"burst {index}") for index in range(9)]
        results = [
            a.event("result", lambda event: event["id"] == request, mark)
            for request in replies
        ]
        assert all(result["ok"] for result in results[:5])
        assert all(not result["ok"] and "rate limit" in result["error"] for result in results[5:])
        b.command("chat", text="Another sender still works")
        c.event("group_chat", lambda event: event["text"] == "Another sender still works", mark)
        received = [
            line["data"]["text"]
            for at, line in c.lines if at >= mark and line["event"] == "group_chat"
            and line["data"]["text"].startswith("burst ")
        ]
        assert received == [f"burst {index}" for index in range(5)]

    def cancel_request():
        a, b = (lab.viewers[name] for name in "ab")
        participant = a.participant("B")
        a.command("lock")
        mark = time.monotonic()
        b.command("request")
        a.state(lambda state: participant in state["requesting_ids"], mark)
        mark = time.monotonic()
        b.command("cancel_request")
        a.state(lambda state: participant not in state["requesting_ids"], mark)
        b.command("cancel_request")
        a.command("answer", participant_id=participant, accept=True, ok=False)

    def no_local_audio():
        a, b = (lab.viewers[name] for name in "ab")
        a.command("voice_call")
        a.event("voice", lambda state: state["phase"] == "active")
        b.state(lambda state: state["voice_active"])
        b.command("voice_call")
        b.event("voice", lambda state: state["phase"] == "active")
        lab.hears("a", {"b"})
        lab.hears("b", {"a"})
        lab.x("host", "test", "!", "-e", WAV)
        assert "file voice backend opened" not in lab.x("host", "cat", HOST_LOG)
        assert sum("phase=Incoming" in line for _, line in lab.host.lines) == 1

    def conference_audio():
        c = lab.viewers["c"]
        c.command("voice_call")
        c.event("voice", lambda state: state["phase"] == "active")
        for listener in "abc":
            lab.hears(listener, set("abc") - {listener})
        c.state(lambda state: sum(p["speaking"] for p in state["participants"]) == 3)

    def force_mute():
        a, b, c = (lab.viewers[name] for name in "abc")
        b_id = a.participant("B")
        mark = time.monotonic()
        lab.host_command(f"voice-mute-participant 0 {b_id}")
        b.event("voice", lambda state: state["local_muted"], mark)
        c.state(lambda state: any(p["id"] == b_id and p["voice_muted"]
                                  and p["voice_muted_by_host"] and not p["speaking"]
                                  for p in state["participants"]), mark)
        lab.hears("a", {"c"})
        lab.hears("c", {"a"})
        lab.hears("b", {"a", "c"})
        mark = time.monotonic()
        b.command("voice_mute", muted=False)
        b.event("voice", lambda state: not state["local_muted"], mark)
        c.state(lambda state: any(p["id"] == b_id and not p["voice_muted"]
                                  and not p["voice_muted_by_host"]
                                  for p in state["participants"]), mark)
        lab.hears("a", {"b", "c"})
        lab.hears("c", {"a", "b"})

    def self_mute():
        conference = Lab()
        try:
            conference.start()
            a, b = (conference.viewer(name) for name in "ab")
            a.command("voice_call")
            b.command("voice_call")
            b.event("voice", lambda state: state["phase"] == "active")
            participant_id = a.participant("B")

            def mute_state(muted, by_host, after):
                a.state(lambda state: any(p["id"] == participant_id and p["in_voice"]
                                          and p["voice_muted"] == muted
                                          and p["voice_muted_by_host"] == by_host
                                          for p in state["participants"]), after)

            mark = time.monotonic()
            b.command("voice_mute", muted=True)
            mute_state(True, False, mark)
            mark = time.monotonic()
            b.command("voice_mute", muted=False)
            mute_state(False, False, mark)
            mark = time.monotonic()
            conference.host_command(f"voice-mute-participant 0 {participant_id}")
            b.event("voice", lambda state: state["local_muted"], mark)
            mute_state(True, True, mark)
            mark = time.monotonic()
            b.command("voice_mute", muted=True)
            mute_state(True, False, mark)
        finally:
            conference.stop()

    def local_audio():
        incoming = lab.host.wait(lambda line: "phase=Incoming" in line, "local voice prompt")
        session, call = re.search(r"session=(\S+) call=(\d+)", incoming).groups()
        lab.host_command(f"voice-answer {session} {call}")
        for listener in "abc":
            lab.hears(listener, set(TONES) - {listener})
        lab.hears("host", set("abc"))
        assert lab.x("host", "cat", HOST_LOG).count("file voice backend opened") == 1
        lab.close_viewer("a")
        lab.hears("b", {"c", "host"})
        lab.hears("c", {"b", "host"})
        lab.host_command("voice-leave-local 0")
        lab.hears("c", {"b"})
        lab.viewer("a")

    def shared_capture():
        for name in "cde":
            lab.close_viewer(name)
        a, b = (lab.viewers[name] for name in "ab")
        b.state(lambda state: len(state["participants"]) == 3)
        for viewer in (a, b):
            viewer.command("select_display")
            viewer.command("wait_frame")
        logs = lab.x("host", "cat", HOST_LOG)
        assert logs.count("shared display capture started") == 1, logs
        assert "shared display capture stopped" not in logs
        lab.close_viewer("a")
        mark = time.monotonic()
        b.command("wait_frame")
        b.event("video_frame", lambda _: True, mark)
        assert "shared display capture stopped" not in lab.x("host", "cat", HOST_LOG)
        lab.close_viewer("b")
        wait_for(lambda: "shared display capture stopped" in lab.x("host", "cat", HOST_LOG),
                 "last viewer to release the source")

    def follow_operator():
        pattern = Lab(pattern=True)
        try:
            pattern.start()
            a, b = (pattern.viewer(name) for name in "ab")
            operator = b.participant("A")
            first, second = a.ready["display_ids"]
            a.command("request")
            a.command("lock")
            for display_id in (first, second):
                mark = time.monotonic()
                a.command("select_display", display_id=display_id)
                a.command("move", display_id=display_id, x=20, y=30)
                b.state(lambda state: state["holder_id"] == operator
                        and state["holder_display_id"] == display_id, mark if display_id == second else 0)
                position = b.event("holder_position", lambda event: event["participant_id"] == operator
                                   and event["point"]["display_id"] == display_id
                                   and event["point"]["x"] > 0, mark)
                assert 0 < position["point"]["y"] < 1
        finally:
            pattern.stop()

    def late_local_audio():
        conference = Lab()
        try:
            conference.start()
            a, b = (conference.viewer(name) for name in "ab")
            a.command("voice_call")
            a.event("voice", lambda state: state["phase"] == "active")
            conference.host.wait(lambda line: "phase=Incoming" in line, "local voice prompt")
            b.command("voice_call")
            b.event("voice", lambda state: state["phase"] == "active")
            conference.hears("a", {"b"})
            conference.hears("b", {"a"})
            conference.host.wait(lambda line: "end=Some(Timeout)" in line,
                                 "local voice prompt to time out", timeout=35)
            conference.x("host", "test", "!", "-e", WAV)
            assert "file voice backend opened" not in conference.x("host", "cat", HOST_LOG)

            mark = time.monotonic()
            conference.host_command("voice-join-local 0")
            conference.host_command("voice-join-local 0")
            b.state(lambda state: any(p["id"] == 0 and p["in_voice"]
                                      for p in state["participants"]), mark)
            conference.hears("host", {"a", "b"})
            conference.hears("a", {"b", "host"})
            conference.hears("b", {"a", "host"})
            assert conference.x("host", "cat", HOST_LOG).count("file voice backend opened") == 1
        finally:
            conference.stop()

    def holder_motion():
        a, b = (lab.viewer(name) for name in "ab")
        operator = b.participant("A")
        display_id = a.ready["display_id"]
        a.command("request")
        a.command("lock")
        a.command("move", x=120, y=180)
        b.state(lambda state: state["mode"] == 2 and state["holder_id"] == operator
                and state["holder_display_id"] == display_id)
        b.event("holder_position", lambda event: event["participant_id"] == operator
                and event["point"]["display_id"] == display_id)
        mark = time.monotonic()
        for x in range(240, 600, 8):
            request = a.queue("move", x=x, y=192)
            time.sleep(0.012)
        a.event("result", lambda result: result["id"] == request and result["ok"], mark)
        b.event("holder_position", lambda event: event["participant_id"] == operator
                and math.isclose(event["point"]["x"], x / (a.ready["width"] - 1), abs_tol=1e-6), mark)
        time.sleep(0.15)
        messages = [line["event"] for at, line in tuple(b.lines) if at >= mark]
        assert messages.count("holder_position") >= 3, messages
        assert messages.count("presence") == 0, messages

    for label, scenario in [
        ("01 single controller injects input", single),
        ("02 spectator motion reaches both other viewers", pointer),
        ("03 recent operator blocks the click and relays a signal", blocked),
        ("04 idle handoff moves first and injects exactly one click", takeover),
        ("05 locked operator accepts a control request", lock_and_answer),
        ("06 disconnect clears the lock", disconnect),
        ("07 handoff releases held Shift", release),
        ("08 clipboard sync is exclusive in both directions", clipboard),
        ("09 controller without presence still obeys the lock", legacy),
        ("10 non-holder screen lock is rejected", lock_screen),
        ("11 concurrent strokes relay with the correct authors", strokes),
        ("12 a late read-only controller receives the current ink", snapshot),
        ("13 only the current operator can clear the shared board", clears),
        ("14 group chat carries attributed controller and host messages", group_chat),
        ("15 legacy chat receives plain text and can post to the group", legacy_chat),
        ("16 a sender exceeding the chat limit does not affect others", rate_limit),
        ("17 withdrawing control removes the pending request from the holder", cancel_request),
        ("18 audio between remote participants works before the host answers", no_local_audio),
        ("19 each of three remote participants hears only the other two", conference_audio),
        ("20 the host can mute a participant who can then unmute themselves", force_mute),
        ("21 the local user hears and contributes to the conference after answering", local_audio),
        ("22 two viewers share one X11 capture until the last one leaves", shared_capture),
        ("23 viewers receive the real cursor as the operator switches displays", follow_operator),
        ("24 the local user joins and exchanges audio after the prompt times out", late_local_audio),
        ("25 sustained real cursor motion reaches viewers without roster traffic", holder_motion),
        ("26 group presence distinguishes self mute from host mute", self_mute),
    ]:
        check(label, scenario)
    return all(outcomes)


if __name__ == "__main__":
    lab = Lab()
    try:
        lab.start()
        succeeded = run(lab)
    finally:
        lab.stop()
    raise SystemExit(0 if succeeded else 1)
