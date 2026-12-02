use std::{
    fs::File,
    io::{Seek, SeekFrom, Write},
};

use kd_proto::v1::{Codec, VideoFrame};
use mp4_atom::{
    Avc1, Avcc, Dinf, Dref, DrefEntry, Ftyp, Hdlr, Header, Hvc1, HvcCArray, Hvcc, Mdhd, Mdia, Mfhd,
    Minf, Moof, Mvex, Mvhd, Stbl, Stco, Stsd, Tfdt, Tfhd, Tkhd, Traf, Trak, Trex, Trun, TrunEntry,
    Url, Visual, Vmhd, WriteTo,
};

use crate::{Error, Result};

const TRACK: u32 = 1;
// Five-millisecond ticks preserve capture cadence and give variable-rate
// readers a usable video clock when inferring a frame rate.
const VIDEO_TIMESCALE: u32 = 200;
const MOVIE_TIMESCALE: u32 = 1_000;
#[cfg(feature = "audio")]
const AUDIO_TRACK: u32 = 2;
#[cfg(feature = "audio")]
const AUDIO_TIMESCALE: u32 = 48_000;
const MAX_FRAGMENT_BYTES: usize = 8 * 1024 * 1024;
const SYNC_SAMPLE: u32 = 0x0200_0000;
const DELTA_SAMPLE: u32 = 0x0101_0000;

pub(super) struct Mp4 {
    file: File,
    codec: Codec,
    parameters: Vec<Vec<u8>>,
    sequence: u32,
    pending: Option<Sample>,
    committed_tail: Option<(u64, u64)>,
    last_tick: Option<u64>,
    video: Run,
    #[cfg(feature = "audio")]
    audio: Run,
    #[cfg(feature = "audio")]
    audio_end: u64,
    dirty: bool,
}

struct Sample {
    time: u64,
    data: Vec<u8>,
    keyframe: bool,
}

#[derive(Default)]
struct Run {
    start: u64,
    entries: Vec<TrunEntry>,
    data: Vec<u8>,
}

impl Run {
    fn push(&mut self, time: u64, duration: u32, data: &[u8], keyframe: bool) {
        if self.entries.is_empty() {
            self.start = time;
        }
        self.entries.push(TrunEntry {
            duration: Some(duration),
            size: Some(data.len() as u32),
            flags: Some(if keyframe { SYNC_SAMPLE } else { DELTA_SAMPLE }),
            cts: None,
        });
        self.data.extend_from_slice(data);
    }

    fn traf(&mut self, track_id: u32) -> Option<Traf> {
        if self.entries.is_empty() {
            return None;
        }
        Some(Traf {
            tfhd: Tfhd {
                track_id,
                default_base_is_moof: true,
                ..Default::default()
            },
            tfdt: Some(Tfdt {
                base_media_decode_time: self.start,
            }),
            trun: vec![Trun {
                data_offset: Some(0),
                samples: std::mem::take(&mut self.entries).into(),
            }],
            ..Default::default()
        })
    }
}

impl Mp4 {
    pub(super) fn new(mut file: File, codec: Codec, frame: &VideoFrame) -> Result<Self> {
        let visual = Visual {
            data_reference_index: 1,
            width: frame.width as u16,
            height: frame.height as u16,
            ..Default::default()
        };
        let units = annex_b(&frame.data)?;
        let parameters: Vec<Vec<u8>> = units
            .iter()
            .filter(|unit| is_parameter(codec, unit))
            .map(|unit| unit.to_vec())
            .collect();
        if parameters.iter().any(|unit| unit.len() > u16::MAX as usize) {
            return Err(Error::Protocol("MP4 parameter set is too large"));
        }
        let entry = match codec {
            Codec::H264 => {
                let mut sps = Vec::new();
                let mut pps = Vec::new();
                for unit in &parameters {
                    match nal_kind(codec, unit) {
                        7 => sps.push(unit.clone()),
                        8 => pps.push(unit.clone()),
                        _ => {}
                    }
                }
                if sps.is_empty() || pps.is_empty() || sps.len() > 31 || pps.len() > 255 {
                    return Err(Error::Protocol("invalid H.264 parameter sets"));
                }
                let mut avcc = Avcc::new(&sps[0], &pps[0])?;
                avcc.sequence_parameter_sets = sps;
                avcc.picture_parameter_sets = pps;
                mp4_atom::Codec::Avc1(Avc1 {
                    visual,
                    avcc,
                    ..Default::default()
                })
            }
            Codec::H265 => {
                let mut hvcc = hevc_config(&parameters)?;
                for kind in [32, 33, 34] {
                    let nalus: Vec<_> = parameters
                        .iter()
                        .filter(|unit| nal_kind(codec, unit) == kind)
                        .cloned()
                        .collect();
                    if nalus.is_empty() || nalus.len() > u16::MAX as usize {
                        return Err(Error::Protocol("invalid H.265 parameter sets"));
                    }
                    hvcc.arrays.push(HvcCArray {
                        completeness: true,
                        nal_unit_type: kind,
                        nalus,
                    });
                }
                mp4_atom::Codec::Hvc1(Hvc1 {
                    visual,
                    hvcc,
                    ..Default::default()
                })
            }
            _ => return Err(Error::Unsupported("MP4 video format")),
        };
        write_init(&mut file, frame, entry)?;
        Ok(Self {
            file,
            codec,
            parameters,
            sequence: 1,
            pending: None,
            committed_tail: None,
            last_tick: None,
            video: Run::default(),
            #[cfg(feature = "audio")]
            audio: Run::default(),
            #[cfg(feature = "audio")]
            audio_end: 0,
            dirty: false,
        })
    }

    pub(super) fn parameters_changed(&self, frame: &VideoFrame) -> Result<bool> {
        if !frame.keyframe {
            return Ok(false);
        }
        Ok(annex_b(&frame.data)?
            .into_iter()
            .filter(|unit| is_parameter(self.codec, unit))
            .any(|unit| !self.parameters.iter().any(|previous| previous == unit)))
    }

    pub(super) fn video(&mut self, frame: &VideoFrame, pts_us: u64) -> Result<()> {
        let time = video_ticks(pts_us);
        let time = self.last_tick.map_or(time, |last| time.max(last + 1));
        self.last_tick = Some(time);
        let mut data = Vec::with_capacity(frame.data.len());
        for unit in annex_b(&frame.data)? {
            if !is_parameter(self.codec, unit) {
                let length = u32::try_from(unit.len())
                    .map_err(|_| Error::Protocol("MP4 NAL is too large"))?;
                data.extend_from_slice(&length.to_be_bytes());
                data.extend_from_slice(unit);
            }
        }
        if data.is_empty() {
            return Err(Error::Protocol("MP4 access unit contains no video"));
        }
        if let Some(previous) = self.pending.take() {
            self.queue_video(previous, time);
        }
        self.update_tail(time)?;
        if frame.keyframe
            || time - self.video.start >= u64::from(VIDEO_TIMESCALE)
            || self.video.data.len() >= MAX_FRAGMENT_BYTES
        {
            self.flush_fragment()?;
        }
        self.pending = Some(Sample {
            time,
            data,
            keyframe: frame.keyframe,
        });
        Ok(())
    }

    #[cfg(feature = "audio")]
    pub(super) fn audio(&mut self, data: &[u8], pts_us: u64) -> Result<()> {
        let time = (u128::from(pts_us) * u128::from(AUDIO_TIMESCALE) / 1_000_000) as u64;
        if time < self.audio_end {
            return Ok(());
        }
        if time > self.audio_end && !self.audio.entries.is_empty() {
            self.flush_fragment()?;
        }
        let duration = AUDIO_TIMESCALE / 50;
        self.audio.push(time, duration, data, true);
        self.audio_end = time + u64::from(duration);
        Ok(())
    }

    fn queue_video(&mut self, sample: Sample, end: u64) {
        self.video.push(
            sample.time,
            duration(sample.time, end),
            &sample.data,
            sample.keyframe,
        );
    }

    fn flush_fragment(&mut self) -> Result<Option<u64>> {
        let mut tracks = Vec::new();
        // Keep the video run last so its last sample duration can be updated in place.
        #[cfg(feature = "audio")]
        if let Some(audio) = self.audio.traf(AUDIO_TRACK) {
            tracks.push(audio);
        }
        let video_samples = self.video.entries.len();
        if let Some(video) = self.video.traf(TRACK) {
            tracks.push(video);
        }
        if tracks.is_empty() {
            return Ok(None);
        }
        let mut moof = Moof {
            mfhd: Mfhd {
                sequence_number: self.sequence,
            },
            traf: tracks,
        };
        let mut header = Vec::new();
        moof.write_to(&mut header)?;
        let moof_size = header.len();
        let offset = moof_size + 8;
        #[cfg(feature = "audio")]
        let audio_size = self.audio.data.len();
        #[cfg(not(feature = "audio"))]
        let audio_size = 0;
        #[cfg(feature = "audio")]
        if let Some(audio) = moof
            .traf
            .first_mut()
            .filter(|traf| traf.tfhd.track_id == AUDIO_TRACK)
        {
            audio.trun[0].data_offset = Some(offset as i32);
        }
        if video_samples != 0 {
            moof.traf.last_mut().expect("video run").trun[0].data_offset =
                Some((offset + audio_size) as i32);
        }
        let data_size = audio_size + self.video.data.len();
        header.clear();
        moof.write_to(&mut header)?;
        Header {
            kind: b"mdat".into(),
            size: Some(data_size),
        }
        .write_to(&mut header)?;
        let start = self.file.stream_position()?;
        self.file.write_all(&header)?;
        #[cfg(feature = "audio")]
        {
            self.file.write_all(&self.audio.data)?;
            self.audio.data.clear();
        }
        self.file.write_all(&self.video.data)?;
        self.video.data.clear();
        self.dirty = true;
        self.sequence = self.sequence.wrapping_add(1);

        // The last trun belongs to video. mp4-atom writes a single sample's
        // flags before the table, and writes flags in each row for longer runs.
        let row_bytes = if video_samples == 1 { 8 } else { 12 };
        Ok((video_samples != 0).then_some(start + moof_size as u64 - row_bytes))
    }

    fn update_tail(&mut self, end: u64) -> Result<()> {
        if let Some((time, offset)) = self.committed_tail.take() {
            let file_end = self.file.stream_position()?;
            self.file.seek(SeekFrom::Start(offset))?;
            self.file.write_all(&duration(time, end).to_be_bytes())?;
            self.file.seek(SeekFrom::Start(file_end))?;
            self.dirty = true;
        }
        Ok(())
    }

    pub(super) fn checkpoint(&mut self, end_us: u64) -> Result<()> {
        let end = video_ticks(end_us);
        let tail = self.pending.take().map(|sample| {
            let time = sample.time;
            self.queue_video(sample, end);
            time
        });
        let offset = self.flush_fragment()?;
        if let Some(time) = tail {
            self.committed_tail = offset.map(|offset| (time, offset));
        }
        if self.dirty {
            self.file.sync_data()?;
            self.dirty = false;
        }
        Ok(())
    }

    pub(super) fn finish(mut self, end_us: u64) -> Result<()> {
        let end = video_ticks(end_us);
        self.update_tail(end)?;
        if let Some(sample) = self.pending.take() {
            self.queue_video(sample, end);
        }
        self.flush_fragment()?;
        self.file.sync_all()?;
        Ok(())
    }
}

fn video_ticks(pts_us: u64) -> u64 {
    let tick = 1_000_000 / u64::from(VIDEO_TIMESCALE);
    pts_us.saturating_add(tick / 2) / tick
}

fn duration(start: u64, end: u64) -> u32 {
    u32::try_from(end.saturating_sub(start).max(1)).unwrap_or(u32::MAX)
}

fn write_init(file: &mut File, frame: &VideoFrame, codec: mp4_atom::Codec) -> Result<()> {
    Ftyp {
        major_brand: b"iso6".into(),
        minor_version: 0,
        compatible_brands: vec![b"iso6".into(), b"isom".into(), b"mp41".into()],
    }
    .write_to(file)?;
    let tracks = vec![
        Trak {
            tkhd: Tkhd {
                track_id: TRACK,
                enabled: true,
                in_movie: true,
                width: (frame.width as u16).into(),
                height: (frame.height as u16).into(),
                ..Default::default()
            },
            mdia: media(
                codec,
                VIDEO_TIMESCALE,
                b"vide",
                "VideoHandler",
                Minf {
                    vmhd: Some(Vmhd::default()),
                    ..Default::default()
                },
            ),
            ..Default::default()
        },
        #[cfg(feature = "audio")]
        opus_track(),
    ];
    let trex = tracks
        .iter()
        .map(|track| Trex {
            track_id: track.tkhd.track_id,
            default_sample_description_index: 1,
            ..Default::default()
        })
        .collect();
    let mut movie = Vec::new();
    Mvhd {
        timescale: MOVIE_TIMESCALE,
        next_track_id: tracks.len() as u32 + 1,
        ..Default::default()
    }
    .write_to(&mut movie)?;
    for track in tracks {
        track.write_to(&mut movie)?;
    }
    // Fragmented MP4 places the movie extensions after the track declarations.
    Mvex { mehd: None, trex }.write_to(&mut movie)?;
    Header {
        kind: b"moov".into(),
        size: Some(movie.len()),
    }
    .write_to(file)?;
    file.write_all(&movie)?;
    Ok(())
}

fn media(
    codec: mp4_atom::Codec,
    timescale: u32,
    handler: &[u8; 4],
    name: &str,
    minf: Minf,
) -> Mdia {
    Mdia {
        mdhd: Mdhd {
            timescale,
            language: "und".into(),
            ..Default::default()
        },
        hdlr: Hdlr {
            handler: handler.into(),
            name: name.into(),
        },
        minf: Minf {
            dinf: Dinf {
                dref: Dref {
                    entries: vec![DrefEntry::Url(Url::default())],
                },
            },
            stbl: Stbl {
                stsd: Stsd {
                    codecs: vec![codec],
                },
                stco: Some(Stco::default()),
                ..Default::default()
            },
            ..minf
        },
    }
}

#[cfg(feature = "audio")]
fn opus_track() -> Trak {
    let codec = mp4_atom::Codec::Opus(mp4_atom::Opus {
        audio: mp4_atom::Audio {
            data_reference_index: 1,
            channel_count: 2,
            sample_size: 16,
            sample_rate: (AUDIO_TIMESCALE as u16).into(),
        },
        dops: mp4_atom::Dops {
            output_channel_count: 2,
            pre_skip: 312,
            input_sample_rate: AUDIO_TIMESCALE,
            output_gain: 0,
            channel_mapping: None,
        },
        btrt: None,
    });
    Trak {
        tkhd: Tkhd {
            track_id: AUDIO_TRACK,
            enabled: true,
            in_movie: true,
            volume: 1u8.into(),
            ..Default::default()
        },
        mdia: media(
            codec,
            AUDIO_TIMESCALE,
            b"soun",
            "SoundHandler",
            Minf {
                smhd: Some(mp4_atom::Smhd::default()),
                ..Default::default()
            },
        ),
        ..Default::default()
    }
}

fn annex_b(data: &[u8]) -> Result<Vec<&[u8]>> {
    // In either start code form, 00 00 01 follows any extra leading/trailing zero bytes.
    let mut prefixes = data
        .windows(3)
        .enumerate()
        .filter_map(|(index, bytes)| (bytes == [0, 0, 1]).then_some(index));
    let first = prefixes
        .next()
        .ok_or(Error::Protocol("missing Annex B start code"))?;
    if data[..first].iter().any(|byte| *byte != 0) {
        return Err(Error::Protocol("invalid Annex B start code"));
    }
    let mut start = first + 3;
    let mut units = Vec::new();
    for end in prefixes.chain(std::iter::once(data.len())) {
        let unit = data.get(start..end).unwrap_or_default();
        let length = unit
            .iter()
            .rposition(|byte| *byte != 0)
            .map_or(0, |last| last + 1);
        let unit = &unit[..length];
        if unit.is_empty() {
            return Err(Error::Protocol("empty Annex B NAL"));
        }
        units.push(unit);
        start = end + 3;
    }
    Ok(units)
}

fn nal_kind(codec: Codec, unit: &[u8]) -> u8 {
    if codec == Codec::H264 {
        unit[0] & 31
    } else {
        (unit[0] >> 1) & 63
    }
}

fn is_parameter(codec: Codec, unit: &[u8]) -> bool {
    match codec {
        Codec::H264 => matches!(nal_kind(codec, unit), 7 | 8),
        Codec::H265 => matches!(nal_kind(codec, unit), 32..=34),
        _ => false,
    }
}

fn hevc_config(parameters: &[Vec<u8>]) -> Result<Hvcc> {
    let invalid = Error::Protocol("invalid H.265 sequence parameter set");
    let sps = parameters
        .iter()
        .find(|unit| nal_kind(Codec::H265, unit) == 33)
        .ok_or(invalid)?;
    let mut rbsp = Vec::new();
    let mut zeros = 0;
    for byte in sps.iter().copied().skip(2) {
        if zeros == 2 && byte == 3 {
            zeros = 0;
            continue;
        }
        rbsp.push(byte);
        zeros = if byte == 0 { zeros + 1 } else { 0 };
    }
    parse_hevc_sps(&rbsp).ok_or(Error::Protocol("invalid H.265 sequence parameter set"))
}

fn parse_hevc_sps(rbsp: &[u8]) -> Option<Hvcc> {
    let profile = *rbsp.get(1)?;
    let layers = (*rbsp.first()? >> 1) & 7;
    let mut bits = Bits {
        data: rbsp,
        position: 13 * 8,
    };
    let flags = bits.read(layers * 2)?;
    if layers > 0 {
        bits.skip(2 * (8 - layers))?;
    }
    for layer in (0..layers).rev() {
        let flags = (flags >> (layer * 2)) & 3;
        bits.skip(if flags & 2 != 0 { 88 } else { 0 })?;
        bits.skip(if flags & 1 != 0 { 8 } else { 0 })?;
    }
    bits.ue()?; // SPS id
    let chroma = u8::try_from(bits.ue()?).ok()?;
    if chroma == 3 {
        bits.skip(1)?; // separate colour plane
    }
    bits.ue()?; // width
    bits.ue()?; // height
    if bits.read(1)? != 0 {
        for _ in 0..4 {
            bits.ue()?; // conformance window
        }
    }
    let luma_depth = u8::try_from(bits.ue()?).ok()?;
    let chroma_depth = u8::try_from(bits.ue()?).ok()?;
    if chroma > 3 || luma_depth > 7 || chroma_depth > 7 || layers > 6 {
        return None;
    }
    Some(Hvcc {
        configuration_version: 1,
        general_profile_space: profile >> 6,
        general_tier_flag: profile & 32 != 0,
        general_profile_idc: profile & 31,
        general_profile_compatibility_flags: rbsp.get(2..6)?.try_into().ok()?,
        general_constraint_indicator_flags: rbsp.get(6..12)?.try_into().ok()?,
        general_level_idc: *rbsp.get(12)?,
        chroma_format_idc: chroma,
        bit_depth_luma_minus8: luma_depth,
        bit_depth_chroma_minus8: chroma_depth,
        num_temporal_layers: layers + 1,
        temporal_id_nested: rbsp[0] & 1 != 0,
        length_size_minus_one: 3,
        ..Default::default()
    })
}

struct Bits<'a> {
    data: &'a [u8],
    position: usize,
}

impl Bits<'_> {
    fn skip(&mut self, count: u8) -> Option<()> {
        self.position += usize::from(count);
        (self.position <= self.data.len() * 8).then_some(())
    }

    fn read(&mut self, count: u8) -> Option<u32> {
        let mut value = 0;
        for _ in 0..count {
            let byte = *self.data.get(self.position / 8)?;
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
