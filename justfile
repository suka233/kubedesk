set shell := ["sh", "-eu", "-c"]

# List the available development commands.
default:
    @just --list

# Format Rust sources.
fmt:
    cargo fmt --all

# Check Rust source formatting.
fmt-check:
    cargo fmt --all -- --check

# Check native sources linked by Rust for Clang availability syntax.
check-native-availability:
    @if git grep --untracked -nF -e '__builtin_available' -e '@available' -- \
        'crates/*.[cChHmM]' 'crates/*.cc' 'crates/*.cpp' 'crates/*.cxx' 'crates/*.c++' \
        'crates/*.hh' 'crates/*.hpp' 'crates/*.hxx' 'crates/*.h++' 'crates/*.mm'; then \
        printf '%s\n' \
            'Clang availability checks can leave an unresolved compiler runtime symbol when Rust links native code.' \
            'Use a runtime OS version check, such as android_get_device_api_level() or NSProcessInfo, before calling newer weak-linked APIs.' >&2; \
        exit 1; \
    else \
        test "$?" -eq 1; \
    fi

# Lint all Rust targets.
lint: check-native-availability
    cargo clippy --workspace --all-targets -- -D warnings

# Run Rust unit and documentation tests.
test:
    cargo test --workspace --lib --bins --tests --examples
    cargo test --workspace --doc

# Check dependency advisories, licenses, and sources.
deny: license-boundary
    cargo deny check

# Keep the AGPL-licensed server components out of the Apache-licensed ones.
license-boundary:
    @users="$(cargo tree --workspace -e normal,build -i kd-server --prefix none --depth 1 | sed 1d)"; \
    if test -n "$users"; then \
        printf 'Apache-licensed crates must not depend on kd-server (AGPL-3.0-only) outside tests:\n%s\n' "$users" >&2; \
        exit 1; \
    fi
    @if git ls-files '*package.json' | grep -v '^apps/web-admin/package.json$' | xargs grep -lF '"@kubedesk/web-admin"'; then \
        echo 'No package may depend on @kubedesk/web-admin (AGPL-3.0-only).' >&2; \
        exit 1; \
    fi

# Install and check the TypeScript workspace.
ts:
    pnpm install --frozen-lockfile
    pnpm lint
    pnpm typecheck
    pnpm test
    pnpm licenses:check

# Analyze and test the Flutter workspace (desktop and mobile apps and shared packages).
flutter:
    @if test -f apps/desktop/pubspec.yaml; then \
        flutter pub get --enforce-lockfile; \
        flutter analyze; \
        (cd apps/desktop && dart run tool/merge_l10n.dart --check); \
        (cd apps/mobile && dart run tool/merge_l10n.dart --check); \
        for dir in flutter_packages/kd_bridge flutter_packages/kd_ui apps/desktop apps/mobile; do \
            (cd "$dir" && flutter test) || exit 1; \
        done; \
    else \
        echo "Skipping Flutter checks: apps/desktop/pubspec.yaml is absent."; \
    fi

# Regenerate the apps' localisation sources from lib/l10n/src.
l10n:
    cd apps/desktop && dart run tool/merge_l10n.dart && flutter gen-l10n
    apps/mobile/tool/l10n.sh

# Generate demonstration media offscreen.
media:
    python3 tools/media/build.py

# Run the complete local verification sequence.
ci: fmt-check lint test deny ts flutter

# Cross-compile for Windows with cargo-xwin (set KD_VPX_LIB_DIR and KD_VPX_INCLUDE_DIR for libvpx).
build-windows *args:
    KD_OPUS_LIB_DIR="${KD_OPUS_LIB_DIR:-${KD_VPX_LIB_DIR:-}}" scripts/xwin.sh build {{ args }}

# Package the Windows desktop release as one portable executable with optional installation.
windows-installer:
    {{ if os() == "windows" { "python" } else { "python3" } }} deploy/windows/build-installer.py

# Build the browser core as WebAssembly.
wasm:
    cargo build -p kd-web --target wasm32-unknown-unknown

# Check Linux X11 backends in an isolated local Xvfb container.
linux-test:
    sh tools/linux-test/run.sh

# Build and exercise the Linux release bundle, saving evidence in the given directory.
linux-desktop-test artifacts:
    bash tools/linux-desktop/run.sh {{ quote(artifacts) }}

# Build the Linux deb and AppImage in the Ubuntu 22.04 builder.
linux-desktop-package output arch="amd64":
    bash tools/linux-desktop/run.sh {{ quote(output) }} --package {{ quote(arch) }}

# Exercise the control flow using an installed x86_64 deb.
linux-desktop-test-deb artifacts deb:
    bash tools/linux-desktop/run.sh {{ quote(artifacts) }} --deb {{ quote(deb) }}

# Run isolated local NAT and network impairment scenarios.
netsim scenario="all":
    sh tools/netsim/run.sh {{ quote(scenario) }}

# Build compact sidecar binaries and print their actual byte sizes.
sidecar-size:
    sh crates/kd-sidecar/size.sh

# Regenerate the public C header (requires cbindgen).
sdk-header:
    sh crates/kd-sdk/generate-header.sh

# Regenerate metadata-only Flutter bindings with the matching v2 generator.
frb:
    "${FRB_CODEGEN:-flutter_rust_bridge_codegen}" generate --rust-root crates/kd-flutter --rust-input crate::api --rust-output crates/kd-flutter/src/frb_generated.rs --dart-root flutter_packages/kd_bridge --dart-output flutter_packages/kd_bridge/lib/src/native/generated --dart-entrypoint-class-name KdRust --dart-preamble "// ignore_for_file: directives_ordering, prefer_single_quotes" --type-64bit-int --no-auto-upgrade-dependency --no-build-runner
    cargo fmt -p kd-flutter

# Sign a local macOS build with the configured development certificate.
sign-macos app:
    tools/macos/sign-dev.sh "{{ app }}"

# Build a signed app and compressed macOS disk image.
macos-dmg:
    python3 tools/macos/build-dmg.py
