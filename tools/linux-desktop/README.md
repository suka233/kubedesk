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
directory contains the packages and SHA-256
files. The deb installs the desktop launcher as `kubedesk-desktop`. The AppImage
extracts its payload to a temporary directory at launch and uses the system
desktop libraries, including `libpipewire-0.3.so.0`. On Ubuntu 22.04, install
`libpipewire-0.3-0` if the AppImage host does not already have it. The deb
declares its PipeWire dependency automatically. Wayland hosting also needs
a working desktop portal and PipeWire session in the signed-in desktop.

On an x86_64 Docker host or an ARM64 host with x86_64 emulation, run the
installation, launch and purge checks:

```sh
bash tools/linux-desktop/package/smoke.sh /tmp/kubedesk-packages /tmp/kubedesk-smoke
```

For an emulator that rejects the AppImage ELF marker, set
`KD_LINUX_APPIMAGE_RUNNER` to a statically linked Linux `qemu-x86_64` executable
for the Docker host architecture. The smoke check uses this executable to
launch the AppImage inside the x86_64 container.

`just linux-desktop-test /tmp/kubedesk-desktop-test` builds a development bundle
for the host architecture and exercises the X11 and Wayland session flows.
The Wayland capture test runs sway, its ScreenCast portal, and PipeWire in
the container and compares a downloaded frame with the compositor output.

The Docker images and cache volumes are named `kd-linux-desktop*`. Set
`KD_LINUX_DOCKER_PREFIX` to use another name, for example when two checkouts
build at the same time.
