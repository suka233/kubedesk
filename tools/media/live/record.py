"""Run the live recording in a temporary local Docker network."""

import json
import os
import shutil
import signal
import subprocess
import tempfile
import uuid
from pathlib import Path


ROOT = Path(__file__).resolve().parents[3]
SERVER_IMAGE = "kubedesk-live-server:local"
CLI_IMAGE = "kubedesk-live-cli:local"
STUDIO_IMAGE = "kubedesk-live-studio:local"
SERVER_FILES = (
    "Cargo.toml", "Cargo.lock", "rust-toolchain.toml",
    "crates", "examples", "tools/release/sign-channel", "config/brand.example.toml",
    "package.json", "pnpm-lock.yaml", "pnpm-workspace.yaml", "tsconfig.base.json",
    "apps", "packages",
)
STUDIO_FILES = (
    "tools/media/live", "tools/media/compose.py", "tools/media/encode.py",
    "tools/media/scene.py", "tools/media/scenes/live-remote.json",
    "tools/media/package.json", "tools/media/package-lock.json",
)


def docker(*args, **kwargs):
    return subprocess.run(["docker", *args], cwd=ROOT, text=True, check=True, **kwargs)


def require_local_docker():
    context = json.loads(docker("context", "inspect", capture_output=True).stdout)[0]
    host = context["Endpoints"]["docker"]["Host"]
    if not os.environ.get("DOCKER_CONTEXT"):
        host = os.environ.get("DOCKER_HOST") or host
    if not host.startswith("unix://"):
        raise ValueError("Live recording requires a local Docker socket.")


def build_image(dockerfile, tag, files, env, *options):
    listing = subprocess.check_output([
        "git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", *files,
    ], cwd=ROOT)
    # Send only source files needed by the image, without the worktree's build outputs.
    with tempfile.TemporaryDirectory(prefix="media-build-context-") as context:
        staging = Path(context)
        shutil.copy2(ROOT / dockerfile, staging / "Dockerfile")
        for name in dict.fromkeys(os.fsdecode(listing).split("\0")):
            source, destination = ROOT / name, staging / name
            if name and name != dockerfile and (source.is_file() or source.is_symlink()):
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(source, destination, follow_symlinks=False)
        docker("build", "--progress=plain", "-t", tag, *options, context, env=env)


def build_images():
    with tempfile.TemporaryDirectory(prefix="media-docker-build-") as config:
        env = {**os.environ, "BUILDX_CONFIG": config}
        env.pop("BUILDX_BUILDER", None)
        build_image("deploy/docker/Dockerfile", SERVER_IMAGE, SERVER_FILES, env)
        docker("build", "--progress=plain", "-f", "tools/collab-test/Dockerfile",
               "-t", CLI_IMAGE, ".", env=env)
        build_image("tools/media/live/Dockerfile", STUDIO_IMAGE, STUDIO_FILES, env,
                    "--build-arg", f"CLI_IMAGE={CLI_IMAGE}")


def capture(output, locale, theme):
    network = f"media-live-{uuid.uuid4().hex[:12]}"
    server, studio = f"{network}-server", f"{network}-studio"
    docker("network", "create", "--internal", network, stdout=subprocess.DEVNULL)
    try:
        docker(
            "run", "-d", "--name", server, "--network", network,
            "--tmpfs", "/data:uid=65532,gid=65532", SERVER_IMAGE,
            "--data-dir", "/data", "--http-listen", "127.0.0.1:8080",
            "--public-url", "http://127.0.0.1:8080", "--web-root", "/opt/web",
            stdout=subprocess.DEVNULL,
        )
        # Sharing the server network namespace keeps the browser's loopback origin
        # secure for WebCodecs and leaves the server entirely inside Docker.
        docker(
            "run", "--init", "--name", studio, "--network", f"container:{server}",
            "--shm-size", "512m", "--mount", f"type=bind,src={output},dst=/out",
            STUDIO_IMAGE, locale, theme,
        )
    except subprocess.CalledProcessError as error:
        if error.returncode != os.EX_TEMPFAIL:
            subprocess.run(["docker", "logs", "--tail", "30", server], cwd=ROOT)
        raise
    finally:
        subprocess.run(["docker", "rm", "-fv", studio, server], cwd=ROOT,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        docker("network", "rm", network, stdout=subprocess.DEVNULL)


def record(output, locale, theme):
    require_local_docker()
    build_images()
    try:
        capture(output, locale, theme)
    except subprocess.CalledProcessError as error:
        if error.returncode != os.EX_TEMPFAIL:
            raise
        print(f"Recording {locale}-{theme} again after the synchronization check failed.", flush=True)
        capture(output, locale, theme)


def terminate(_signum, _frame):
    raise SystemExit(143)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, terminate)
    record(Path(os.environ["KD_MEDIA_ASSETS"]).resolve(),
           os.environ["KD_MEDIA_LOCALE"], os.environ["KD_MEDIA_THEME"])
