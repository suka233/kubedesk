"""Cargo test runner that samples thread stacks before stopping a hung test binary."""

import os
from pathlib import Path
import subprocess
import sys


def main():
    command = sys.argv[1:]
    name = Path(command[0]).name
    if not name.startswith(("connections-", "apple_probe-")):
        os.execv(command[0], command)

    # A Popen context manager would wait without a timeout on exit.
    child = subprocess.Popen(command)
    try:
        return child.wait(timeout=120)
    except subprocess.TimeoutExpired:
        print(f"{name} timed out after 120 seconds (PID {child.pid})", file=sys.stderr, flush=True)
        try:
            subprocess.run(["/usr/bin/sample", str(child.pid), "5", "1"], timeout=15, check=False)
        except (OSError, subprocess.TimeoutExpired) as error:
            print(f"Stack sample failed: {error}", file=sys.stderr, flush=True)
        finally:
            child.kill()
        try:
            child.wait(timeout=10)
        except subprocess.TimeoutExpired:
            print(
                f"Could not reap {name} (PID {child.pid}) within 10 seconds after SIGKILL",
                file=sys.stderr,
                flush=True,
            )
        return 124


if __name__ == "__main__":
    sys.exit(main())
