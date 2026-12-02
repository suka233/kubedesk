//! Session recordings remux encoded packets into independently playable files.

mod mp4;
mod webm;

use std::{
    ffi::OsString,
    fs::{self, OpenOptions},
    io,
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use kd_proto::v1::{Codec, Permission, VideoFrame};
use tokio::sync::{broadcast, watch};

use self::{mp4::Mp4, webm::Webm};
use super::{SecureSession, SessionEvent};
use crate::{Error, Result};

#[cfg(feature = "audio")]
const OPUS_FRAME_US: u64 = 20_000;
const CHECKPOINT_INTERVAL: Duration = Duration::from_secs(1);

impl From<mp4_atom::Error> for Error {
    fn from(error: mp4_atom::Error) -> Self {
        io::Error::other(error).into()
    }
}
impl From<webm_iterable::errors::TagWriterError> for Error {
    fn from(error: webm_iterable::errors::TagWriterError) -> Self {
        io::Error::other(error).into()
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
struct Format {
    codec: Codec,
    width: u32,
    height: u32,
    display: u64,
    workspace_target: u64,
}
impl Format {
    fn of(frame: &VideoFrame) -> Result<Self> {
        let codec =
            Codec::try_from(frame.codec).map_err(|_| Error::Protocol("unknown recording codec"))?;
        if codec == Codec::Unspecified
            || frame.width == 0
            || frame.height == 0
            || frame.width > u16::MAX as u32
            || frame.height > u16::MAX as u32
        {
            return Err(Error::Protocol("invalid recording video format"));
        }
        Ok(Self {
            codec,
            width: frame.width,
            height: frame.height,
            display: frame.display_id,
            workspace_target: frame.workspace_input_id,
        })
    }
}

fn extension(codec: Codec) -> Result<&'static str> {
    match codec {
        Codec::Vp8 | Codec::Vp9 | Codec::Av1 => Ok("webm"),
        Codec::H264 | Codec::H265 => Ok("mp4"),
        Codec::Unspecified => Err(Error::Unsupported("recording codec")),
    }
}

/// A private recording destination. Files are created on a keyframe in the selected container.
pub struct RecordingFile {
    requested: PathBuf,
    path: Option<PathBuf>,
    segment: Option<Segment>,
    waiting: Option<Format>,
    part: u32,
    frames: u64,
}

#[derive(Default)]
struct WriteOutcome {
    request_keyframe: bool,
    opened: Option<PathBuf>,
}

impl RecordingFile {
    /// Checks that the directory can be written before the video codec is known.
    pub fn create(path: impl AsRef<Path>) -> Result<Self> {
        let path = path.as_ref();
        if path.file_stem().is_none() {
            return Err(
                io::Error::new(io::ErrorKind::InvalidInput, "missing recording file name").into(),
            );
        }
        let parent = path
            .parent()
            .filter(|parent| !parent.as_os_str().is_empty());
        tempfile::tempfile_in(parent.unwrap_or_else(|| Path::new(".")))?;
        Ok(Self {
            requested: path.into(),
            path: None,
            segment: None,
            waiting: None,
            part: 1,
            frames: 0,
        })
    }

    fn part_path(&self, codec: Codec) -> Result<PathBuf> {
        let ext = extension(codec)?;
        if self.part == 1 {
            return Ok(self.requested.with_extension(ext));
        }
        let mut name = OsString::from(
            self.requested
                .file_stem()
                .expect("validated recording file name"),
        );
        name.push(format!("-{}.{ext}", self.part));
        Ok(self.requested.with_file_name(name))
    }

    fn prepare(&mut self, codec: Codec) -> Result<PathBuf> {
        let path = self.part_path(codec)?;
        match fs::symlink_metadata(&path) {
            Ok(_) => {
                return Err(io::Error::new(
                    io::ErrorKind::AlreadyExists,
                    format!("recording already exists: {}", path.display()),
                )
                .into());
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(error.into()),
        }
        self.path = Some(path.clone());
        Ok(path)
    }

    /// Returns the current destination, or the requested path before the codec is known.
    pub fn path(&self) -> &Path {
        self.path.as_deref().unwrap_or(&self.requested)
    }

    /// Video access units accepted across the recording's segments.
    pub fn frame_count(&self) -> u64 {
        self.frames
    }

    /// Remuxes a video access unit, waiting for a keyframe on each new segment.
    pub fn write(&mut self, frame: &VideoFrame) -> Result<()> {
        self.write_at(frame, Instant::now()).map(|_| ())
    }

    fn write_at(&mut self, frame: &VideoFrame, observed: Instant) -> Result<WriteOutcome> {
        let format = Format::of(frame)?;
        if let Some(segment) = &self.segment {
            if frame.pts_us <= segment.last_video {
                return Ok(WriteOutcome::default());
            }
            let changed = segment.format != format
                || matches!(&segment.mux, Mux::Mp4(mp4) if mp4.parameters_changed(frame)?);
            if changed {
                self.segment
                    .take()
                    .expect("active segment")
                    .finish(frame.pts_us)?;
                self.part = self
                    .part
                    .checked_add(1)
                    .ok_or(Error::Protocol("too many recording segments"))?;
            }
        }

        let mut outcome = WriteOutcome::default();
        if self.segment.is_none() {
            if !frame.keyframe {
                outcome.request_keyframe = self.waiting.replace(format) != Some(format);
                return Ok(outcome);
            }
            self.waiting = None;
            let path = self.part_path(format.codec)?;
            let mut options = OpenOptions::new();
            options.create_new(true).write(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                options.mode(0o600);
            }
            let file = options.open(&path)?;
            let mux = match format.codec {
                Codec::H264 | Codec::H265 => Mp4::new(file, format.codec, frame).map(Mux::Mp4),
                _ => Webm::new(file, format.codec, frame).map(Mux::Webm),
            };
            let mux = match mux {
                Ok(mux) => mux,
                Err(error) => {
                    let _ = fs::remove_file(&path);
                    return Err(error);
                }
            };
            self.segment = Some(Segment {
                format,
                mux,
                origin: frame.pts_us,
                last_video: frame.pts_us,
                last_observed: observed,
                last_checkpoint: Instant::now(),
            });
            self.path = Some(path.clone());
            outcome.opened = Some(path);
        }
        let segment = self.segment.as_mut().expect("active segment");
        segment.video(frame, observed)?;
        if outcome.opened.is_some() {
            segment.checkpoint(frame.pts_us + 33_333)?;
        }
        self.frames += 1;
        Ok(outcome)
    }

    /// Finalizes the last segment and synchronizes it to disk.
    pub fn finish(&mut self) -> Result<()> {
        if let Some(segment) = self.segment.take() {
            let end = segment.estimated_end(Instant::now());
            segment.finish(end)?;
        }
        Ok(())
    }
}

enum Mux {
    Mp4(Mp4),
    Webm(Webm),
}

struct Segment {
    format: Format,
    mux: Mux,
    origin: u64,
    last_video: u64,
    last_observed: Instant,
    last_checkpoint: Instant,
}
impl Segment {
    fn video(&mut self, frame: &VideoFrame, observed: Instant) -> Result<()> {
        let time = frame.pts_us - self.origin;
        match &mut self.mux {
            Mux::Mp4(mp4) => mp4.video(frame, time)?,
            Mux::Webm(webm) => webm.video(frame, time)?,
        }
        self.last_video = frame.pts_us;
        self.last_observed = observed;
        Ok(())
    }

    fn estimated_end(&self, now: Instant) -> u64 {
        let elapsed = now
            .saturating_duration_since(self.last_observed)
            .as_micros() as u64;
        self.last_video.saturating_add(elapsed.max(1_000))
    }

    fn checkpoint(&mut self, end: u64) -> Result<()> {
        match &mut self.mux {
            Mux::Mp4(mp4) => mp4.checkpoint(end - self.origin)?,
            Mux::Webm(webm) => webm.checkpoint()?,
        }
        self.last_checkpoint = Instant::now();
        Ok(())
    }

    fn finish(self, end: u64) -> Result<()> {
        let end = end - self.origin;
        match self.mux {
            Mux::Mp4(mp4) => mp4.finish(end),
            Mux::Webm(webm) => webm.finish(end),
        }
    }
}

#[cfg(feature = "audio")]
#[derive(Default)]
pub(super) struct AudioClock(Option<(u64, u64)>);

#[derive(Clone)]
pub(super) struct RecordingControl {
    state: Arc<Mutex<State>>,
    events: broadcast::Sender<SessionEvent>,
    grants: watch::Receiver<Vec<Permission>>,
    required: bool,
}

#[derive(Default)]
struct State {
    file: Option<RecordingFile>,
    latest_video: Option<(u64, u64)>,
    saved: Vec<PathBuf>,
    failure: Option<Error>,
}

impl RecordingControl {
    pub(super) fn new(session: &SecureSession, required: bool) -> Self {
        Self {
            state: Arc::default(),
            events: session.events.clone(),
            grants: session.permission_changes(),
            required,
        }
    }

    pub(super) fn attach(
        &self,
        mut file: RecordingFile,
        codec: Option<Codec>,
    ) -> Result<Option<PathBuf>> {
        let mut state = self.state.lock().expect("recording poisoned");
        if state.file.is_some() {
            return Err(Error::Protocol("recording is already active"));
        }
        let path = codec.map(|codec| file.prepare(codec)).transpose()?;
        state.file = Some(file);
        state.saved.clear();
        Ok(path)
    }

    pub(super) fn set_initial(&self, file: RecordingFile) {
        let mut state = self.state.lock().expect("recording poisoned");
        state.file = Some(file);
        state.saved.clear();
    }

    pub(super) fn path(&self) -> Option<PathBuf> {
        self.state
            .lock()
            .expect("recording poisoned")
            .file
            .as_ref()?
            .path
            .clone()
    }

    pub(super) fn saved(&self) -> Vec<PathBuf> {
        self.state.lock().expect("recording poisoned").saved.clone()
    }

    pub(super) fn active(&self) -> bool {
        self.state
            .lock()
            .expect("recording poisoned")
            .file
            .is_some()
    }

    pub(super) fn display(&self) -> Option<u64> {
        self.state
            .lock()
            .expect("recording poisoned")
            .latest_video
            .map(|(_, display)| display)
    }

    pub(super) fn video(&self, frame: &VideoFrame, observed: Instant) -> Result<bool> {
        if !self.grants.borrow().contains(&Permission::View) {
            return Ok(false);
        }
        let mut state = self.state.lock().expect("recording poisoned");
        if let Some(error) = state.failure.take() {
            return Err(error);
        }
        // Stream replacement can leave an older access unit queued on the previous reader.
        if state
            .latest_video
            .is_some_and(|(pts, _)| pts >= frame.pts_us)
        {
            return Ok(false);
        }
        state.latest_video = Some((frame.pts_us, frame.display_id));
        match state.file.as_mut() {
            Some(file) => {
                let outcome = file.write_at(frame, observed)?;
                if let Some(path) = outcome.opened {
                    tracing::info!(path = %path.display(), "opened recording segment");
                    state.saved.push(path.clone());
                    let _ = self.events.send(SessionEvent::RecordingSegment(path));
                }
                Ok(outcome.request_keyframe)
            }
            None if self.required => Err(Error::PermissionDenied),
            None => Ok(false),
        }
    }

    #[cfg(feature = "audio")]
    pub(super) fn audio(&self, clock: &mut AudioClock, sequence: u64, data: &[u8], now: Instant) {
        let mut state = self.state.lock().expect("recording poisoned");
        let Some(segment) = state.file.as_mut().and_then(|file| file.segment.as_mut()) else {
            return;
        };
        let estimate = segment.estimated_end(now);
        // The audio stream carries a sequence number and fixed 20 ms packets.
        // Align its first packet to video, then advance on its own sample clock.
        let (first, base) = *clock.0.get_or_insert((sequence, estimate));
        let mut time =
            base.saturating_add(sequence.saturating_sub(first).saturating_mul(OPUS_FRAME_US));
        if time.abs_diff(estimate) > 1_000_000 {
            // Re-anchor after an extended capture/delivery gap or a discontinuity.
            clock.0 = Some((sequence, estimate));
            time = estimate;
        }
        let Some(relative) = time.checked_sub(segment.origin) else {
            return;
        };
        let result = match &mut segment.mux {
            Mux::Mp4(mp4) => mp4.audio(data, relative),
            Mux::Webm(webm) => webm.audio(data, relative),
        };
        if let Err(error) = result {
            state.file = None;
            state.failure = Some(error);
        }
    }

    pub(super) fn checkpoint(&self) -> Result<()> {
        let mut state = self.state.lock().expect("recording poisoned");
        if let Some(error) = state.failure.take() {
            return Err(error);
        }
        if let Some(segment) = state.file.as_mut().and_then(|file| file.segment.as_mut())
            && segment.last_checkpoint.elapsed() >= CHECKPOINT_INTERVAL
        {
            let end = segment.estimated_end(Instant::now());
            segment.checkpoint(end)?;
        }
        Ok(())
    }

    pub(super) fn stop(&self) -> Result<()> {
        if self.required {
            return Err(Error::PermissionDenied);
        }
        self.finish()
    }

    pub(super) fn finish(&self) -> Result<()> {
        let mut state = self.state.lock().expect("recording poisoned");
        if let Some(error) = state.failure.take() {
            return Err(error);
        }
        if let Some(mut file) = state.file.take() {
            file.finish()?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests;
