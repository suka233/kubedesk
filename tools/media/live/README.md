# Live remote control recording

Run `python3 tools/media/build.py --only live-remote` from the repository root with a local Docker engine. The first run downloads build dependencies. The command builds the server with its deployment Dockerfile and the desktop CLI with the collaboration test Dockerfile. It records the Chinese and English light variants. Use `--locale en` to record only the English variant.

The server and recording container share a private Docker network namespace. The browser loads the server's `/web/` on loopback. The desktop runs on Xvfb inside the recording container. Each run removes its containers and network. Docker retains the build cache and images for subsequent runs.

Playwright records the web page while FFmpeg records X11. Both render brief flashes on the same container clock before and after the retained interval. FFmpeg detects matching onsets at 25 fps, crops the flash strip, and cuts 20 seconds from each video. A failed synchronization check triggers one fresh capture. The media pipeline then places the videos side by side and encodes the website videos, poster, and size-limited README GIF. The web session toolbar displays its own measured round-trip time and decoded frame rate.

The command writes the assets in `target/media/live-remote/`. Run `python3 tools/media/build.py export --only live-remote` with the site and repository roots to copy assets to the `remote-live` slot.
