#[cfg(target_os = "windows")]
use std::{
    thread,
    time::{Duration, Instant},
};
#[cfg(target_os = "windows")]
use windows::{
    Win32::Media::MediaFoundation::{
        IMFActivate, IMFMediaType, MF_MT_FRAME_SIZE, MF_MT_MPEG_SEQUENCE_HEADER,
        MF_MT_VIDEO_PROFILE, MF_NALU_LENGTH_SET, MFT_FRIENDLY_NAME_Attribute,
        eAVEncH265VProfile_Main_420_8, eAVEncH265VProfile_Main_420_10,
        eAVEncH265VProfile_MainStill_420_8,
    },
    core::GUID,
};

#[cfg(target_os = "windows")]
use super::{
    Activations, CBR, DECODE_OUTPUT_POLL_INTERVAL, DECODE_OUTPUT_WAIT_LIMIT, DecodeDevice,
    Transform, attribute_string, error, media_type, mf, subtype,
};
#[cfg(target_os = "windows")]
use crate::{CodecInfo, DecodedSurface, DecoderOutput, EncodedPacket, NativeDecodedFrame};
use crate::{CodecKind, Error, Result, native};

pub(super) const PROBE_DIMENSIONS: (u32, u32) = (320, 192);
#[cfg(target_os = "windows")]
const GPU_PROBE_WAIT_LIMIT: Duration = Duration::from_millis(150);

pub(super) fn probe_access_units(kind: CodecKind) -> Option<[&'static [u8]; 3]> {
    // Packet boundaries from the encoded fixture. Each sample carries one picture.
    let (bytes, second, third): (&[u8], _, _) = match kind {
        CodecKind::H264 => (
            include_bytes!(concat!(
                env!("CARGO_MANIFEST_DIR"),
                "/tests/fixtures/mf-probe.h264"
            )),
            151,
            187,
        ),
        CodecKind::H265 => (
            include_bytes!(concat!(
                env!("CARGO_MANIFEST_DIR"),
                "/tests/fixtures/mf-probe.hevc"
            )),
            219,
            268,
        ),
        CodecKind::Av1 => (
            include_bytes!(concat!(
                env!("CARGO_MANIFEST_DIR"),
                "/tests/fixtures/mf-probe.obu"
            )),
            91,
            117,
        ),
        _ => return None,
    };
    Some([&bytes[..second], &bytes[second..third], &bytes[third..]])
}

#[cfg(target_os = "windows")]
pub(super) fn probe_packets(kind: CodecKind) -> Option<[EncodedPacket; 3]> {
    let units = probe_access_units(kind)?;
    let mut packets = std::array::from_fn(|index| EncodedPacket {
        data: units[index].to_vec(),
        keyframe: index == 0,
        pts: [123_000, 156_333, 189_667][index],
    });
    if kind == CodecKind::H264
        && let Some(data) = crate::h264::SpsCache::default().rewrite_packet(&packets[0].data)
    {
        packets[0].data = data;
    }
    Some(packets)
}

#[cfg(target_os = "windows")]
pub(super) fn verify_probe_frames(
    packets: &[EncodedPacket; 3],
    d3d11: bool,
    mut decode: impl FnMut(&EncodedPacket) -> Result<Option<DecoderOutput>>,
) -> Result<()> {
    let mut verified = false;
    for (index, packet) in packets.iter().enumerate() {
        let number = index + 1;
        let frame = match decode(packet) {
            Err(Error::DecodeOutputTimedOut { pts }) if d3d11 && pts == packet.pts => continue,
            result => result?,
        };
        let frame = frame.ok_or_else(|| {
            error(
                "decode probe frame",
                format_args!("no output for frame {number} at {} µs", packet.pts),
            )
        })?;
        let (width, height, pts) = frame.geometry();
        if (width, height) != PROBE_DIMENSIONS || pts != packet.pts {
            return Err(error(
                "decode probe frame",
                format_args!(
                    "frame {number}: expected {}x{} at {} µs, got {width}x{height} at {pts} µs",
                    PROBE_DIMENSIONS.0, PROBE_DIMENSIONS.1, packet.pts,
                ),
            ));
        }
        if d3d11 {
            let DecoderOutput::Native(NativeDecodedFrame {
                surface: DecodedSurface::D3d11(surface),
                ..
            }) = frame
            else {
                return Err(error(
                    "decode probe frame",
                    format_args!("frame {number}: expected a D3D11 surface"),
                ));
            };
            surface.shared_bgra().map_err(|reason| {
                error(
                    "present decoder probe frame",
                    format_args!("frame {number}: {reason}"),
                )
            })?;
        }
        verified = true;
    }
    if !verified {
        return Err(error("decode probe frame", "no completed output"));
    }
    Ok(())
}

#[cfg(target_os = "windows")]
pub(super) fn wait_for_probe_output(
    mut frame: Option<DecoderOutput>,
    mut poll: impl FnMut() -> Result<Option<DecoderOutput>>,
) -> Result<Option<DecoderOutput>> {
    let started = Instant::now();
    // Allow the submitted picture to finish while withholding the next input.
    while frame.is_none() && started.elapsed() < GPU_PROBE_WAIT_LIMIT {
        thread::sleep(DECODE_OUTPUT_POLL_INTERVAL);
        frame = poll()?;
    }
    Ok(frame)
}

#[cfg(target_os = "windows")]
impl Transform {
    pub(super) fn activate_decoder(
        activation: &IMFActivate,
        info: CodecInfo,
        device: Option<DecodeDevice>,
    ) -> Result<Self> {
        let mut instance = Self::activate(activation, info, None, CBR)?;
        instance.decode_device = device;
        Ok(instance)
    }

    pub(super) fn open_decoder(info: CodecInfo, device: Option<DecodeDevice>) -> Result<Self> {
        let candidate = Self::select_decoder(info, device.as_ref())?;
        if info.kind == CodecKind::H264 && device.is_none() {
            return Ok(candidate);
        }
        // Reopen the verified candidate so the real stream starts with its
        // own media types, reference pictures and timestamp base.
        let activation = candidate.activation.clone();
        drop(candidate);
        let mut decoder = Self::activate_decoder(&activation, info, device)?;
        if info.kind == CodecKind::H264 {
            decoder.configure(None, None)?;
        }
        Ok(decoder)
    }

    pub(super) fn select_decoder(info: CodecInfo, device: Option<&DecodeDevice>) -> Result<Self> {
        let d3d11 = device.is_some();
        let packets = if d3d11 || info.kind != CodecKind::H264 {
            probe_packets(info.kind)
        } else {
            None
        };
        let input = packets
            .as_ref()
            .filter(|_| info.kind != CodecKind::H264)
            .map(|packets| InputType::from_packet(info.kind, &packets[0].data))
            .transpose()?;
        let activations = Activations::new(info, false, None)?;
        tracing::debug!(
            codec = ?info.kind, hardware = info.hardware, d3d11, candidates = activations.count,
            "Media Foundation decoder candidates"
        );
        let mut last_error = Error::UnsupportedCodec(info.kind);
        for activation in activations.values().iter().flatten() {
            let result = (|| {
                let mut candidate = Self::activate_decoder(activation, info, device.cloned())?;
                candidate.configure(None, input.as_ref())?;
                if let Some(packets) = &packets {
                    candidate.event_wait_limit = DECODE_OUTPUT_WAIT_LIMIT;
                    verify_probe_frames(packets, d3d11, |packet| {
                        let frame = candidate.decode(packet)?;
                        if d3d11 {
                            wait_for_probe_output(frame, || candidate.poll_decoder())
                        } else {
                            Ok(frame)
                        }
                    })
                    .map_err(|reason| {
                        // Candidates share a D3D11 device. An unfinished GPU
                        // batch stays on it even after this candidate is dropped.
                        if candidate
                            .decode_device
                            .as_ref()
                            .is_some_and(DecodeDevice::has_gpu_work)
                            && !matches!(reason, Error::NativeDecode(_))
                        {
                            Error::NativeDecode(Box::new(reason))
                        } else {
                            reason
                        }
                    })?;
                }
                Ok(candidate)
            })();
            let mft = attribute_string(activation, &MFT_FRIENDLY_NAME_Attribute);
            match result {
                Ok(candidate) => {
                    if packets.is_some() {
                        tracing::debug!(codec = ?info.kind, hardware = info.hardware, d3d11, ?mft, "Media Foundation decoder probe verified");
                    }
                    return Ok(candidate);
                }
                Err(error) => {
                    tracing::trace!(codec = ?info.kind, hardware = info.hardware, d3d11, ?mft, %error, "Media Foundation decoder probe rejected candidate");
                    if matches!(error, Error::NativeDecode(_)) {
                        return Err(error);
                    }
                    last_error = error;
                }
            }
        }
        Err(last_error)
    }
}

#[cfg(any(target_os = "windows", test))]
pub(super) fn hevc_sample_lengths(data: &[u8], nals: &[&[u8]]) -> Vec<u8> {
    // The validated Annex B slices point into this sample. Each DWORD covers
    // the bytes up to the next start code, including its own start code.
    let boundaries = nals.iter().skip(1).map(|nal| {
        let start = nal.as_ptr().addr() - data.as_ptr().addr() - 3;
        start - usize::from(data[start - 1] == 0)
    });
    let mut lengths = Vec::with_capacity(nals.len() * size_of::<u32>());
    let mut start = 0;
    for end in boundaries.chain(std::iter::once(data.len())) {
        // Media Foundation input buffers have already been bounded to u32.
        lengths.extend_from_slice(&((end - start) as u32).to_le_bytes());
        start = end;
    }
    lengths
}

pub(super) struct InputType {
    pub(super) dimensions: (u32, u32),
    hevc: Option<HevcConfig>,
}

struct HevcConfig {
    profile: u32,
    parameter_sets: Vec<u8>,
}

impl InputType {
    pub(super) fn from_packet(kind: CodecKind, data: &[u8]) -> Result<Self> {
        let input = match kind {
            CodecKind::H265 => {
                let nals = native::annex_b(data)?;
                let sps = nals
                    .iter()
                    .find(|nal| native::nal_type(kind, nal) == 33)
                    .ok_or(Error::InvalidPacket("missing HEVC sequence parameters"))?;
                let (profile, dimensions) = hevc_picture(sps)
                    .ok_or(Error::InvalidPacket("invalid HEVC sequence parameters"))?;
                let mut parameter_sets = Vec::new();
                for nal_type in 32..=34 {
                    let start = parameter_sets.len();
                    for &nal in nals
                        .iter()
                        .filter(|nal| native::nal_type(kind, nal) == nal_type)
                    {
                        parameter_sets.extend_from_slice(&[0, 0, 0, 1]);
                        parameter_sets.extend_from_slice(nal);
                    }
                    // The optional media-type blob describes a complete set.
                    if parameter_sets.len() == start {
                        parameter_sets.clear();
                        break;
                    }
                }
                Self {
                    dimensions,
                    hevc: Some(HevcConfig {
                        profile,
                        parameter_sets,
                    }),
                }
            }
            CodecKind::Av1 => {
                let sequence = native::av1_sequence(data)?
                    .ok_or(Error::InvalidPacket("missing AV1 sequence header"))?;
                let dimensions = av1_dimensions(sequence)
                    .ok_or(Error::InvalidPacket("invalid AV1 sequence header"))?;
                Self {
                    dimensions,
                    hevc: None,
                }
            }
            _ => unreachable!("decoder with bitstream dimensions"),
        };
        crate::frame::validate_dimensions(input.dimensions.0, input.dimensions.1)
            .map_err(|_| Error::InvalidPacket("invalid coded frame dimensions"))?;
        Ok(input)
    }

    #[cfg(target_os = "windows")]
    pub(super) fn media_type(&self, kind: CodecKind) -> Result<IMFMediaType> {
        let media = sized_video_type(subtype(kind), self.dimensions)?;
        if let Some(hevc) = &self.hevc {
            let profile = match hevc.profile {
                1 => Some(eAVEncH265VProfile_Main_420_8),
                2 => Some(eAVEncH265VProfile_Main_420_10),
                3 => Some(eAVEncH265VProfile_MainStill_420_8),
                _ => None,
            };
            // SAFETY: the media type is live and SetBlob copies the parameter sets.
            unsafe {
                mf(
                    "HEVC decoder NAL lengths",
                    media.SetUINT32(&MF_NALU_LENGTH_SET, 1),
                )?;
                if let Some(profile) = profile {
                    mf(
                        "HEVC decoder profile",
                        media.SetUINT32(&MF_MT_VIDEO_PROFILE, profile.0 as u32),
                    )?;
                }
                if !hevc.parameter_sets.is_empty() {
                    mf(
                        "HEVC decoder parameter sets",
                        media.SetBlob(&MF_MT_MPEG_SEQUENCE_HEADER, &hevc.parameter_sets),
                    )?;
                }
            }
        }
        Ok(media)
    }
}

#[cfg(target_os = "windows")]
pub(super) fn sized_video_type(format: GUID, (width, height): (u32, u32)) -> Result<IMFMediaType> {
    let media = media_type(format, None)?;
    // SAFETY: MF_MT_FRAME_SIZE is a pair of UINT32 values packed into a UINT64.
    mf("decoder frame size", unsafe {
        media.SetUINT64(
            &MF_MT_FRAME_SIZE,
            (u64::from(width) << 32) | u64::from(height),
        )
    })?;
    Ok(media)
}

// H.265 sequence_parameter_set_rbsp() through pic_height_in_luma_samples.
fn hevc_picture(nal: &[u8]) -> Option<(u32, (u32, u32))> {
    let payload = nal.get(2..)?;
    let mut rbsp = Vec::with_capacity(payload.len());
    let mut zeros = 0;
    for &byte in payload {
        if zeros == 2 && byte == 3 {
            zeros = 0;
            continue;
        }
        rbsp.push(byte);
        zeros = if byte == 0 { zeros + 1 } else { 0 };
    }
    let mut bits = Bits::new(&rbsp);
    bits.skip(4)?; // sps_video_parameter_set_id
    let sub_layers = bits.read(3)? as usize;
    bits.skip(1 + 2 + 1)?; // temporal nesting, general profile space and tier
    let profile = bits.read(5)?;
    bits.skip(32 + 48 + 8)?; // profile compatibility, constraints and level
    let mut present = [0; 6];
    let flags = present.get_mut(..sub_layers)?;
    for flag in &mut *flags {
        *flag = bits.read(2)?;
    }
    if sub_layers != 0 {
        bits.skip(2 * (8 - sub_layers))?; // reserved bits
    }
    for &flag in flags.iter() {
        bits.skip(88 * usize::from(flag & 2 != 0) + 8 * usize::from(flag & 1 != 0))?;
    }
    bits.ue()?; // sps_seq_parameter_set_id
    if bits.ue()? == 3 {
        bits.skip(1)?; // separate_colour_plane_flag
    }
    Some((profile, (bits.ue()?, bits.ue()?)))
}

// AV1 sequence_header_obu() through max_frame_height_minus_1. Individual frame
// sizes may override these maxima and are negotiated from MFT output.
fn av1_dimensions(sequence: &[u8]) -> Option<(u32, u32)> {
    let header_len = 1 + usize::from(sequence.first()? & 4 != 0);
    let size_len = sequence
        .get(header_len..)?
        .iter()
        .position(|byte| byte & 128 == 0)?
        + 1;
    let mut bits = Bits::new(sequence.get(header_len + size_len..)?);
    bits.skip(3 + 1)?; // seq_profile and still_picture
    if bits.read(1)? != 0 {
        bits.skip(5)?; // seq_level_idx
    } else {
        let mut buffer_delay_bits = None;
        if bits.read(1)? != 0 {
            bits.skip(32 + 32)?; // timing info
            if bits.read(1)? != 0 {
                bits.ue()?; // num_ticks_per_picture_minus_1
            }
            if bits.read(1)? != 0 {
                buffer_delay_bits = Some(bits.read(5)? as usize + 1);
                bits.skip(32 + 5 + 5)?; // decoder model info
            }
        }
        let initial_display_delay = bits.read(1)? != 0;
        let operating_points = bits.read(5)? + 1;
        for _ in 0..operating_points {
            bits.skip(12)?; // operating_point_idc
            if bits.read(5)? > 7 {
                bits.skip(1)?; // seq_tier
            }
            if let Some(delay_bits) = buffer_delay_bits
                && bits.read(1)? != 0
            {
                bits.skip(2 * delay_bits + 1)?;
            }
            if initial_display_delay && bits.read(1)? != 0 {
                bits.skip(4)?;
            }
        }
    }
    let width_bits = bits.read(4)? as usize + 1;
    let height_bits = bits.read(4)? as usize + 1;
    Some((bits.read(width_bits)? + 1, bits.read(height_bits)? + 1))
}

struct Bits<'a> {
    bytes: &'a [u8],
    position: usize,
}

impl<'a> Bits<'a> {
    fn new(bytes: &'a [u8]) -> Self {
        Self { bytes, position: 0 }
    }

    fn skip(&mut self, count: usize) -> Option<()> {
        let end = self.position + count;
        if end.div_ceil(8) > self.bytes.len() {
            return None;
        }
        self.position = end;
        Some(())
    }

    fn read(&mut self, count: usize) -> Option<u32> {
        let mut value = 0;
        for _ in 0..count {
            let byte = self.bytes.get(self.position / 8)?;
            value = (value << 1) | u32::from((byte >> (7 - self.position % 8)) & 1);
            self.position += 1;
        }
        Some(value)
    }

    fn ue(&mut self) -> Option<u32> {
        let mut zeros = 0;
        while self.read(1)? == 0 {
            zeros += 1;
            if zeros == 32 {
                return None;
            }
        }
        Some((1 << zeros) - 1 + self.read(zeros)?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn windows_decoder_crops_av1_1082_to_1080() {
        use crate::decode_output::crop_decoder_padding;

        let (width, height) = (1920, 1082);
        let stride = 2048;
        let luma_bytes = stride * height as usize;
        let mut nv12 = vec![0xee; luma_bytes + stride * (height / 2) as usize];
        nv12[..stride * 1080].fill(24);
        for pair in nv12[luma_bytes..luma_bytes + stride * 540].chunks_exact_mut(2) {
            pair.copy_from_slice(&[111, 162]);
        }
        let (visible_width, visible_height) =
            crop_decoder_padding((width, height), Some((1920, 1080)));
        let frame = native::visible_nv12(
            &nv12,
            (width, height),
            stride,
            (0, 0, visible_width, visible_height),
            42,
        )
        .expect("cropped NV12");
        assert_eq!((frame.width, frame.height, frame.pts), (1920, 1080, 42));
        for (plane, (length, value)) in
            frame
                .planes
                .iter()
                .zip([(1920 * 1080, 24), (960 * 540, 111), (960 * 540, 162)])
        {
            assert_eq!(plane.len(), length);
            assert!(plane.iter().all(|&pixel| pixel == value));
        }

        assert_eq!(crop_decoder_padding((width, height), None), (width, height));
        for size in [(1920, 1082), (1921, 1080), (1920, 1083), (1903, 1080)] {
            assert_eq!(
                crop_decoder_padding((width, height), Some(size)),
                (width, height)
            );
        }
        assert_eq!(
            crop_decoder_padding((1936, 1096), Some((1920, 1080))),
            (1920, 1080),
        );
    }

    #[test]
    fn h264_probe_packets_carry_one_picture_each() {
        let units = probe_access_units(CodecKind::H264).expect("H.264 fixture");
        for (unit, expected) in units.into_iter().zip([5, 1, 1]) {
            let nals = native::annex_b(unit).expect("Annex B fixture");
            let slices: Vec<_> = nals
                .iter()
                .map(|nal| native::nal_type(CodecKind::H264, nal))
                .filter(|ty| (1..=5).contains(ty))
                .collect();
            assert_eq!(slices, [expected]);
        }
    }

    #[test]
    fn probe_headers_report_coded_dimensions() {
        for kind in [CodecKind::H265, CodecKind::Av1] {
            let [bytes, second, third] = probe_access_units(kind).unwrap();
            let input = InputType::from_packet(kind, bytes).unwrap();
            assert_eq!(input.dimensions, PROBE_DIMENSIONS);
            if let Some(hevc) = input.hevc {
                assert_eq!(hevc.profile, 1);
                let nals = native::annex_b(&hevc.parameter_sets).unwrap();
                assert_eq!(
                    nals.iter()
                        .map(|nal| native::nal_type(kind, nal))
                        .collect::<Vec<_>>(),
                    [32, 33, 34],
                );
                for (unit, picture) in [(bytes, 20), (second, 1), (third, 1)] {
                    let nals = native::annex_b(unit).unwrap();
                    let slices: Vec<_> = nals
                        .iter()
                        .map(|nal| native::nal_type(kind, nal))
                        .filter(|&ty| ty < 32)
                        .collect();
                    assert_eq!(slices, [picture]);
                }
            } else {
                for unit in [bytes, second, third] {
                    assert!(unit.starts_with(&[0x12, 0]));
                }
                for unit in [second, third] {
                    assert!(native::av1_sequence(unit).unwrap().is_none());
                }
            }
            assert!(InputType::from_packet(kind, &bytes[..8]).is_err());
        }
    }

    #[test]
    fn hevc_sample_lengths_include_start_codes() {
        let data = [
            0, 0, 0, 0, 1, 0x40, 1, 0x80, // leading zero and four-byte start code
            0, 0, 1, 0x42, 1, 0x80, // three-byte start code
            0, 0, 0, 1, 0x44, 1, 0x80, 0, 0, // trailing zero padding
        ];
        let nals = native::annex_b(&data).unwrap();
        assert_eq!(
            hevc_sample_lengths(&data, &nals),
            [8, 6, 9]
                .into_iter()
                .flat_map(u32::to_le_bytes)
                .collect::<Vec<_>>()
        );
    }

    #[cfg(target_os = "windows")]
    #[test]
    #[ignore = "diagnoses buffering in synchronous Windows HEVC decoders"]
    fn hevc_decoder_output_diagnostics() -> Result<()> {
        use super::super::{Runtime, TransformOutput, read_control};
        use windows::{
            Win32::Media::MediaFoundation::{
                CODECAPI_AVLowLatencyMode, ICodecAPI, MF_LOW_LATENCY, MFT_MESSAGE_COMMAND_DRAIN,
            },
            core::Interface,
        };

        let _runtime = Runtime::new()?;
        let info = CodecInfo {
            kind: CodecKind::H265,
            hardware: false,
        };
        let packets = probe_packets(info.kind).expect("HEVC decoder fixture");
        let input = InputType::from_packet(info.kind, &packets[0].data)?;
        let activations = Activations::new(info, false, None)?;
        println!("{} software HEVC decoder candidate(s)", activations.count);
        for activation in activations.values().iter().flatten() {
            let mft = attribute_string(activation, &MFT_FRIENDLY_NAME_Attribute);
            let start = || -> Result<Transform> {
                let mut candidate = Transform::activate(activation, info, None, CBR)?;
                candidate.configure(None, Some(&input))?;
                Ok(candidate)
            };
            let mut candidate = start()?;
            if candidate.events.is_some() {
                continue;
            }

            // SAFETY: the test owns the live transform on this MTA.
            let attribute = unsafe {
                candidate
                    .transform
                    .GetAttributes()
                    .and_then(|attributes| attributes.GetUINT32(&MF_LOW_LATENCY))
            };
            let codec = candidate
                .transform
                .cast::<ICodecAPI>()
                .ok()
                .and_then(|codec| read_control::<bool>(&codec, &CODECAPI_AVLowLatencyMode));
            println!("{mft:?}: MF_LOW_LATENCY={attribute:?}, CodecAPI={codec:?}");

            let describe = |frame: DecoderOutput| frame.geometry();
            let first = candidate.decode(&packets[0])?.map(describe);
            println!("after input {} µs: {first:?}", packets[0].pts);
            for packet in &packets[1..] {
                let output = candidate.decode(packet).map(|frame| frame.map(describe));
                println!("after input {} µs: {output:?}", packet.pts);
            }
            if first.is_none() {
                drop(candidate);
                let mut candidate = start()?;
                let first_only = candidate.decode(&packets[0])?.map(describe);
                println!("fresh decoder after first input: {first_only:?}");
                if first_only.is_none() {
                    // SAFETY: the live synchronous transform has only the first input.
                    mf("drain HEVC decoder", unsafe {
                        candidate
                            .transform
                            .ProcessMessage(MFT_MESSAGE_COMMAND_DRAIN, 0)
                    })?;
                    let mut drained = Vec::new();
                    while let TransformOutput::Produced(sample) = candidate.process_output(None)? {
                        if let Some(sample) = sample {
                            let media = candidate.decoded_media_type()?;
                            drained.push(
                                candidate
                                    .decoded_cpu_frame(&sample, packets[0].pts, &media)?
                                    .geometry(),
                            );
                        }
                    }
                    println!("after draining only the first input: {drained:?}");
                }
            }
        }
        Ok(())
    }
}
