use super::*;

use std::io::Cursor;

use mp4_atom::{Any, ReadFrom};
use webm_iterable::{
    WebmIterator,
    matroska_spec::{MatroskaSpec as Tag, SimpleBlock},
};

fn video(codec: Codec, pts_us: u64, keyframe: bool) -> VideoFrame {
    VideoFrame {
        display_id: 1,
        pts_us,
        codec: codec as i32,
        width: 320,
        height: 180,
        keyframe,
        data: vec![1, 3, 9],
        workspace_input_id: 0,
        timing: None,
        layout_generation: 0,
    }
}

#[test]
fn webm_preserves_packets_and_variable_timestamps_and_splits_on_format_changes() {
    let root = tempfile::tempdir().unwrap();
    let requested = root.path().join("video.capture");
    let mut recording = RecordingFile::create(&requested).unwrap();
    let started = Instant::now();
    let mut frame = video(Codec::Vp9, 10_000, false);
    assert!(
        recording
            .write_at(&frame, started)
            .unwrap()
            .request_keyframe
    );
    assert!(
        !recording
            .write_at(&frame, started)
            .unwrap()
            .request_keyframe
    );
    assert_eq!(recording.frame_count(), 0);
    assert_eq!(fs::read_dir(root.path()).unwrap().count(), 0);
    frame.keyframe = true;
    recording.write(&frame).unwrap();
    assert_eq!(recording.path(), requested.with_extension("webm"));
    frame.keyframe = false;
    for time in [23_000, 2_900_000] {
        frame.pts_us = time;
        recording.write(&frame).unwrap();
    }
    frame.width = 160;
    frame.pts_us += 10_000;
    assert!(
        recording
            .write_at(&frame, started)
            .unwrap()
            .request_keyframe
    );
    assert_eq!(recording.frame_count(), 3);
    frame.keyframe = true;
    frame.pts_us += 14_000;
    recording.write(&frame).unwrap();
    assert_eq!(recording.path(), root.path().join("video-2.webm"));
    frame.display_id = 2;
    frame.pts_us += 45_000;
    recording.write(&frame).unwrap();
    assert_eq!(recording.path(), root.path().join("video-3.webm"));
    frame.codec = Codec::Vp8 as i32;
    frame.pts_us += 45_000;
    recording.write(&frame).unwrap();
    assert_eq!(recording.path(), root.path().join("video-4.webm"));
    recording.finish().unwrap();
    assert_eq!(fs::read_dir(root.path()).unwrap().count(), 4);
    assert_eq!(recording.frame_count(), 6);

    let expected = [(0, true), (13, false), (2890, false)];
    let mut cluster_time = 0;
    let blocks: Vec<_> = WebmIterator::new(
        fs::File::open(requested.with_extension("webm")).unwrap(),
        &[],
    )
    .filter_map(|tag| match tag.unwrap() {
        Tag::Timestamp(time) => {
            cluster_time = time as i64;
            None
        }
        tag @ Tag::SimpleBlock(_) => {
            let block = SimpleBlock::try_from(&tag).unwrap();
            assert_eq!(block.raw_frame_data(), [1, 3, 9]);
            Some((cluster_time + i64::from(block.timestamp), block.keyframe))
        }
        _ => None,
    })
    .collect();
    assert_eq!(blocks, expected);

    let mut duplicate = RecordingFile::create(&requested).unwrap();
    assert!(
        matches!(duplicate.prepare(Codec::Vp9), Err(Error::Io(error)) if error.kind() == io::ErrorKind::AlreadyExists)
    );
}

#[test]
fn mp4_writes_a_fragment_early_and_keeps_variable_video_intervals() {
    let root = tempfile::tempdir().unwrap();
    let target = root.path().join("movie.webm");
    let mut recording = RecordingFile::create(&target).unwrap();
    let mut frame = video(Codec::H264, 10_000, true);
    frame.data = vec![
        0, 0, 0, 1, 0x67, 0x42, 0, 0x1f, 0x80, 0, 0, 1, 0x68, 0xce, 0x80, 0, 0, 1, 0x65, 1, 0x80,
    ];
    recording.write(&frame).unwrap();
    let path = target.with_extension("mp4");
    let live = read_mp4(&path);
    let [Any::Ftyp(_), Any::Moov(movie), Any::Moof(_), Any::Mdat(_)] = live.as_slice() else {
        panic!("expected the init boxes and a complete media fragment");
    };
    let video = &movie.trak[0].mdia.minf.stbl.stsd.codecs[0];
    assert_eq!(video.visual().unwrap().data_reference_index, 1);

    frame.keyframe = false;
    frame.data = vec![0, 0, 0, 1, 0x41, 0x33, 0x80];
    frame.pts_us = 47_591;
    recording.write(&frame).unwrap();
    frame.pts_us = 3_200_000;
    recording.write(&frame).unwrap();
    recording.finish().unwrap();

    let atoms = read_mp4(&path);
    let mut samples = Vec::new();
    for fragment in atoms.chunks(2).skip(1) {
        let [Any::Moof(moof), Any::Mdat(mdat)] = fragment else {
            panic!("expected a complete media fragment");
        };
        let mut pts = moof.traf[0].tfdt.as_ref().unwrap().base_media_decode_time;
        let mut remaining = mdat.data.as_slice();
        for sample in &moof.traf[0].trun[0].samples {
            let duration = sample.duration.unwrap();
            let (bytes, rest) = remaining.split_at(sample.size.unwrap() as usize);
            samples.push((pts, duration, sample.flags.unwrap(), bytes.to_vec()));
            remaining = rest;
            pts += u64::from(duration);
        }
        assert!(remaining.is_empty());
    }
    assert_eq!(samples.len(), 3);
    assert_eq!(
        samples[0],
        (0, 8, 0x0200_0000, vec![0, 0, 0, 3, 0x65, 1, 0x80])
    );
    assert_eq!(
        samples[1],
        (8, 630, 0x0101_0000, vec![0, 0, 0, 3, 0x41, 0x33, 0x80])
    );
    assert_eq!(samples[2].0, 638);
}

fn read_mp4(path: &Path) -> Vec<Any> {
    let bytes = fs::read(path).unwrap();
    let len = bytes.len() as u64;
    let mut cursor = Cursor::new(bytes);
    let mut atoms = Vec::new();
    while cursor.position() < len {
        atoms.push(Any::read_from(&mut cursor).unwrap());
    }
    atoms
}

#[test]
fn av1_webm_writes_sequence_configuration_and_original_temporal_unit() {
    let fixture = include_bytes!("../../../../kd-codec/tests/fixtures/screen-av1.ivf");
    let width = u16::from_le_bytes(fixture[12..14].try_into().unwrap());
    let height = u16::from_le_bytes(fixture[14..16].try_into().unwrap());
    let length = u32::from_le_bytes(fixture[32..36].try_into().unwrap()) as usize;
    let mut frame = video(Codec::Av1, 0, true);
    frame.width = width.into();
    frame.height = height.into();
    frame.data = fixture[44..44 + length].to_vec();
    let root = tempfile::tempdir().unwrap();
    let path = root.path().join("av1.webm");
    let mut recording = RecordingFile::create(&path).unwrap();
    recording.write(&frame).unwrap();
    recording.finish().unwrap();

    let mut track_header = false;
    let mut original = false;
    for tag in WebmIterator::new(fs::File::open(path).unwrap(), &[]) {
        match tag.unwrap() {
            Tag::CodecPrivate(data) if data[0] == 0x81 => {
                assert_eq!(data.len(), 4);
                track_header = true;
            }
            tag @ Tag::SimpleBlock(_) => {
                let block = SimpleBlock::try_from(&tag).unwrap();
                assert_eq!(block.raw_frame_data(), frame.data);
                original = true;
            }
            _ => {}
        }
    }
    assert!(track_header && original);
}
