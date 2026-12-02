use super::*;

fn fixture_sps() -> &'static [u8] {
    let fixture = include_bytes!("../../tests/fixtures/screen-h264.bin");
    let size = u32::from_le_bytes(fixture[9..13].try_into().unwrap()) as usize;
    let packet = &fixture[13..13 + size];
    nal_ranges(packet)
        .unwrap()
        .map(|range| &packet[range])
        .find(|nal| nal.first().is_some_and(|header| header & 31 == 7))
        .expect("VideoToolbox SPS")
}

fn check_rewrite(nal: &[u8], refs: u32) -> Vec<u8> {
    let original = unescape(&nal[1..]).unwrap();
    let before = parse_sps(&original).unwrap();
    let rewritten = rewrite_sps(nal).expect("SPS without a restriction should be rewritten");
    let updated = unescape(&rewritten[1..]).unwrap();
    let after = parse_sps(&updated).unwrap();
    let vui = after.vui.unwrap();
    assert_eq!(rewritten[0], nal[0]);
    assert_eq!(before.max_num_ref_frames, refs);
    assert_eq!(after.max_num_ref_frames, refs);
    assert_eq!(before.vui_flag, after.vui_flag);
    let unchanged_bits = if let Some(previous_vui) = before.vui {
        assert!(previous_vui.restriction.is_none());
        assert_eq!(vui.restriction_flag, previous_vui.restriction_flag);
        previous_vui.restriction_flag
    } else {
        assert_eq!(vui.restriction_flag, before.vui_flag + 9);
        let mut vui_flags = BitReader {
            bytes: &updated,
            position: before.vui_flag + 1,
        };
        assert_eq!(vui_flags.read_bits(8), Some(0));
        before.vui_flag
    };
    let mut original_bits = BitReader::new(&original);
    let mut updated_bits = BitReader::new(&updated);
    for bit in 0..unchanged_bits {
        assert_eq!(original_bits.flag(), updated_bits.flag(), "bit {bit}");
    }
    assert_eq!(
        vui.restriction.unwrap(),
        BitstreamRestriction {
            motion_vectors_over_pic_boundaries: true,
            max_bytes_per_pic_denom: 2,
            max_bits_per_mb_denom: 1,
            log2_max_mv_length_horizontal: 16,
            log2_max_mv_length_vertical: 16,
            max_num_reorder_frames: 0,
            max_dec_frame_buffering: refs.max(1),
        }
    );
    assert!(rewrite_sps(&rewritten).is_none());
    rewritten
}

fn sps_prefix(profile: u32) -> BitWriter {
    let mut bits = BitWriter::default();
    bits.write_bits(profile, 8);
    bits.write_bits(0, 8); // constraint flags and reserved bits
    bits.write_bits(30, 8); // level_idc
    bits.ue(0); // seq_parameter_set_id
    bits
}

fn frame_layout(bits: &mut BitWriter, refs: u32, frame_mbs_only: bool) {
    bits.ue(refs);
    bits.flag(false); // gaps_in_frame_num_value_allowed_flag
    bits.ue(39); // width in macroblocks minus one
    bits.ue(if frame_mbs_only { 22 } else { 11 });
    bits.flag(frame_mbs_only);
    if !frame_mbs_only {
        bits.flag(true); // mb_adaptive_frame_field_flag
    }
    bits.flag(true); // direct_8x8_inference_flag
    bits.flag(true); // frame_cropping_flag
    for offset in [0, 0, 0, 4] {
        bits.ue(offset);
    }
}

fn baseline_sps(refs: u32) -> BitWriter {
    let mut bits = sps_prefix(66);
    bits.ue(0); // log2_max_frame_num_minus4
    bits.ue(2); // pic_order_cnt_type
    frame_layout(&mut bits, refs, true);
    bits
}

fn finish(mut bits: BitWriter) -> Vec<u8> {
    bits.flag(true);
    escape(0x67, &bits.bytes)
}

fn restricted_sps() -> Vec<u8> {
    let mut bits = baseline_sps(3);
    bits.flag(true);
    bits.write_bits(0, 8); // VUI presence flags before the restriction
    bits.flag(true);
    BitstreamRestriction {
        motion_vectors_over_pic_boundaries: false,
        max_bytes_per_pic_denom: 1,
        max_bits_per_mb_denom: 0,
        log2_max_mv_length_horizontal: 9,
        log2_max_mv_length_vertical: 8,
        max_num_reorder_frames: 2,
        max_dec_frame_buffering: 4,
    }
    .write(&mut bits);
    finish(bits)
}

#[test]
fn rewrites_the_videotoolbox_fixture_sps() {
    check_rewrite(fixture_sps(), 1);
}

#[test]
fn creates_vui_with_minimum_buffering_when_there_are_no_references() {
    let mut bits = baseline_sps(0);
    bits.flag(false);
    let nal = finish(bits);
    assert!(
        parse_sps(&unescape(&nal[1..]).unwrap())
            .unwrap()
            .vui
            .is_none()
    );
    check_rewrite(&nal, 0);
}

#[test]
fn preserves_vui_with_nal_and_vcl_hrd_parameters() {
    let mut bits = baseline_sps(3);
    bits.flag(true); // vui_parameters_present_flag
    bits.flag(true); // aspect_ratio_info_present_flag
    bits.write_bits(255, 8);
    bits.write_bits(4, 16);
    bits.write_bits(3, 16);
    bits.flag(true); // overscan_info_present_flag
    bits.flag(true); // overscan_appropriate_flag
    bits.flag(true); // video_signal_type_present_flag
    bits.write_bits(5, 3);
    bits.flag(false); // video_full_range_flag
    bits.flag(true); // colour_description_present_flag
    bits.write_bits(0x010101, 24);
    bits.flag(true); // chroma_loc_info_present_flag
    bits.ue(2);
    bits.ue(3);
    bits.flag(true); // timing_info_present_flag
    bits.write_bits(1, 32);
    bits.write_bits(60, 32);
    bits.flag(true); // fixed_frame_rate_flag
    for cpb_count in [2, 1] {
        bits.flag(true); // nal_hrd_parameters_present_flag, then vcl_hrd_parameters_present_flag
        bits.ue(cpb_count - 1);
        bits.write_bits(0x11, 8);
        for cpb in 0..cpb_count {
            bits.ue(150 + cpb);
            bits.ue(750 + cpb);
            bits.flag(cpb == 0);
        }
        bits.write_bits(0x6b9d2, 20);
    }
    bits.flag(true); // low_delay_hrd_flag
    bits.flag(true); // pic_struct_present_flag
    let restriction_flag = bits.position;
    bits.flag(false);
    let nal = finish(bits);
    let sps = parse_sps(&unescape(&nal[1..]).unwrap()).unwrap();
    assert_eq!(sps.vui.unwrap().restriction_flag, restriction_flag);
    check_rewrite(&nal, 3);
}

#[test]
fn preserves_high_profile_scaling_lists_and_picture_order_cycle() {
    let mut bits = sps_prefix(244);
    bits.ue(3); // 4:4:4
    bits.flag(true); // separate_colour_plane_flag
    bits.ue(4); // luma bit depth minus 8
    bits.ue(4); // chroma bit depth minus 8
    bits.flag(false); // qpprime_y_zero_transform_bypass_flag
    bits.flag(true); // seq_scaling_matrix_present_flag
    for index in 0..12 {
        let present = matches!(index, 0 | 1 | 6 | 11);
        bits.flag(present);
        if index == 0 {
            bits.ue(16); // delta_scale = -8, so nextScale is zero.
        } else if present {
            bits.ue(1); // delta_scale = 1
            for _ in 1..if index < 6 { 16 } else { 64 } {
                bits.ue(0); // delta_scale = 0
            }
        }
    }
    bits.ue(2); // log2_max_frame_num_minus4
    bits.ue(1); // pic_order_cnt_type
    bits.flag(false); // delta_pic_order_always_zero_flag
    bits.ue(4); // offset_for_non_ref_pic = -2
    bits.ue(3); // offset_for_top_to_bottom_field = 2
    bits.ue(2); // num_ref_frames_in_pic_order_cnt_cycle
    bits.ue(1); // offset_for_ref_frame[0] = 1
    bits.ue(2); // offset_for_ref_frame[1] = -1
    frame_layout(&mut bits, 4, false);
    let vui_flag = bits.position;
    bits.flag(false);
    let nal = finish(bits);
    assert_eq!(
        parse_sps(&unescape(&nal[1..]).unwrap()).unwrap().vui_flag,
        vui_flag
    );
    check_rewrite(&nal, 4);
}

#[test]
fn passes_through_existing_restrictions_and_unparseable_sps() {
    let restricted = restricted_sps();
    let sps = parse_sps(&unescape(&restricted[1..]).unwrap()).unwrap();
    assert_eq!(
        sps.vui.unwrap().restriction.unwrap().max_num_reorder_frames,
        2
    );
    let mut unsupported = fixture_sps().to_vec();
    unsupported[1] = 255;
    let mut cache = SpsCache::default();
    let fixture = fixture_sps();
    for nal in std::iter::once(&restricted[..])
        .chain(std::iter::once(&unsupported[..]))
        .chain((1..fixture.len()).map(|length| &fixture[..length]))
    {
        let packet = [&[0, 0, 0, 1][..], nal].concat();
        assert!(cache.rewrite_packet(&packet).is_none(), "{nal:02x?}");
        assert!(cache.rewrite_packet(&packet).is_none());
    }
}

#[test]
fn replaces_only_sps_payloads_and_preserves_annex_b_framing() {
    let fixture = fixture_sps();
    let rewritten = rewrite_sps(fixture).unwrap();
    let restricted = restricted_sps();
    let packet = |sps: &[u8]| {
        [
            &[0, 0, 0, 0, 1, 0x09, 0xf0, 0, 0, 1], // leading zero, then AUD
            sps,
            &[0, 0, 0, 1, 0x67, 0x64, 0, 0, 1], // truncated SPS
            &restricted,
            &[0, 0, 1, 0x68, 0xce, 0, 0, 0, 0, 1], // PPS and padding
            sps,
            &[0, 0], // trailing zero bytes
        ]
        .concat()
    };
    let mut cache = SpsCache::default();
    assert_eq!(
        cache.rewrite_packet(&packet(fixture)).unwrap(),
        packet(&rewritten)
    );
    assert_eq!(
        cache.rewrite_packet(&packet(fixture)).unwrap(),
        packet(&rewritten)
    );
    assert!(cache.rewrite_packet(&packet(&rewritten)).is_none());
}

#[test]
fn emulation_prevention_round_trips_and_rejects_incomplete_escapes() {
    let rbsp = [0, 0, 0, 0, 1, 0, 0, 2, 0, 0, 3, 0, 0, 4];
    let nal = escape(0x67, &rbsp);
    assert_eq!(
        nal,
        [0x67, 0, 0, 3, 0, 0, 3, 1, 0, 0, 3, 2, 0, 0, 3, 3, 0, 0, 4]
    );
    assert_eq!(unescape(&nal[1..]).unwrap(), rbsp);
    for malformed in [&[0, 0, 3][..], &[0, 0, 3, 4], &[0, 0, 0]] {
        assert!(unescape(malformed).is_none());
    }
}
