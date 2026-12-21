# Linux desktop builds

From the repository root, use Docker to build Debian and AppImage packages:

```sh
just linux-desktop-package /tmp/kubedesk-packages
```

The default build targets x86_64 and uses `config/brand.official.toml`.
For a local ARM64 build with the development brand:

```sh
KD_BRAND_FILE=config/brand.example.toml just linux-desktop-package /tmp/kubedesk-arm64 arm64
```

The builder uses Ubuntu 22.04, pins both software video codecs and links them
into the native SDK. A local Linux build needs `libpipewire-0.3-dev`, Clang,
and `pkg-config` alongside the GTK and codec development packages. The output
directory contains the packages and SHA-256 files. The deb installs the desktop
launcher as `kubedesk-desktop`, the agent under `/opt/kubedesk`, and
`kubedesk-agent.service` under `/usr/lib/systemd/system`. Installation starts
and enables the unit on a running systemd system. Removal stops and disables it,
and purging removes the service identity and settings in `/var/lib/kubedesk`.
The deb recommends `libpipewire-0.3-0` and `libasound2`.

The AppImage packages the portable desktop application. It extracts its payload
to a temporary directory at launch and uses the system desktop libraries.
Wayland screen sharing needs `libpipewire-0.3.so.0`, a working desktop portal,
and a PipeWire session in the signed-in desktop. On Ubuntu 22.04, install
`libpipewire-0.3-0` to enable PipeWire capture.
Remote audio playback needs `libasound.so.2`. On Ubuntu, install `libasound2`
or its `libasound2t64` replacement and restart the application.

Run the installation, launch and purge checks on either package architecture.
The test picks the Docker platform from the package filename and also launches
the AppImage in a fresh Ubuntu 22.04 container without PipeWire or ALSA using
the C locale.

```sh
bash tools/linux-desktop/package/smoke.sh /tmp/kubedesk-packages /tmp/kubedesk-smoke
```

For an emulator that rejects the AppImage ELF marker, set
`KD_LINUX_APPIMAGE_RUNNER` to a statically linked Linux `qemu-x86_64` executable
for the Docker host architecture. The smoke check uses this executable to
launch the AppImage inside the x86_64 container.

`just linux-desktop-test /tmp/kubedesk-desktop-test` builds a development bundle
for the host architecture and exercises the X11, Wayland, and system service
flows. The Wayland capture test runs sway, its ScreenCast portal, and PipeWire in
the container and compares a downloaded frame with the compositor output. The
service test uses a fixture for the foreground login and real Xvfb displays.
Screenshots and service diagnostics are written to the output directory.

Run the Rust and Flutter checks in the same Linux environment:

```sh
bash tools/linux-desktop/run.sh /tmp/kubedesk-desktop-checks --checks
```

The Docker images and cache volumes are named `kd-linux-desktop*`. Set
`KD_LINUX_DOCKER_PREFIX` to use another name, for example when two checkouts
build at the same time.
