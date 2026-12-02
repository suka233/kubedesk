"""Run isolated NAT experiments inside a single privileged Linux container."""

import argparse
import json
import os
from pathlib import Path
import shlex
import signal
import subprocess
import tempfile
import time

from results import DURATION, SCENARIOS, analyze, failure, save_result, save_summary


NAMESPACES = ("peerA", "peerB", "natA", "natB", "internet", "server")
SERVER_URL = "http://203.0.113.10:8080"
PASSWORD = "local-synthetic-session"


class Lab:
    """Own namespaces, processes, diagnostics, and cleanup for one experiment."""

    def __init__(self, directory, work):
        self.directory = directory
        self.work = work
        self.processes = []
        self.namespaces = []

    def command(self, *args, **kwargs):
        """Run and record a command; do not hide setup failures."""
        with (self.directory / "commands.log").open("a") as log:
            log.write(shlex.join(str(arg) for arg in args) + "\n")
        return subprocess.run(args, check=True, text=True, capture_output=True, timeout=35, **kwargs)

    def net(self, namespace, *args):
        """Execute a command in an experiment namespace."""
        return self.command("ip", "netns", "exec", namespace, *args)

    def background(self, namespace, name, *args):
        """Launch a process with separate stdout/stderr artifacts."""
        command = ("ip", "netns", "exec", namespace, *args)
        with (self.directory / "commands.log").open("a") as log:
            log.write(shlex.join(str(arg) for arg in command) + "\n")
        with (self.directory / f"{name}.log").open("w") as output, \
                (self.directory / f"{name}.stderr.log").open("w") as errors:
            process = subprocess.Popen(command, stdout=output, stderr=errors, start_new_session=True)
        self.processes.append(process)
        return process

    def link(self, first, first_name, second, second_name):
        """Create a veth directly in its two owning namespaces."""
        self.command("ip", "link", "add", first_name, "netns", first,
                     "type", "veth", "peer", "name", second_name, "netns", second)
        self.command("ip", "-n", first, "link", "set", first_name, "up")
        self.command("ip", "-n", second, "link", "set", second_name, "up")

    def setup(self, scenario):
        """Build two private LANs connected through NATs to an isolated switch."""
        for namespace in NAMESPACES:
            self.command("ip", "netns", "add", namespace)
            self.namespaces.append(namespace)
            self.command("ip", "-n", namespace, "link", "set", "lo", "up")
            self.net(namespace, "sysctl", "-qw", "net.ipv6.conf.all.disable_ipv6=1",
                     "net.ipv6.conf.default.disable_ipv6=1")
        self.command("ip", "-n", "internet", "link", "add", "br0", "type", "bridge")
        self.command("ip", "-n", "internet", "link", "set", "br0", "up")
        modes = {
            "cone-cone": ("cone", "cone"),
            "cone-symmetric": ("cone", "symmetric"),
            "symmetric-symmetric": ("symmetric", "symmetric"),
            "lossy": ("cone", "cone"),
            "high-latency": ("cone", "cone"),
            "ws-only": ("cone", "cone"),
            "relay-burst": ("symmetric", "symmetric"),
        }[scenario]
        for index, (suffix, mode) in enumerate(zip(("A", "B"), modes), start=1):
            peer, nat = f"peer{suffix}", f"nat{suffix}"
            lan = f"198.18.{index}"
            public = f"203.0.113.{10 + index}"
            self.link(peer, "eth0", nat, "lan")
            self.link(nat, "wan", "internet", f"port{suffix}")
            self.command("ip", "-n", "internet", "link", "set", f"port{suffix}", "master", "br0")
            self.command("ip", "-n", peer, "addr", "add", f"{lan}.2/24", "dev", "eth0")
            self.command("ip", "-n", nat, "addr", "add", f"{lan}.1/24", "dev", "lan")
            self.command("ip", "-n", nat, "addr", "add", f"{public}/24", "dev", "wan")
            self.command("ip", "-n", peer, "route", "add", "default", "via", f"{lan}.1")
            self.net(nat, "sysctl", "-qw", "net.ipv4.ip_forward=1")
            # More specific connected LAN routes win. Other private candidates cannot bypass NAT.
            self.command("ip", "-n", nat, "route", "add", "unreachable", "198.18.0.0/15")
            # Unmatched WAN packets must be dropped, not delivered to the router's UDP stack.
            self.net(nat, "iptables", "-P", "INPUT", "DROP")
            self.net(nat, "iptables", "-P", "FORWARD", "DROP")
            if scenario == "ws-only":
                self.net(nat, "iptables", "-A", "FORWARD", "-p", "udp", "-j", "DROP")
            self.net(nat, "iptables", "-A", "FORWARD", "-i", "lan", "-o", "wan",
                     "-s", f"{lan}.0/24", "-d", "203.0.113.0/24", "-j", "ACCEPT")
            self.net(nat, "iptables", "-A", "FORWARD", "-i", "wan", "-o", "lan",
                     "-m", "conntrack", "--ctstate", "ESTABLISHED,RELATED", "-j", "ACCEPT")
            randomize = ("--random-fully",) if mode == "symmetric" else ()
            self.net(nat, "iptables", "-t", "nat", "-A", "POSTROUTING", "-s", f"{lan}.0/24",
                     "-o", "wan", "-j", "MASQUERADE", *randomize)
            if scenario in ("lossy", "high-latency", "relay-burst"):
                rate, netem = {
                    "lossy": ("5mbit", ("delay", "80ms", "loss", "5%", "limit", "256")),
                    "high-latency": ("20mbit", ("delay", "200ms", "loss", "0%", "limit", "256")),
                    "relay-burst": ("20mbit", ("delay", "20ms", "2ms", "limit", "1024")),
                }[scenario]
                self.net(nat, "tc", "qdisc", "add", "dev", "wan", "root", "handle", "1:",
                         "tbf", "rate", rate, "burst", "32kb", "latency", "400ms")
                self.net(nat, "tc", "qdisc", "add", "dev", "wan", "parent", "1:1", "handle", "10:",
                         "netem", *netem)
        self.link("server", "eth0", "internet", "portS")
        self.command("ip", "-n", "internet", "link", "set", "portS", "master", "br0")
        self.command("ip", "-n", "server", "addr", "add", "203.0.113.10/24", "dev", "eth0")
        captures = []
        for namespace, interface in (("internet", "br0"), ("natA", "any"), ("natB", "any")):
            captures.append(self.background(
                namespace, f"{namespace}-tcpdump", "tcpdump", "-i", interface, "-n", "-U",
                "-s", "128", "-w", str(self.directory / f"{namespace}.pcap"),
            ))
        time.sleep(0.2)
        if any(capture.poll() is not None for capture in captures):
            raise RuntimeError("tcpdump did not start; see *-tcpdump.stderr.log")
        self.snapshot("before")

    def snapshot(self, name):
        """Keep routes, firewall counters, and queue statistics as evidence."""
        with (self.directory / f"network-{name}.log").open("w") as log:
            for namespace in self.namespaces:
                commands = [("ip", "-details", "addr"), ("ip", "route", "show", "table", "all")]
                if namespace in ("natA", "natB"):
                    commands += [("iptables-save", "-c"), ("tc", "-s", "-d", "qdisc", "show")]
                for command in commands:
                    log.write(f"\n[{namespace}] {shlex.join(command)}\n")
                    try:
                        log.write(self.net(namespace, *command).stdout)
                    except subprocess.SubprocessError as error:
                        log.write(str(error) + "\n")

    def session(self, scenario):
        """Start the real server and CLI peers, then capture a 15-second session."""
        server = self.background("server", "server", "kubedesk-server", "--data-dir", str(self.work / "server"),
                                 "--http-listen", "203.0.113.10:8080", "--public-url", SERVER_URL)
        # This HTTP probe stays in the server namespace and uses only the synthetic address.
        probe = '''import time, urllib.request
deadline = time.monotonic() + 30
while True:
    try:
        with urllib.request.urlopen("http://203.0.113.10:8080/.well-known/kubedesk", timeout=1) as response:
            print(response.read().decode())
        break
    except OSError:
        if time.monotonic() >= deadline:
            raise
        time.sleep(0.2)
'''
        discovery = self.net("server", "python3", "-c", probe).stdout
        (self.directory / "discovery.json").write_text(discovery)
        burst = ("--pattern-burst",) if scenario == "relay-burst" else ()
        host = self.background("peerA", "serve", "env", "RUST_LOG=info,kd_session=debug",
                               "kubedesk", "--data-dir", str(self.work / "host"),
                               "serve", "--server", SERVER_URL, "--id", "pattern-peer", "--pattern",
                               "--password", PASSWORD, "--approve", "auto", *burst)
        ready = time.monotonic() + 45
        while "Hosting ID=pattern-peer " not in (self.directory / "serve.log").read_text():
            if host.poll() is not None or server.poll() is not None:
                raise RuntimeError("server or host exited before registration; see process logs")
            if time.monotonic() >= ready:
                raise RuntimeError("host registration timed out; see serve logs")
            time.sleep(0.2)
        connection_path = "relay" if scenario == "relay-burst" else "auto"
        command = ("ip", "netns", "exec", "peerB", "kubedesk", "--data-dir", str(self.work / "viewer"),
                   "connect", "pattern-peer", "--server", SERVER_URL, "--password", PASSWORD,
                   "--path", connection_path, "--duration", str(DURATION), "--json")
        with (self.directory / "commands.log").open("a") as log:
            log.write(shlex.join(command) + "\n")
        started = time.monotonic()
        with (self.directory / "connect.jsonl").open("w") as output, \
                (self.directory / "connect.stderr.log").open("w") as errors:
            viewer = subprocess.Popen(command, stdout=output, stderr=errors, start_new_session=True)
        self.processes.append(viewer)
        try:
            returncode = viewer.wait(timeout=90)
        except subprocess.TimeoutExpired:
            viewer.kill()
            viewer.wait()
            returncode = 124
        return returncode, time.monotonic() - started

    def close(self):
        """Stop every process before deleting namespaces, including on interruption."""
        for process in reversed(self.processes):
            if process.poll() is None:
                process.send_signal(signal.SIGINT)
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
        errors = []
        for namespace in reversed(self.namespaces):
            try:
                self.command("ip", "netns", "delete", namespace)
            except subprocess.SubprocessError as error:
                errors.append(str(error))
        if errors:
            raise RuntimeError("namespace cleanup failed: " + "; ".join(errors))
        remaining = self.command("ip", "netns", "list").stdout.strip()
        (self.directory / "cleanup.json").write_text(json.dumps({
            "remaining_namespaces": remaining,
            "process_exit_codes": [process.returncode for process in self.processes],
        }, indent=2) + "\n")
        if remaining:
            raise RuntimeError("network namespaces remain after cleanup")


def main():
    """Run requested scenarios and return nonzero if any expectation fails."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("scenario", choices=("all",) + SCENARIOS, nargs="?", default="all")
    args = parser.parse_args()
    scenarios = SCENARIOS if args.scenario == "all" else (args.scenario,)
    if args.scenario == "lossy":
        scenarios = ("cone-cone", "lossy")
    directory = Path("/results")
    directory.mkdir(parents=True, exist_ok=True)
    environment = {
        "kernel": os.uname().release,
        "architecture": os.uname().machine,
        "duration_seconds": DURATION,
        "scenarios": list(scenarios),
    }
    for binary in ("kubedesk", "kubedesk-server", "ip", "tc", "iptables"):
        option = "--version" if binary in ("kubedesk", "kubedesk-server", "iptables") else "-V"
        environment[binary] = subprocess.check_output([binary, option], text=True).strip()
    (directory / "environment.json").write_text(json.dumps(environment, indent=2) + "\n")
    results = []
    for scenario in scenarios:
        print(f"Running {scenario} ...", flush=True)
        output = directory / scenario
        output.mkdir()
        with tempfile.TemporaryDirectory(prefix="netsim-") as work:
            lab = Lab(output, Path(work))
            try:
                lab.setup(scenario)
                returncode, elapsed = lab.session(scenario)
                baseline = next((result for result in results if result["scenario"] == "cone-cone"), None)
                result = analyze(scenario, output, returncode, elapsed, baseline)
            except (OSError, RuntimeError, subprocess.SubprocessError) as error:
                details = getattr(error, "stderr", None) or str(error)
                if isinstance(details, bytes):
                    details = details.decode(errors="replace")
                (output / "error.log").write_text(str(error) + "\n" + details)
                result = failure(scenario, details.strip().replace("\n", " "))
            finally:
                try:
                    lab.snapshot("after")
                finally:
                    lab.close()
        save_result(output, result)
        results.append(result)
    save_summary(directory, results)
    return int(any(result["status"] != "PASS" for result in results))


def interrupted(_signum, _frame):
    """Translate a container stop into an exception so finally blocks clean up."""
    raise KeyboardInterrupt


if __name__ == "__main__":
    # Docker's init forwards SIGTERM. Converting it to an interruption runs cleanup.
    signal.signal(signal.SIGTERM, interrupted)
    raise SystemExit(main())
