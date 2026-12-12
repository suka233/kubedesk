use crate::annex_b::nal_ranges;

#[cfg(feature = "platform")]
use crate::{DecodedFrame, DecoderOutput, EncodedPacket, Result, VideoDecoder};

#[cfg(feature = "platform")]
pub(crate) struct Decoder {
    inner: Box<dyn VideoDecoder>,
    sps: SpsCache,
}

#[cfg(feature = "platform")]
impl Decoder {
    pub(crate) fn new(inner: Box<dyn VideoDecoder>) -> Self {
        Self {
            inner,
            sps: SpsCache::default(),
        }
    }
}

#[cfg(feature = "platform")]
impl VideoDecoder for Decoder {
    fn decode(&mut self, packet: &EncodedPacket) -> Result<Option<DecodedFrame>> {
        crate::decode_output::decode_cpu(self, packet)
    }

    fn decode_for_presentation(&mut self, packet: &EncodedPacket) -> Result<Option<DecoderOutput>> {
        if let Some(data) = self.sps.rewrite_packet(&packet.data) {
            self.inner.decode_for_presentation(&EncodedPacket {
                data,
                keyframe: packet.keyframe,
                pts: packet.pts,
            })
        } else {
            self.inner.decode_for_presentation(packet)
        }
    }

    fn buffers_frames(&self) -> bool {
        self.inner.buffers_frames()
    }

    fn poll(&mut self) -> Result<Option<DecodedFrame>> {
        self.inner.poll()
    }

    fn poll_for_presentation(&mut self) -> Result<Option<DecoderOutput>> {
        self.inner.poll_for_presentation()
    }

    fn native_output_fallback(&self) -> Option<std::sync::Arc<str>> {
        self.inner.native_output_fallback()
    }
}

#[derive(Default)]
pub(crate) struct SpsCache {
    original: Vec<u8>,
    rewritten: Option<Vec<u8>>,
}

impl SpsCache {
    pub(crate) fn rewrite_packet(&mut self, data: &[u8]) -> Option<Vec<u8>> {
        let mut rewritten = None;
        let mut copied_until = 0;
        for range in nal_ranges(data).ok()? {
            let nal = &data[range.start..range.end];
            if nal.first().is_none_or(|header| header & 31 != 7) {
                continue;
            }
            if self.original != nal {
                self.rewritten = rewrite_sps(nal);
                self.original.clear();
                self.original.extend_from_slice(nal);
            }
            if let Some(replacement) = &self.rewritten {
                let bytes = rewritten.get_or_insert_with(|| Vec::with_capacity(data.len()));
                bytes.extend_from_slice(&data[copied_until..range.start]);
                bytes.extend_from_slice(replacement);
                copied_until = range.end;
            }
        }
        rewritten.map(|mut bytes| {
            bytes.extend_from_slice(&data[copied_until..]);
            bytes
        })
    }
}

fn rewrite_sps(nal: &[u8]) -> Option<Vec<u8>> {
    let (&header, payload) = nal.split_first()?;
    if header & 0x9f != 7 || header & 0x60 == 0 {
        return None;
    }
    let rbsp = unescape(payload)?;
    let sps = parse_sps(&rbsp)?;
    let mut writer = if let Some(vui) = sps.vui {
        if vui.restriction.is_some() {
            return None;
        }
        BitWriter::from_prefix(&rbsp, vui.restriction_flag)
    } else {
        let mut writer = BitWriter::from_prefix(&rbsp, sps.vui_flag);
        writer.flag(true);
        writer.write_bits(0, 8); // VUI presence flags before bitstream_restriction_flag.
        writer
    };
    // Session encoders disable frame reordering.
    writer.flag(true);
    BitstreamRestriction {
        motion_vectors_over_pic_boundaries: true,
        max_bytes_per_pic_denom: 2,
        max_bits_per_mb_denom: 1,
        log2_max_mv_length_horizontal: 16,
        log2_max_mv_length_vertical: 16,
        max_num_reorder_frames: 0,
        max_dec_frame_buffering: sps.max_num_ref_frames.max(1),
    }
    .write(&mut writer);
    writer.flag(true); // rbsp_stop_one_bit followed by zero alignment bits.
    Some(escape(header, &writer.bytes))
}

fn unescape(payload: &[u8]) -> Option<Vec<u8>> {
    let mut rbsp = Vec::with_capacity(payload.len());
    let mut zeros = 0;
    for (index, &byte) in payload.iter().enumerate() {
        if zeros == 2 {
            match byte {
                0..=2 => return None,
                3 => {
                    if *payload.get(index + 1)? > 3 {
                        return None;
                    }
                    zeros = 0;
                    continue;
                }
                _ => {}
            }
        }
        rbsp.push(byte);
        zeros = if byte == 0 { zeros + 1 } else { 0 };
    }
    Some(rbsp)
}

fn escape(header: u8, rbsp: &[u8]) -> Vec<u8> {
    let mut nal = Vec::with_capacity(rbsp.len() + 1);
    nal.push(header);
    let mut zeros = 0;
    for &byte in rbsp {
        if zeros == 2 && byte <= 3 {
            nal.push(3);
            zeros = 0;
        }
        nal.push(byte);
        zeros = if byte == 0 { zeros + 1 } else { 0 };
    }
    nal
}

struct Sps {
    max_num_ref_frames: u32,
    vui_flag: usize,
    vui: Option<Vui>,
}

struct Vui {
    restriction_flag: usize,
    restriction: Option<BitstreamRestriction>,
}

#[derive(Debug, Eq, PartialEq)]
struct BitstreamRestriction {
    motion_vectors_over_pic_boundaries: bool,
    max_bytes_per_pic_denom: u32,
    max_bits_per_mb_denom: u32,
    log2_max_mv_length_horizontal: u32,
    log2_max_mv_length_vertical: u32,
    max_num_reorder_frames: u32,
    max_dec_frame_buffering: u32,
}

impl BitstreamRestriction {
    fn read(bits: &mut BitReader<'_>) -> Option<Self> {
        Some(Self {
            motion_vectors_over_pic_boundaries: bits.flag()?,
            max_bytes_per_pic_denom: bits.ue()?,
            max_bits_per_mb_denom: bits.ue()?,
            log2_max_mv_length_horizontal: bits.ue()?,
            log2_max_mv_length_vertical: bits.ue()?,
            max_num_reorder_frames: bits.ue()?,
            max_dec_frame_buffering: bits.ue()?,
        })
    }

    fn write(&self, bits: &mut BitWriter) {
        bits.flag(self.motion_vectors_over_pic_boundaries);
        bits.ue(self.max_bytes_per_pic_denom);
        bits.ue(self.max_bits_per_mb_denom);
        bits.ue(self.log2_max_mv_length_horizontal);
        bits.ue(self.log2_max_mv_length_vertical);
        bits.ue(self.max_num_reorder_frames);
        bits.ue(self.max_dec_frame_buffering);
    }
}

// H.264 section 7.3.2.1.1 and Annex E. Read through the end of the RBSP
// before editing either presence flag. The preceding bits are copied verbatim.
fn parse_sps(rbsp: &[u8]) -> Option<Sps> {
    let mut bits = BitReader::new(rbsp);
    let profile = bits.read_bits(8)?;
    bits.skip(6)?; // constraint_set flags
    if bits.read_bits(2)? != 0 {
        return None; // reserved_zero_2bits
    }
    bits.skip(8)?; // level_idc
    bits.ue_at_most(31)?; // seq_parameter_set_id
    match profile {
        66 | 77 | 88 => {}
        44 | 83 | 86 | 100 | 110 | 118 | 122 | 128 | 134 | 135 | 138 | 139 | 244 => {
            skip_profile_extension(&mut bits)?;
        }
        _ => return None,
    }
    bits.ue_at_most(12)?; // log2_max_frame_num_minus4
    match bits.ue()? {
        0 => {
            bits.ue_at_most(12)?; // log2_max_pic_order_cnt_lsb_minus4
        }
        1 => {
            bits.skip(1)?; // delta_pic_order_always_zero_flag
            bits.se()?; // offset_for_non_ref_pic
            bits.se()?; // offset_for_top_to_bottom_field
            for _ in 0..bits.ue_at_most(255)? {
                bits.se()?; // offset_for_ref_frame
            }
        }
        2 => {}
        _ => return None,
    }
    let max_num_ref_frames = bits.ue_at_most(16)?;
    bits.skip(1)?; // gaps_in_frame_num_value_allowed_flag
    bits.ue()?; // pic_width_in_mbs_minus1
    bits.ue()?; // pic_height_in_map_units_minus1
    if !bits.flag()? {
        bits.skip(1)?; // mb_adaptive_frame_field_flag
    }
    bits.skip(1)?; // direct_8x8_inference_flag
    if bits.flag()? {
        for _ in 0..4 {
            bits.ue()?; // frame_crop offsets
        }
    }
    let vui_flag = bits.position;
    let vui = if bits.flag()? {
        Some(read_vui(&mut bits)?)
    } else {
        None
    };
    bits.trailing_bits()?;
    Some(Sps {
        max_num_ref_frames,
        vui_flag,
        vui,
    })
}

fn skip_profile_extension(bits: &mut BitReader<'_>) -> Option<()> {
    let chroma_format_idc = bits.ue_at_most(3)?;
    if chroma_format_idc == 3 {
        bits.skip(1)?; // separate_colour_plane_flag
    }
    bits.ue_at_most(6)?; // bit_depth_luma_minus8
    bits.ue_at_most(6)?; // bit_depth_chroma_minus8
    bits.skip(1)?; // qpprime_y_zero_transform_bypass_flag
    if bits.flag()? {
        let count = if chroma_format_idc == 3 { 12 } else { 8 };
        for index in 0..count {
            if bits.flag()? {
                let mut scale = 8;
                for _ in 0..if index < 6 { 16 } else { 64 } {
                    let delta = bits.se()?;
                    if !(-128..=127).contains(&delta) {
                        return None;
                    }
                    scale = (scale + delta).rem_euclid(256);
                    if scale == 0 {
                        break; // No more delta_scale fields in this list.
                    }
                }
            }
        }
    }
    Some(())
}

fn read_vui(bits: &mut BitReader<'_>) -> Option<Vui> {
    if bits.flag()? && bits.read_bits(8)? == 255 {
        bits.skip(32)?; // sar_width, sar_height
    }
    if bits.flag()? {
        bits.skip(1)?; // overscan_appropriate_flag
    }
    if bits.flag()? {
        bits.skip(4)?; // video_format, video_full_range_flag
        if bits.flag()? {
            bits.skip(24)?; // colour_primaries, transfer_characteristics, matrix_coefficients
        }
    }
    if bits.flag()? {
        bits.ue()?; // chroma_sample_loc_type_top_field
        bits.ue()?; // chroma_sample_loc_type_bottom_field
    }
    if bits.flag()? {
        bits.skip(65)?; // num_units_in_tick, time_scale, fixed_frame_rate_flag
    }
    let nal_hrd = bits.flag()?;
    if nal_hrd {
        skip_hrd(bits)?;
    }
    let vcl_hrd = bits.flag()?;
    if vcl_hrd {
        skip_hrd(bits)?;
    }
    if nal_hrd || vcl_hrd {
        bits.skip(1)?; // low_delay_hrd_flag
    }
    bits.skip(1)?; // pic_struct_present_flag
    let restriction_flag = bits.position;
    let restriction = if bits.flag()? {
        Some(BitstreamRestriction::read(bits)?)
    } else {
        None
    };
    Some(Vui {
        restriction_flag,
        restriction,
    })
}

fn skip_hrd(bits: &mut BitReader<'_>) -> Option<()> {
    let cpb_count = bits.ue_at_most(31)? + 1;
    bits.skip(8)?; // bit_rate_scale, cpb_size_scale
    for _ in 0..cpb_count {
        bits.ue()?; // bit_rate_value_minus1
        bits.ue()?; // cpb_size_value_minus1
        bits.skip(1)?; // cbr_flag
    }
    bits.skip(20) // three delay lengths and time_offset_length
}

struct BitReader<'a> {
    bytes: &'a [u8],
    position: usize,
}

impl<'a> BitReader<'a> {
    fn new(bytes: &'a [u8]) -> Self {
        Self { bytes, position: 0 }
    }

    fn flag(&mut self) -> Option<bool> {
        let byte = self.bytes.get(self.position / 8)?;
        let bit = byte & (0x80 >> (self.position % 8)) != 0;
        self.position += 1;
        Some(bit)
    }

    fn read_bits(&mut self, count: usize) -> Option<u32> {
        let mut value = 0;
        for _ in 0..count {
            value = (value << 1) | u32::from(self.flag()?);
        }
        Some(value)
    }

    fn skip(&mut self, count: usize) -> Option<()> {
        let end = self.position.checked_add(count)?;
        if end.div_ceil(8) > self.bytes.len() {
            return None;
        }
        self.position = end;
        Some(())
    }

    fn ue(&mut self) -> Option<u32> {
        let mut zeros = 0;
        while !self.flag()? {
            zeros += 1;
            if zeros == 32 {
                return None;
            }
        }
        Some((1 << zeros) - 1 + self.read_bits(zeros)?)
    }

    fn ue_at_most(&mut self, max: u32) -> Option<u32> {
        let value = self.ue()?;
        (value <= max).then_some(value)
    }

    fn se(&mut self) -> Option<i32> {
        let code = self.ue()?;
        let magnitude = code.div_ceil(2) as i32;
        Some(if code & 1 == 0 { -magnitude } else { magnitude })
    }

    fn trailing_bits(&mut self) -> Option<()> {
        if !self.flag()? || self.position.div_ceil(8) != self.bytes.len() {
            return None;
        }
        let padding = (8 - self.position % 8) % 8;
        (self.read_bits(padding)? == 0).then_some(())
    }
}

#[derive(Default)]
struct BitWriter {
    bytes: Vec<u8>,
    position: usize,
}

impl BitWriter {
    fn from_prefix(bytes: &[u8], position: usize) -> Self {
        let mut bytes = bytes[..position.div_ceil(8)].to_vec();
        if !position.is_multiple_of(8) {
            bytes[position / 8] &= 0xff << (8 - position % 8);
        }
        Self { bytes, position }
    }

    fn flag(&mut self, value: bool) {
        if self.position.is_multiple_of(8) {
            self.bytes.push(0);
        }
        self.bytes[self.position / 8] |= u8::from(value) << (7 - self.position % 8);
        self.position += 1;
    }

    fn write_bits(&mut self, value: u32, count: u32) {
        for shift in (0..count).rev() {
            self.flag(value & (1 << shift) != 0);
        }
    }

    fn ue(&mut self, value: u32) {
        let code = value + 1;
        let width = code.ilog2();
        self.write_bits(0, width);
        self.write_bits(code, width + 1);
    }
}

#[cfg(test)]
mod tests;
