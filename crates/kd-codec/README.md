# Video codecs

`kd-codec` provides realtime VP8/VP9 with libvpx, operating-system video codecs,
AV1 software decoding with dav1d, and BGRA/NV12/I420 conversion. It has no
capture-backend dependency. H.264 and HEVC implementations come exclusively from
VideoToolbox on Apple platforms, MediaCodec on Android, and Media Foundation on Windows. AV1 encoding requires
hardware; no AV1 software encoder is linked.

Android uses MediaCodec for H.264 encoding and for H.264, VP9, and VP8 decoding.
Decoder availability is probed on the device. MediaCodec can select a system
software codec, including on emulators. Android H.264 uses Annex B, drains
pending output before accepting more input, and may drop a raw frame under
transient encoder backpressure.

Arm64 iOS builds use VideoToolbox for H.264 and HEVC and statically link the
libvpx VP8 and VP9 decoders. Both mobile backends convert output to I420.

## API

```rust
use kd_codec::{EncoderConfig, available_encoders, available_decoders,
    preferred_codec, create_encoder, create_decoder, DecodedFrame};

fn main() -> kd_codec::Result<()> {
    let encoders = available_encoders();
    let decoders = available_decoders(); // Use the receiver's list in a session.
    let kind = preferred_codec(&encoders, &decoders).expect("common video format");
    let config = EncoderConfig { width: 640, height: 360, ..EncoderConfig::default() };
    let mut encoder = create_encoder(kind, config)?;
    let mut decoder = create_decoder(kind)?;
    let mut frame = DecodedFrame::new(640, 360, 1_000_000)?;
    frame.planes[0].fill(16);
    frame.planes[1].fill(128);
    frame.planes[2].fill(128);
    for packet in encoder.encode(&frame.as_raw(), false)? {
        if let Some(decoded) = decoder.decode(&packet)? {
            let bgra = kd_codec::i420_to_bgra(&decoded.as_raw())?;
            assert_eq!(bgra.len(), 640 * 360 * 4);
        }
    }
    Ok(())
}
```

- `available_encoders()` and `available_decoders()` return `Vec<CodecInfo>`.
  Each entry contains `kind` and `hardware`; a format can have multiple backends.
  Platform entries reflect local runtime probes, including successful encoder
  configuration. Windows also submits a probe frame. Capabilities can change
  with device availability; factory errors still need handling.
- `preferred_codec(sender_encoders, receiver_decoders)` chooses hardware AV1,
  hardware HEVC, hardware H.264, VP9, system software H.264, then VP8. Hardware
  refers to the sender; AV1 can pair a hardware sender with a dav1d receiver.
  The function returns `None` if there is no usable common format. Use it for
  each sending direction separately.
- `create_encoder()` and `create_decoder()` prefer hardware for the requested
  format. `create_encoder_with_info()` and `create_decoder_with_info()` select
  an exact hardware/software entry. On Windows, system software H.264 is an
  optional fallback after VP9. When backend creation fails, the session can
  remove that entry and negotiate again.
- `RawFrame` borrows three `Plane` entries with positive byte strides. Use one
  plane for BGRA, two for NV12, and three for I420; leave unused entries empty.
  The final row may omit padding. Chroma dimensions round up for odd sizes, so
  an NV12 UV row contains `2 * ceil(width / 2)` bytes. Platform encoders require
  even width and height; libvpx retains odd-dimension support.
- `to_i420()` converts BGRA/NV12 or copies I420 into owned, packed planes.
  BGRA conversion uses the SIMD paths in `yuv`. NV12 conversion splits chroma
  without a color-space round trip. Platform encoders receive packed NV12.
- The color convention is **BT.709 limited range, 8-bit 4:2:0**. Alpha is ignored
  on input and becomes 255 on BGRA output. VP9 and the platform encoders signal
  this color information. VP8 needs the convention retained outside its stream.
  Other decoder output bit depths or chroma layouts are rejected.
- `pts` uses **microseconds**, preserved across encode/decode. Encoder input
  timestamps must strictly increase; spans exceeding the native codec clock
  are rejected. `set_framerate()` changes frame duration; the caller advances
  capture timestamps at the new cadence. Media Foundation recreates its encoder
  on a frame-rate change and forces a fresh keyframe.
- `set_bitrate()` updates the existing native encoder. libvpx and Media
  Foundation use CBR. VideoToolbox uses an average target plus a one-second
  data-rate limit. Native rate control may overshoot or drop input frames,
  especially at low rates; an empty packet vector represents a dropped frame.
  This API does not impose a transport bandwidth ceiling.
- `request_keyframe()` requests the next successfully submitted frame;
  `encode(..., true)` forces the current one. Periodic requests are bounded by
  `keyframe_interval`. Platform encoders retain a forced request if that frame is
  dropped. Transport loss recovery should request a new independent keyframe.
- Decoders copy visible pixels into owned I420 planes, applying the Media
  Foundation display aperture; no native buffer escapes a call.
  Packets contain at most one displayed frame; invisible frames return `None`.
  This is a realtime stream API, without a container demuxer or a general
  multi-frame drain interface.

H.264 and HEVC packets are **Annex B access units**. Every keyframe includes its
parameter sets (SPS/PPS, or VPS/SPS/PPS), so a new decoder can start there. AV1
packets contain low-overhead OBUs with size fields, without an IVF header.
VP8/VP9 packets retain the original libvpx frame format.

VideoToolbox requires hardware sessions, enables realtime operation, and disables
B-frame reordering. Media Foundation enumerates hardware MFTs separately from
system software transforms, unlocks asynchronous MFTs, enables low latency and
CBR, and handles input/output events. Its COM objects, activation, and teardown
stay on one owned MTA thread. Transforms must accept NV12 system-memory input;
Direct3D surface input is not exposed. A missing GPU or codec extension omits the
corresponding native capability. Per-instance methods require exclusive access;
codec handles are `Send`.

libvpx keeps its realtime deadline, zero lookahead, one-pass CBR, error resilience,
and speed settings 7–9. VP9 uses screen-content tuning, row multithreading, and
tile columns scaled by width and workers. Its nominal keyframe budget is nine
ordinary frames.

## Build

Default features are `libvpx`, `platform`, and `dav1d`. Disable default features
for pixel conversion alone; enable any desired backend individually.

On macOS install libvpx, dav1d, and pkg-config. The native bridges compile against
the installed headers, so no binding generator is required. The build script
requires libvpx >= 1.12 and dav1d >= 1.0. System framework bindings use `objc2`.
AV1 hardware decoding is reported only when VideoToolbox supports it and dav1d
is linked; dav1d supplies validated AV1 sequence metadata for the format
description. Software AV1 decoding uses dav1d directly with one-frame latency.

For arm64 iOS, extract libvpx 1.16.0 and set `KD_VPX_SOURCE_DIR` to its absolute
path before running Cargo or `flutter build ios --simulator --no-codesign`.
Cargo builds a decoder-only archive with the selected Xcode SDK and `make`.
Without `KD_VPX_SOURCE_DIR`, the iOS build prints a warning and decodes only
H.264 and HEVC.
Set `IPHONEOS_DEPLOYMENT_TARGET=13.0` for direct device Cargo builds to match
the Flutter app. The app includes the upstream license and patent grant with
its native core. [libvpx 1.16.0 release source][libvpx-release]

[libvpx-release]: https://github.com/webmproject/libvpx/releases/tag/v1.16.0

For desktop targets, use these native library overrides.

| Library | Header directory | Library directory | Static link switch |
| --- | --- | --- | --- |
| libvpx | `KD_VPX_INCLUDE_DIR` (contains `vpx/`) | `KD_VPX_LIB_DIR` | `KD_VPX_STATIC=1` |
| dav1d | `KD_DAV1D_INCLUDE_DIR` (contains `dav1d/`) | `KD_DAV1D_LIB_DIR` | `KD_DAV1D_STATIC=1` |

For each library set both directory overrides together, or leave both unset for
pkg-config. Dynamic linking is the default. Header and library versions must
match. On Windows, unset dav1d directories disable that backend without failing
construction of the rest of the crate; the build never probes a Unix host's
dav1d for a Windows target. Set the directories to enable a target library
(`dav1d.lib` for a static MSVC build). Without it, software AV1 is unavailable;
a usable hardware AV1 MFT can still be reported.

For Windows MSVC provide libvpx built for `x64-windows-static-md` (`vpx.lib`) and
an LLVM toolchain exposing `clang-cl` and `llvm-lib` for `cargo-xwin`:

```sh
export KD_VPX_INCLUDE_DIR="$VCPKG_ROOT/installed/x64-windows-static-md/include"
export KD_VPX_LIB_DIR="$VCPKG_ROOT/installed/x64-windows-static-md/lib"
export KD_VPX_STATIC=1
just build-windows -p kd-codec --examples
```

`cargo xwin check -p kd-codec --target x86_64-pc-windows-msvc` compiles native
bridges but does not link executables. An actual build requires the target
libraries. The bridges use `/MD`, matching the default dynamic MSVC CRT; retain
Rust's default CRT setting. A dynamic build requires import libraries at build
time and the corresponding DLLs at runtime.

## Validation and benchmark

```sh
cargo test -p kd-codec --all-targets -- --nocapture
cargo test -p kd-codec --no-default-features
cargo clippy --all-targets -- -D warnings
cargo deny check
cargo run -p kd-codec --example capabilities
cargo run -p kd-codec --release --example bench
```

A sandbox that blocks VideoToolbox's service can hide otherwise available
hardware encoders. Run hardware tests in a local environment with access to
that service and inspect the reported capabilities and skip reasons.

The benchmark encodes/decodes 300 synthetic frames per available encoder at
1920×1080 (4000 kbps) and 2560×1440 (8000 kbps), at 30 fps. It prints capability
lists and CSV rows identifying each hardware/software backend. Every available
AV1 decoder also decodes the four-frame 64×64 fixture repeatedly for 300 calls.
That decode-only result measures a small fixture and is separate from the
full-resolution roundtrips. Frame generation and BGRA conversion are outside
the timers; codec input/output copies and Windows worker dispatch are included.
The initial keyframe is included and no wall-clock pacing is applied.

`tests/fixtures/screen-av1.ivf` is generated entirely from synthetic pixels by
`tests/fixtures/generate_av1.py` using an installed SVT-AV1 CLI. It contains four
8-bit I420 low-delay frames with BT.709 metadata. No external media or software
encoder is linked or packaged. To regenerate it:

```sh
python3 crates/kd-codec/tests/fixtures/generate_av1.py
```
