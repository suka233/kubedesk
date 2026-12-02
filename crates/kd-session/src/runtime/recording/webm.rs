use std::{
    fs::File,
    io::{self, Seek, SeekFrom, Write},
};

use kd_proto::v1::{Codec, VideoFrame};
use scuffle_av1::{ObuHeader, ObuType, seq::SequenceHeaderObu};
use webm_iterable::{
    WebmWriter, WriteOptions,
    matroska_spec::{Master, MatroskaSpec as Tag, SimpleBlock},
};

use crate::{Error, Result};

const VIDEO_TRACK: u64 = 1;
#[cfg(feature = "audio")]
const AUDIO_TRACK: u64 = 2;
const DURATION_HEADER: [u8; 3] = [0x44, 0x89, 0x88];
const DURATION_SIZE: usize = DURATION_HEADER.len() + size_of::<f64>();

pub(super) struct Webm {
    writer: WebmWriter<File>,
    segment_data: u64,
    duration_offset: u64,
    cluster_time: Option<u64>,
    cues: Vec<(u64, u64)>,
    end_us: u64,
    dirty: bool,
    #[cfg(feature = "audio")]
    last_audio: Option<u64>,
}

impl Webm {
    pub(super) fn new(file: File, codec: Codec, frame: &VideoFrame) -> Result<Self> {
        let (codec_id, private) = match codec {
            Codec::Vp8 => ("V_VP8", None),
            Codec::Vp9 => ("V_VP9", None),
            Codec::Av1 => ("V_AV1", Some(av1_private(&frame.data)?)),
            _ => return Err(Error::Unsupported("WebM video format")),
        };
        let mut writer = WebmWriter::new(file);
        writer.write(&Tag::Ebml(Master::Full(vec![
            Tag::EbmlVersion(1),
            Tag::EbmlReadVersion(1),
            Tag::EbmlMaxIdLength(4),
            Tag::EbmlMaxSizeLength(8),
            Tag::DocType("webm".into()),
            Tag::DocTypeVersion(4),
            Tag::DocTypeReadVersion(2),
        ])))?;
        let segment_data = writer.get_mut().stream_position()? + 12;
        writer.write_advanced(
            &Tag::Segment(Master::Start),
            WriteOptions::is_unknown_sized_element(),
        )?;
        writer.write(&Tag::Info(Master::Start))?;
        writer.write(&Tag::TimestampScale(1_000_000))?;
        writer.write(&Tag::MuxingApp("KubeDesk".into()))?;
        writer.write(&Tag::WritingApp("KubeDesk".into()))?;
        // Reserve space with an EBML Void. An interrupted live segment keeps
        // an unspecified duration until the reader reaches the last block.
        writer.write_raw(0xec, &[0; DURATION_SIZE - 2])?;
        writer.write(&Tag::Info(Master::End))?;
        let duration_offset = writer.get_mut().stream_position()? - DURATION_SIZE as u64;
        let mut video = vec![
            Tag::TrackNumber(VIDEO_TRACK),
            Tag::TrackUID(VIDEO_TRACK),
            Tag::TrackType(1),
            Tag::FlagLacing(0),
            Tag::CodecID(codec_id.into()),
            Tag::Video(Master::Full(vec![
                Tag::PixelWidth(u64::from(frame.width)),
                Tag::PixelHeight(u64::from(frame.height)),
            ])),
        ];
        if let Some(private) = private {
            video.push(Tag::CodecPrivate(private));
        }
        let tracks = vec![
            Tag::TrackEntry(Master::Full(video)),
            #[cfg(feature = "audio")]
            opus_track(),
        ];
        writer.write(&Tag::Tracks(Master::Full(tracks)))?;
        Ok(Self {
            writer,
            segment_data,
            duration_offset,
            cluster_time: None,
            cues: Vec::new(),
            end_us: 0,
            dirty: false,
            #[cfg(feature = "audio")]
            last_audio: None,
        })
    }

    pub(super) fn video(&mut self, frame: &VideoFrame, pts_us: u64) -> Result<()> {
        self.block(VIDEO_TRACK, &frame.data, pts_us, frame.keyframe)
    }

    #[cfg(feature = "audio")]
    pub(super) fn audio(&mut self, data: &[u8], pts_us: u64) -> Result<()> {
        if self
            .last_audio
            .is_some_and(|last| pts_us < last.saturating_add(super::OPUS_FRAME_US))
        {
            return Ok(());
        }
        self.block(AUDIO_TRACK, data, pts_us, true)?;
        self.last_audio = Some(pts_us);
        self.end_us = self.end_us.max(pts_us.saturating_add(super::OPUS_FRAME_US));
        Ok(())
    }

    fn block(&mut self, track: u64, data: &[u8], pts_us: u64, keyframe: bool) -> Result<()> {
        let time = pts_us / 1000;
        let cue = track == VIDEO_TRACK && keyframe;
        if cue
            || self.cluster_time.is_none_or(|start| {
                time >= start + 1000 || start.saturating_sub(time) > i16::MAX as u64
            })
        {
            if self.cluster_time.is_some() {
                self.writer.write(&Tag::Cluster(Master::End))?;
            }
            if cue {
                let position = self.writer.get_mut().stream_position()? - self.segment_data;
                self.cues.push((time, position));
            }
            self.writer.write_advanced(
                &Tag::Cluster(Master::Start),
                WriteOptions::is_unknown_sized_element(),
            )?;
            self.writer.write(&Tag::Timestamp(time))?;
            self.cluster_time = Some(time);
        }
        let start = self.cluster_time.expect("cluster started");
        let offset = i16::try_from(i128::from(time) - i128::from(start))
            .map_err(|_| Error::Protocol("WebM cluster timestamp out of range"))?;
        let block = SimpleBlock::new_uncheked(data, track, offset, false, None, false, keyframe);
        self.writer.write::<Tag>(&block.into())?;
        self.end_us = self.end_us.max(pts_us.saturating_add(1_000));
        self.dirty = true;
        Ok(())
    }

    pub(super) fn checkpoint(&mut self) -> Result<()> {
        if self.dirty {
            self.writer.get_ref().sync_data()?;
            self.dirty = false;
        }
        Ok(())
    }

    pub(super) fn finish(mut self, end_us: u64) -> Result<()> {
        if self.cluster_time.is_some() {
            self.writer.write(&Tag::Cluster(Master::End))?;
        }
        self.writer.write(&Tag::Cues(Master::Full(
            self.cues
                .into_iter()
                .map(|(time, position)| {
                    Tag::CuePoint(Master::Full(vec![
                        Tag::CueTime(time),
                        Tag::CueTrackPositions(Master::Full(vec![
                            Tag::CueTrack(VIDEO_TRACK),
                            Tag::CueClusterPosition(position),
                        ])),
                    ]))
                })
                .collect(),
        )))?;
        self.writer.write(&Tag::Segment(Master::End))?;
        let file = self.writer.get_mut();
        file.seek(SeekFrom::Start(self.duration_offset))?;
        let duration_ms = self.end_us.max(end_us) as f64 / 1000.0;
        let mut duration = [0; DURATION_SIZE];
        duration[..DURATION_HEADER.len()].copy_from_slice(&DURATION_HEADER);
        duration[DURATION_HEADER.len()..].copy_from_slice(&duration_ms.to_be_bytes());
        file.write_all(&duration)?;
        file.sync_all()?;
        Ok(())
    }
}

#[cfg(feature = "audio")]
fn opus_track() -> Tag {
    // Opus capture produces 48 kHz stereo with the libopus audio lookahead of
    // 312 samples. Seek pre-roll lets the player warm up the decoder.
    let header = b"OpusHead\x01\x02\x38\x01\x80\xbb\x00\x00\x00\x00\x00";
    Tag::TrackEntry(Master::Full(vec![
        Tag::TrackNumber(AUDIO_TRACK),
        Tag::TrackUID(AUDIO_TRACK),
        Tag::TrackType(2),
        Tag::FlagLacing(0),
        Tag::CodecID("A_OPUS".into()),
        Tag::CodecPrivate(header.to_vec()),
        Tag::CodecDelay(6_500_000),
        Tag::SeekPreRoll(80_000_000),
        Tag::Audio(Master::Full(vec![
            Tag::Channels(2),
            Tag::SamplingFrequency(48_000.0),
        ])),
    ]))
}

fn av1_private(mut data: &[u8]) -> Result<Vec<u8>> {
    while !data.is_empty() {
        let header = ObuHeader::parse(&mut data)?;
        let size = header.size.unwrap_or(data.len() as u64);
        let size = usize::try_from(size).map_err(io::Error::other)?;
        let (mut payload, rest) = data
            .split_at_checked(size)
            .ok_or(Error::Protocol("truncated AV1 OBU"))?;
        if header.obu_type == ObuType::SequenceHeader {
            let sequence = SequenceHeaderObu::parse(header, &mut payload)?;
            let point = sequence
                .operating_points
                .first()
                .ok_or(Error::Protocol("AV1 has no operating point"))?;
            let color = sequence.color_config;
            // Matroska uses the four fixed av1C bytes. The sequence OBU remains
            // in the keyframe's original temporal unit.
            return Ok(vec![
                0x81,
                (sequence.seq_profile << 5) | point.seq_level_idx,
                (u8::from(point.seq_tier) << 7)
                    | (u8::from(color.bit_depth > 8) << 6)
                    | (u8::from(color.bit_depth == 12) << 5)
                    | (u8::from(color.mono_chrome) << 4)
                    | (u8::from(color.subsampling_x) << 3)
                    | (u8::from(color.subsampling_y) << 2)
                    | color.chroma_sample_position,
                0,
            ]);
        }
        data = rest;
    }
    Err(Error::Protocol(
        "AV1 keyframe is missing the sequence header",
    ))
}
