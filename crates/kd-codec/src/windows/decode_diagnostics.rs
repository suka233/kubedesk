use std::collections::VecDeque;

use anyhow::{Context, ensure};
use windows::Win32::Graphics::Direct3D11::{D3D11_TEXTURE2D_DESC, ID3D11Texture2D};

use super::*;

fn describe_media(media: &IMFMediaType) -> String {
    // SAFETY: these are typed attributes of a live media type on the owner MTA.
    unsafe {
        let subtype = media.GetGUID(&MF_MT_SUBTYPE);
        let size = media
            .GetUINT64(&MF_MT_FRAME_SIZE)
            .map(|size| ((size >> 32) as u32, size as u32));
        let stride = media.GetUINT32(&MF_MT_DEFAULT_STRIDE);
        let aperture = size
            .as_ref()
            .ok()
            .map(|&(width, height)| display_aperture(media, width, height));
        format!("subtype={subtype:?} size={size:?} stride={stride:?} aperture={aperture:?}")
    }
}

pub(super) fn print_output_types(candidate: &Transform, stage: &str) {
    println!("  output types {stage}:");
    for index in 0..128 {
        // SAFETY: all results belong to this test's live transform and MTA.
        match unsafe {
            candidate
                .transform
                .GetOutputAvailableType(candidate.output, index)
        } {
            Ok(media) => println!("    [{index}] {}", describe_media(&media)),
            Err(error) => {
                println!(
                    "    [{index}] GetOutputAvailableType HRESULT={}",
                    error.code()
                );
                break;
            }
        }
    }
}

pub(super) fn print_selected_output(candidate: &Transform) {
    // SAFETY: these interfaces and their attributes are queried on the owner MTA.
    unsafe {
        match candidate.transform.GetOutputCurrentType(candidate.output) {
            Ok(media) => println!("  selected output: {}", describe_media(&media)),
            Err(error) => println!("  GetOutputCurrentType HRESULT={}", error.code()),
        }
        match candidate.transform.GetOutputStreamInfo(candidate.output) {
            Ok(info) => println!(
                "  GetOutputStreamInfo flags={:#010x} provides_samples={} can_provide_samples={} bytes={} alignment={}",
                info.dwFlags,
                info.dwFlags & MFT_OUTPUT_STREAM_PROVIDES_SAMPLES.0 as u32 != 0,
                info.dwFlags & MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES.0 as u32 != 0,
                info.cbSize,
                info.cbAlignment,
            ),
            Err(error) => println!("  GetOutputStreamInfo HRESULT={}", error.code()),
        }
        match candidate
            .transform
            .GetOutputStreamAttributes(candidate.output)
        {
            Ok(attributes) => println!(
                "  output attributes: bind_flags={:?} usage={:?} shared={:?} shared_without_mutex={:?}",
                attributes.GetUINT32(&MF_SA_D3D11_BINDFLAGS),
                attributes.GetUINT32(&MF_SA_D3D11_USAGE),
                attributes.GetUINT32(&MF_SA_D3D11_SHARED),
                attributes.GetUINT32(&MF_SA_D3D11_SHARED_WITHOUT_MUTEX),
            ),
            Err(error) => println!("  GetOutputStreamAttributes HRESULT={}", error.code()),
        }
    }
}

pub(super) fn print_sample(sample: &IMFSample, stream_flags: u32) {
    // SAFETY: the output sample is still live. GetResource writes an owning
    // pointer of the requested interface to the initialized local slot.
    unsafe {
        let count = sample.GetBufferCount();
        println!(
            "  output sample: time_100ns={:?} buffers={count:?} stream_flags={stream_flags:#010x}",
            sample.GetSampleTime()
        );
        for index in 0..count.unwrap_or(0) {
            let buffer = sample.GetBufferByIndex(index);
            let dxgi = buffer.and_then(|buffer| buffer.cast::<IMFDXGIBuffer>());
            match dxgi {
                Ok(dxgi) => {
                    println!(
                        "    buffer[{index}] QI IMFDXGIBuffer=S_OK subresource={:?}",
                        dxgi.GetSubresourceIndex()
                    );
                    let mut texture: Option<ID3D11Texture2D> = None;
                    let resource = dxgi.GetResource(
                        &ID3D11Texture2D::IID,
                        (&mut texture as *mut Option<ID3D11Texture2D>).cast(),
                    );
                    if let Some(texture) = texture {
                        let mut desc = D3D11_TEXTURE2D_DESC::default();
                        texture.GetDesc(&mut desc);
                        println!("    texture: {desc:?}");
                    } else {
                        println!("    GetResource ID3D11Texture2D={resource:?}");
                    }
                }
                Err(error) => println!(
                    "    buffer[{index}] QI IMFDXGIBuffer HRESULT={}",
                    error.code()
                ),
            }
        }
    }
}

#[test]
#[ignore = "diagnoses Windows system video decoders on a D3D11 video adapter"]
fn system_decoder_d3d11_diagnostics() -> Result<()> {
    let _runtime = Runtime::new()?;
    let adapter = default_d3d11_adapter()?;
    let device = DecodeDevice::new(adapter)?;
    println!("DXGI adapter LUID={adapter:#018x}");
    for kind in [CodecKind::H264, CodecKind::H265, CodecKind::Av1] {
        let info = CodecInfo {
            kind,
            hardware: false,
        };
        let packets = decoder::probe_packets(kind).expect("system decoder fixture");
        let input = (kind != CodecKind::H264)
            .then(|| decoder::InputType::from_packet(kind, &packets[0].data))
            .transpose()?;
        let activations = Activations::new(info, false, None)?;
        println!(
            "{kind:?}: {} software-registered candidate(s)",
            activations.count
        );
        for activation in activations.values().iter().flatten() {
            let name = attribute_string(activation, &MFT_FRIENDLY_NAME_Attribute);
            for device in [None, Some(device.clone())] {
                let d3d11 = device.is_some();
                println!("{kind:?} {name:?} requested_d3d11={d3d11}");
                if let Err(error) =
                    trace_decoder(activation, info, device, input.as_ref(), &packets)
                {
                    println!("  setup failed: {error}");
                }
            }
        }
    }
    Ok(())
}

fn trace_decoder(
    activation: &IMFActivate,
    info: CodecInfo,
    device: Option<DecodeDevice>,
    input: Option<&decoder::InputType>,
    packets: &[EncodedPacket; 3],
) -> Result<()> {
    let mut candidate = Transform::activate_decoder(activation, info, device)?;
    candidate.diagnose_decoder = true;
    candidate.event_wait_limit = DECODE_OUTPUT_WAIT_LIMIT;
    candidate.configure(None, input)?;
    for (index, packet) in packets.iter().enumerate() {
        println!("  submit frame {} pts_us={}", index + 1, packet.pts);
        let frame = candidate.decode(packet).and_then(|frame| {
            if candidate.decode_device.is_some() {
                decoder::wait_for_probe_output(frame, || candidate.poll_decoder())
            } else {
                Ok(frame)
            }
        });
        let frame = frame.and_then(|frame| {
            if let Some(DecoderOutput::Native(frame)) = &frame {
                let crate::DecodedSurface::D3d11(surface) = &frame.surface;
                surface
                    .shared_bgra()
                    .map_err(|reason| error("share decoded texture", reason))?;
            }
            Ok(frame.map(|frame| frame.geometry()))
        });
        println!("  visible output: {frame:?}");
    }
    Ok(())
}

#[test]
#[ignore = "checks window-stream pixels on a Windows D3D11 video adapter"]
fn window_stream_d3d11_pixels() -> anyhow::Result<()> {
    use crate::window_decode_pattern::{SIZE, packets};

    let _runtime = Runtime::new()?;
    let adapter = default_d3d11_adapter()?;
    let consumer = DecodeDevice::new(adapter)?;
    let available = crate::available_decoders();
    let mut failed = 0;
    println!("DXGI adapter LUID={adapter:#018x}, window size={SIZE:?}");
    for (kind, fixture) in [
        (
            CodecKind::H264,
            include_bytes!("../../tests/fixtures/window-h264.bin").as_slice(),
        ),
        (
            CodecKind::H265,
            include_bytes!("../../tests/fixtures/window-hevc.bin").as_slice(),
        ),
    ] {
        let Some(info) = available
            .iter()
            .copied()
            .filter(|info| info.kind == kind)
            .max_by_key(|info| info.hardware)
        else {
            println!("{kind:?}: no decoder exposed by the platform");
            failed += usize::from(kind == CodecKind::H264);
            continue;
        };
        let packets = packets(fixture)?;
        for target in [DecodeTarget::Cpu, DecodeTarget::D3d11(adapter)] {
            println!("{info:?}, requested output: {target:?}");
            if let Err(error) = verify_window_outputs(info, &packets, target, &consumer) {
                println!("  failed: {error:#}");
                failed += 1;
            }
        }
    }
    ensure!(failed == 0, "{failed} decoder checks failed");
    Ok(())
}

fn verify_window_outputs(
    info: CodecInfo,
    packets: &[EncodedPacket],
    target: DecodeTarget,
    consumer: &DecodeDevice,
) -> anyhow::Result<()> {
    use crate::window_decode_pattern::{SIZE, verify_pixels};

    let mut decoder = crate::create_presentation_decoder(info, target)?;
    if let Some(reason) = decoder.native_output_fallback() {
        anyhow::bail!("native output unavailable: {reason}");
    }
    let mut decoder_texture = None;
    let mut last_native_frame = None;
    for (index, packet) in packets.iter().enumerate() {
        let frame = decoder
            .decode_for_presentation(packet)
            .and_then(|frame| {
                decoder::wait_for_probe_output(frame, || decoder.poll_for_presentation())
            })
            .with_context(|| format!("decode frame {index} at {} µs", packet.pts))?
            .with_context(|| format!("no output for frame {index} before the next packet"))?;
        ensure!(
            frame.geometry() == (SIZE.0, SIZE.1, packet.pts),
            "frame {index}: unexpected geometry or PTS {:?}",
            frame.geometry()
        );
        let (tile, background) = match (target, frame) {
            (DecodeTarget::Cpu, DecoderOutput::Cpu(frame)) => {
                verify_pixels(&crate::i420_to_bgra(&frame.as_raw())?, index)?
            }
            (DecodeTarget::D3d11(_), DecoderOutput::Native(frame)) => {
                let crate::DecodedSurface::D3d11(surface) = &frame.surface;
                let handle = surface
                    .shared_bgra()
                    .map_err(|e| error("share BGRA", e))?
                    .handle();
                let count = surface.output_texture_count();
                if let Some((previous, _)) = &decoder_texture {
                    assert_eq!(handle, *previous);
                }
                assert_eq!(count.live(), 1);
                decoder_texture = Some((handle, count));
                // Import before readback can flush more work on the decoder's device.
                let imported = consumer.read_shared_bgra(surface);
                let local = frame.read_bgra().context("read decoder BGRA texture")?;
                let samples = verify_pixels(&local, index).context("decoder BGRA texture")?;
                let imported = imported.context("read BGRA texture through its share handle")?;
                verify_pixels(&imported, index).context("imported BGRA texture")?;
                ensure!(imported == local, "frame {index}: BGRA changed on import");
                if index + 1 == packets.len() {
                    last_native_frame = Some(frame);
                }
                samples
            }
            _ => anyhow::bail!("frame {index}: unexpected decoder output for {target:?}"),
        };
        if index == 0 || index + 1 == packets.len() {
            println!(
                "  frame {index} pts_us={}: tile={tile:?} background={background:?}",
                packet.pts
            );
        }
    }
    drop(decoder);
    if let (Some((_, count)), Some(last)) = (decoder_texture, last_native_frame) {
        assert_eq!(count.imports_created(), 1);
        // Dropping the decoder closes its worker channel. The owner MTA
        // releases the transform and its textures asynchronously.
        let deadline = Instant::now() + WORKER_TIMEOUT;
        while !count.retired() && Instant::now() < deadline {
            thread::sleep(DECODE_OUTPUT_POLL_INTERVAL);
        }
        ensure!(count.retired(), "decoder did not retire its output pool");
        assert_eq!(count.live(), 1);
        verify_pixels(&last.read_bgra()?, packets.len() - 1)?;
        drop(last);
        while count.live() != 0 && Instant::now() < deadline {
            thread::sleep(DECODE_OUTPUT_POLL_INTERVAL);
        }
        ensure!(
            count.live() == 0,
            "decoder worker did not release its BGRA slot"
        );
    }
    println!("  verified pixels and PTS for {} pictures", packets.len());
    Ok(())
}

#[test]
#[ignore = "runs the H.264 presentation decoder on a Windows D3D11 video adapter"]
fn h264_d3d11_decode_1080p60() -> anyhow::Result<()> {
    verify_d3d11_decode_1080p60(CodecInfo {
        kind: CodecKind::H264,
        hardware: false,
    })
}

#[test]
#[ignore = "runs the HEVC presentation decoder on a Windows D3D11 video adapter"]
fn hevc_d3d11_decode_1080p60() -> anyhow::Result<()> {
    let info = crate::available_decoders()
        .into_iter()
        .filter(|info| info.kind == CodecKind::H265)
        .max_by_key(|info| info.hardware)
        .context("HEVC decoder not exposed by the platform")?;
    verify_d3d11_decode_1080p60(info)
}

fn verify_d3d11_decode_1080p60(info: CodecInfo) -> anyhow::Result<()> {
    const SIZE: (u32, u32) = (1920, 1080);
    let fixture = std::env::var_os("KD_DECODE_FIXTURE").context("set KD_DECODE_FIXTURE")?;
    let data = std::fs::read(&fixture).with_context(|| format!("read {fixture:?}"))?;
    let packets = recorded_packets(&data)?;
    let _runtime = Runtime::new()?;
    let adapter = default_d3d11_adapter()?;
    println!(
        "{info:?} DXGI adapter LUID={adapter:#018x}, {} packets",
        packets.len()
    );
    let mut decoder =
        crate::create_presentation_decoder_with_size(info, DecodeTarget::D3d11(adapter), SIZE)?;
    if let Some(reason) = decoder.native_output_fallback() {
        anyhow::bail!("native output unavailable: {reason}");
    }

    // Keep the input clock independent of completion so the test can expose
    // frames that fall behind while the next compressed pictures are submitted.
    let mut submitted = Vec::with_capacity(packets.len());
    let mut completion_us = Vec::with_capacity(packets.len());
    let start = Instant::now();
    let deadline = start + frame_offset(packets.len()) + Duration::from_secs(2);
    while completion_us.len() < packets.len() {
        let now = Instant::now();
        ensure!(
            now < deadline,
            "only {} of {} frames completed before the deadline",
            completion_us.len(),
            packets.len()
        );
        let next_input = start + frame_offset(submitted.len());
        let frame = match packets.get(submitted.len()) {
            Some(packet) if now >= next_input => {
                submitted.push(now);
                decoder.decode_for_presentation(packet)
            }
            _ if completion_us.len() < submitted.len() => {
                thread::sleep(DECODE_OUTPUT_POLL_INTERVAL);
                decoder.poll_for_presentation()
            }
            _ => {
                thread::sleep(next_input - now);
                continue;
            }
        }
        .with_context(|| format!("after submitting {} packets", submitted.len()))?;
        let Some(frame) = frame else {
            continue;
        };
        let index = completion_us.len();
        let elapsed = submitted[index].elapsed().as_micros();
        let pts = packets[index].pts;
        ensure!(
            frame.geometry() == (SIZE.0, SIZE.1, pts),
            "frame {index}: expected {SIZE:?} at {pts} µs, got {:?}",
            frame.geometry()
        );
        let DecoderOutput::Native(crate::NativeDecodedFrame {
            surface: crate::DecodedSurface::D3d11(surface),
            ..
        }) = frame
        else {
            anyhow::bail!("frame {index}: expected a native D3D11 surface");
        };
        surface
            .shared_bgra()
            .map_err(|reason| error("share BGRA", reason))?;
        completion_us.push(elapsed);
        println!("frame={index} pts_us={pts} completion_us={elapsed} path=d3d11");
    }
    let elapsed = start.elapsed();
    completion_us.sort_unstable();
    let p95 = (completion_us.len() * 95).div_ceil(100) - 1;
    println!(
        "completed={} 1920x1080 input_fps=60 measured_fps={:.2} elapsed_ms={} completion_us_min={} p95={} max={}",
        completion_us.len(),
        completion_us.len() as f64 / elapsed.as_secs_f64(),
        elapsed.as_millis(),
        completion_us[0],
        completion_us[p95],
        completion_us[completion_us.len() - 1],
    );
    Ok(())
}

fn frame_offset(index: usize) -> Duration {
    Duration::from_micros(index as u64 * 1_000_000 / 60)
}

fn recorded_packets(mut bytes: &[u8]) -> anyhow::Result<Vec<EncodedPacket>> {
    // The VideoToolbox recorder writes a keyframe flag, i64 PTS, u32 length,
    // and one Annex B access unit per record.
    let mut packets: Vec<EncodedPacket> = Vec::new();
    while !bytes.is_empty() {
        let (header, body) = bytes
            .split_first_chunk::<13>()
            .context("truncated packet header")?;
        let keyframe = header[0] == 1;
        ensure!(header[0] <= 1, "invalid keyframe flag");
        let pts = i64::from_le_bytes(header[1..9].try_into()?);
        let length = u32::from_le_bytes(header[9..].try_into()?) as usize;
        let (packet, next) = body.split_at_checked(length).context("truncated packet")?;
        if let Some(first) = packets.first() {
            let expected = first
                .pts
                .checked_add(frame_offset(packets.len()).as_micros() as i64);
            ensure!(Some(pts) == expected, "expected 60 fps timestamps");
        } else {
            ensure!(
                keyframe,
                "expected a keyframe at the start of the recording"
            );
        }
        packets.push(EncodedPacket {
            data: packet.to_vec(),
            keyframe,
            pts,
        });
        bytes = next;
    }
    ensure!(
        packets.len() >= 600,
        "expected at least 600 recorded frames"
    );
    Ok(packets)
}

#[test]
#[ignore = "compares AV1 encoder and system decoder at 1080 and 1088 lines on Windows"]
fn av1_1080p_codec_diagnostics() -> anyhow::Result<()> {
    let _runtime = Runtime::new()?;
    let adapter = default_d3d11_adapter()?;
    let mut failed = 0;
    for height in [1080, 1088] {
        for fps in [60, 120] {
            println!("AV1 1920x{height} at {fps} fps:");
            if let Err(error) = av1_roundtrip(height, fps, adapter) {
                println!("  failed: {error:#}");
                failed += 1;
            }
        }
    }
    ensure!(failed == 0, "{failed} AV1 codec combinations failed");
    Ok(())
}

fn av1_roundtrip(height: u32, fps: u32, adapter: u64) -> anyhow::Result<()> {
    let width = 1920;
    let mut encoder = Encoder::preferred(
        CodecKind::Av1,
        EncoderConfig {
            width,
            height,
            framerate: fps,
            bitrate_kbps: 30_000,
            ..EncoderConfig::default()
        },
    )
    .context("open hardware AV1 encoder")?;
    let mut pixels = DecodedFrame::new(width, height, 0)?;
    pixels.planes[1].fill(128);
    pixels.planes[2].fill(128);
    let mut packets = Vec::new();
    for index in 0..48 {
        pixels.pts = i64::from(index) * 1_000_000 / i64::from(fps);
        pixels.planes[0].fill(16);
        let left = 64 + index as usize * 4;
        for row in pixels.planes[0]
            .chunks_exact_mut(width as usize)
            .skip(48)
            .take(96)
        {
            row[left..left + 96].fill(235);
        }
        packets.extend(
            encoder
                .encode(&pixels.as_raw(), index == 0)
                .with_context(|| format!("encode input {index}"))?,
        );
    }
    drop(encoder);
    ensure!(
        packets.len() >= 32,
        "encoder supplied {} packets",
        packets.len()
    );
    ensure!(
        packets[0].keyframe,
        "first encoded packet lacks a clean point"
    );
    for pair in packets.windows(2) {
        ensure!(
            pair[0].pts < pair[1].pts,
            "encoder PTS {} followed by {}",
            pair[0].pts,
            pair[1].pts
        );
    }
    let input = decoder::InputType::from_packet(CodecKind::Av1, &packets[0].data)?;
    println!(
        "  encoded {} packets, sequence maximum={:?}",
        packets.len(),
        input.dimensions
    );
    for target in [DecodeTarget::Cpu, DecodeTarget::D3d11(adapter)] {
        println!("  requested output: {target:?}");
        verify_av1_outputs(&packets, (width, height), target)?;
    }
    Ok(())
}

fn verify_av1_outputs(
    packets: &[EncodedPacket],
    (width, height): (u32, u32),
    target: DecodeTarget,
) -> anyhow::Result<()> {
    let info = CodecInfo {
        kind: CodecKind::Av1,
        hardware: false,
    };
    let mut candidate = crate::create_presentation_decoder_with_size(info, target, (width, height))
        .context("open system AV1 decoder")?;
    let mut decoded = 0;
    let mut waiting = VecDeque::new();
    let mut retained = Vec::new();
    for (index, packet) in packets.iter().enumerate() {
        waiting.push_back(packet.pts);
        let mut frame = candidate
            .decode_for_presentation(packet)
            .with_context(|| format!("decode packet {index} at {} µs", packet.pts))?;
        if candidate.buffers_frames() {
            frame = decoder::wait_for_probe_output(frame, || candidate.poll_for_presentation())?;
        }
        if let Some(frame) = frame {
            let (actual_width, actual_height, pts) = frame.geometry();
            ensure!(
                (actual_width, actual_height) == (width, height),
                "decoded {actual_width}x{actual_height} at {pts} µs, expected {width}x{height}"
            );
            ensure!(
                waiting.pop_front() == Some(pts),
                "unexpected decoded PTS {pts} µs after packet {index}"
            );
            if let DecodeTarget::D3d11(adapter) = target {
                let DecoderOutput::Native(frame) = frame else {
                    anyhow::bail!("expected a D3D11 output for packet {index}");
                };
                let crate::DecodedSurface::D3d11(surface) = &frame.surface;
                let shared = surface
                    .shared_bgra()
                    .map_err(|reason| error("share decoded texture", reason))?;
                ensure!(shared.adapter() == adapter, "unexpected output adapter");
                // Keep older decoded pictures leased while processing new ones.
                if retained.len() < 8 {
                    retained.push(frame);
                }
            }
            decoded += 1;
        }
    }
    println!(
        "  decoded {decoded}/{} packets with matching geometry and PTS",
        packets.len()
    );
    ensure!(decoded >= 32, "too few frames decoded");
    if matches!(target, DecodeTarget::D3d11(_)) {
        drop(candidate);
        let bgra = retained[0].read_bgra()?;
        ensure!(bgra.len() == width as usize * height as usize * 4);
        let inside_first_rectangle = (80 * width as usize + 96) * 4;
        ensure!(
            bgra[inside_first_rectangle..inside_first_rectangle + 3]
                .iter()
                .all(|&value| value > 128),
            "retained texture no longer contains the first frame"
        );
    }
    Ok(())
}
