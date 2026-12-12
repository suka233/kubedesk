#[cfg(target_os = "windows")]
use windows::{
    Win32::Media::MediaFoundation::{
        IMFActivate, IMFMediaType, MF_MT_FRAME_SIZE, MF_MT_MPEG_SEQUENCE_HEADER,
        MF_MT_VIDEO_PROFILE, MFT_FRIENDLY_NAME_Attribute, eAVEncH265VProfile_Main_420_8,
        eAVEncH265VProfile_Main_420_10, eAVEncH265VProfile_MainStill_420_8,
    },
    core::GUID,
};

#[cfg(target_os = "windows")]
use super::{
    Activations, CBR, DECODE_OUTPUT_WAIT_LIMIT, Transform, attribute_string, error, media_type, mf,
    subtype,
};
#[cfg(target_os = "windows")]
use crate::{CodecInfo, EncodedPacket};
use crate::{CodecKind, Error, Result, native};

const PROBE_DIMENSIONS: (u32, u32) = (320, 192);

pub(super) fn probe_bytes(kind: CodecKind) -> Option<&'static [u8]> {
    match kind {
        CodecKind::H265 => Some(include_bytes!(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/tests/fixtures/mf-probe.hevc"
        ))),
        CodecKind::Av1 => Some(include_bytes!(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/tests/fixtures/mf-probe.obu"
        ))),
        _ => None,
    }
}

#[cfg(target_os = "windows")]
pub(super) fn probe_packet(kind: CodecKind) -> Option<EncodedPacket> {
    Some(EncodedPacket {
        data: probe_bytes(kind)?.to_vec(),
        keyframe: true,
        pts: 123_000,
    })
}

#[cfg(target_os = "windows")]
impl Transform {
    pub(super) fn verified_decoder(info: CodecInfo, packet: &EncodedPacket) -> Result<IMFActivate> {
        let input = InputType::from_packet(info.kind, &packet.data)?;
        let activations = Activations::new(info, false, None)?;
        tracing::debug!(
            codec = ?info.kind, hardware = info.hardware, encoding = false, candidates = activations.count,
            "Media Foundation transform candidates"
        );
        let mut last_error = Error::UnsupportedCodec(info.kind);
        for activation in activations.values().iter().flatten() {
            let result = (|| {
                let mut candidate = Self::activate(activation, info, None, CBR)?;
                candidate.configure(None, Some(&input))?;
                candidate.event_wait_limit = DECODE_OUTPUT_WAIT_LIMIT;
                let frame = candidate
                    .decode(packet)?
                    .ok_or_else(|| error("decode probe frame", "no decoded output"))?;
                if (frame.width, frame.height) != PROBE_DIMENSIONS || frame.pts != packet.pts {
                    return Err(error(
                        "decode probe frame",
                        format_args!(
                            "unexpected frame {}x{} at {} µs",
                            frame.width, frame.height, frame.pts
                        ),
                    ));
                }
                Ok(())
            })();
            let mft = attribute_string(activation, &MFT_FRIENDLY_NAME_Attribute);
            match result {
                Ok(()) => {
                    tracing::debug!(codec = ?info.kind, hardware = info.hardware, ?mft, "Media Foundation decoder produced a probe frame");
                    return Ok(activation.clone());
                }
                Err(error) => {
                    tracing::debug!(codec = ?info.kind, hardware = info.hardware, ?mft, %error, "Media Foundation decoder probe rejected candidate");
                    last_error = error;
                }
            }
        }
        Err(last_error)
    }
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
    fn probe_headers_report_coded_dimensions() {
        for kind in [CodecKind::H265, CodecKind::Av1] {
            let bytes = probe_bytes(kind).unwrap();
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
            }
            assert!(InputType::from_packet(kind, &bytes[..8]).is_err());
        }
    }
}
