//! Durable placement and zoom records scoped to one native desktop.

use std::{
    fs::{self, File},
    io::{self, Read, Write},
    path::{Path, PathBuf},
};

use kd_a11y::workspace::{Placement, Window};
use kd_proto::v1::WorkspaceStatus as Status;

/// Changes to one window that still require cleanup.
#[derive(Clone, Copy, Debug, serde::Serialize, serde::Deserialize)]
pub struct Record {
    /// Native handle and process identity.
    pub window: Window,
    /// Original physical placement, when a resize or move was applied.
    pub placement: Option<Placement>,
    /// Outstanding zoom shortcuts sent to the app.
    #[serde(default)]
    pub zoom: i32,
    /// Original physical desktop display, when moving to a virtual display.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub display: Option<OriginalDisplay>,
    /// Placement measured relative to the saved screen, or a window created during app view.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub app_view: Option<AppViewPlacement>,
    /// Whether the selected window was minimized when borrowed for an app view.
    #[serde(default)]
    pub app_view_minimized: bool,
}

/// Recovery destination for an application window whose placement was changed.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub enum AppViewPlacement {
    /// Use the original display if it still exists.
    OriginalDisplay,
    /// The window opened during the session and goes to the physical primary display.
    NewWindow,
}

/// Physical display and its origin when the placement was saved.
#[derive(Clone, Copy, Debug, serde::Serialize, serde::Deserialize)]
pub struct OriginalDisplay {
    /// Core Graphics display ID.
    pub id: u32,
    /// Horizontal origin in Quartz points.
    pub x: f64,
    /// Vertical origin in Quartz points.
    pub y: f64,
}

/// Original placements and outstanding zoom steps for one desktop login.
pub trait Store: Send + Sync {
    /// Reads the record for a validated window identity.
    fn load(&self, window: Window) -> Result<Option<Record>, Error>;
    /// Replaces a record durably.
    fn write(&self, record: &Record) -> Result<(), Error>;
    /// Removes an already restored or stale record.
    fn remove(&self, window: Window) -> Result<(), Error>;
    /// Lists saved records for startup recovery.
    fn records(&self) -> Result<Vec<Record>, Error>;
}

impl Record {
    pub(super) fn new(window: Window) -> Self {
        Self {
            window,
            placement: None,
            zoom: 0,
            display: None,
            app_view: None,
            app_view_minimized: false,
        }
    }

    pub(super) fn update(&self, store: &dyn Store) -> Result<(), Error> {
        if self.placement.is_none() && self.zoom == 0 {
            store.remove(self.window)
        } else {
            store.write(self)
        }
    }

    pub(super) fn clear_placement(&mut self, store: &dyn Store) -> Result<(), Error> {
        self.placement = None;
        self.display = None;
        self.app_view = None;
        self.app_view_minimized = false;
        self.update(store)
    }

    fn validate(&self) -> Result<(), Error> {
        let valid = |rect: kd_a11y::LogicalRect| {
            [rect.x, rect.y, rect.width, rect.height]
                .into_iter()
                .all(|value| value.is_finite() && value.abs() < f64::from(i32::MAX / 4))
                && rect.width > 0.0
                && rect.height > 0.0
        };
        if self.placement.is_some_and(|placement| {
            !valid(placement.bounds) || !placement.normal_bounds.is_none_or(valid)
        }) || self.zoom.unsigned_abs() > kd_session::runtime::WORKSPACE_ZOOM_LIMIT as u32
            || self
                .display
                .is_some_and(|display| !display.x.is_finite() || !display.y.is_finite())
        {
            return Err(Error::Invalid);
        }
        Ok(())
    }
}

/// Journal failures that may leave recovery pending.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// Storage or local transport error.
    #[error(transparent)]
    Io(#[from] io::Error),
    /// Invalid JSON encoding or decoding.
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    /// Invalid record identity, geometry or step count.
    #[error("invalid window placement record")]
    Invalid,
    /// The native desktop could not restore the record.
    #[error(transparent)]
    Desktop(#[from] kd_a11y::Error),
}

pub(super) fn failure(error: Error) -> Status {
    tracing::warn!(%error, "workspace placement journal operation failed");
    match error {
        Error::Desktop(kd_a11y::Error::PermissionDenied(_)) => Status::PermissionDenied,
        Error::Desktop(kd_a11y::Error::Unsupported(_)) => Status::Unsupported,
        _ => Status::SystemDenied,
    }
}

/// Filesystem journal rooted in a host-owned data directory.
pub struct Journal(PathBuf);

impl Journal {
    /// Uses the placement directory under the given host data root.
    pub fn new(data_dir: PathBuf) -> Self {
        Self(data_dir.join("workspace-placements"))
    }

    fn path(&self, window: Window) -> PathBuf {
        self.0.join(format!(
            "{:x}-{:x}-{:x}.json",
            window.owner.pid, window.owner.started, window.id.0
        ))
    }

    fn read(&self, path: &Path) -> Result<Record, Error> {
        let mut bytes = Vec::new();
        File::open(path)?.take(4097).read_to_end(&mut bytes)?;
        if bytes.len() > 4096 {
            return Err(Error::Invalid);
        }
        let record: Record = serde_json::from_slice(&bytes)?;
        record.validate()?;
        if self.path(record.window) != path {
            return Err(Error::Invalid);
        }
        Ok(record)
    }
}

impl Store for Journal {
    fn load(&self, window: Window) -> Result<Option<Record>, Error> {
        match self.read(&self.path(window)) {
            Ok(record) => Ok(Some(record)),
            Err(Error::Io(error)) if error.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(error) => Err(error),
        }
    }

    fn write(&self, record: &Record) -> Result<(), Error> {
        record.validate()?;
        fs::create_dir_all(&self.0)?;
        sync_directory(self.0.parent().expect("data directory"))?;
        let mut file = tempfile::NamedTempFile::new_in(&self.0)?;
        serde_json::to_writer(&mut file, record)?;
        file.flush()?;
        file.as_file().sync_all()?;
        persist(file, &self.path(record.window))?;
        sync_directory(&self.0)?;
        Ok(())
    }

    fn remove(&self, window: Window) -> Result<(), Error> {
        match fs::remove_file(self.path(window)) {
            Ok(()) => sync_directory(&self.0)?,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(error.into()),
        }
        Ok(())
    }

    fn records(&self) -> Result<Vec<Record>, Error> {
        let directory = match fs::read_dir(&self.0) {
            Ok(directory) => directory,
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
            Err(error) => return Err(error.into()),
        };
        Ok(directory
            .flatten()
            .map(|entry| entry.path())
            .filter(|path| path.extension().is_some_and(|ext| ext == "json"))
            .filter_map(|path| match self.read(&path) {
                Ok(record) => Some(record),
                Err(error) => {
                    tracing::warn!(%error, "could not read workspace window record");
                    None
                }
            })
            .collect())
    }
}

pub(super) fn restore_placement(
    store: &dyn Store,
    record: &mut Record,
    restore: impl FnOnce(Record, Placement) -> kd_a11y::Result<()>,
) -> Result<(), Error> {
    if let Some(placement) = record.placement {
        match restore(*record, placement) {
            Ok(()) => {}
            Err(kd_a11y::Error::WindowNotFound) => record.zoom = 0,
            Err(error) => return Err(error.into()),
        }
        return record.clear_placement(store);
    }
    record.update(store)
}

pub(super) fn recover(
    store: &dyn Store,
    restore: impl Fn(Record, Placement) -> kd_a11y::Result<()>,
    exists: impl Fn(Window) -> kd_a11y::Result<()>,
) -> Result<(), Error> {
    for mut record in store.records()? {
        // Zoom is restored on the next authorized selection of this window.
        let result = if matches!(exists(record.window), Err(kd_a11y::Error::WindowNotFound)) {
            store.remove(record.window).inspect(|()| {
                tracing::info!(
                    window_id = record.window.id.0,
                    pid = record.window.owner.pid,
                    "discarded stale workspace window record"
                );
            })
        } else {
            restore_placement(store, &mut record, &restore)
        };
        if let Err(error) = result {
            tracing::warn!(
                window_id = record.window.id.0, pid = record.window.owner.pid, %error,
                "workspace window restoration remains pending"
            );
        }
    }
    Ok(())
}

#[cfg(unix)]
fn persist(file: tempfile::NamedTempFile, destination: &Path) -> io::Result<()> {
    file.persist(destination).map_err(|error| error.error)?;
    Ok(())
}

#[cfg(windows)]
fn persist(file: tempfile::NamedTempFile, destination: &Path) -> io::Result<()> {
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Storage::FileSystem::{
        MOVEFILE_REPLACE_EXISTING, MOVEFILE_WRITE_THROUGH, MoveFileExW,
    };
    let temp = file.into_temp_path();
    let source: Vec<_> = temp.as_os_str().encode_wide().chain([0]).collect();
    let destination: Vec<_> = destination.as_os_str().encode_wide().chain([0]).collect();
    // SAFETY: Both paths are owned, null-terminated strings and remain live.
    if unsafe {
        MoveFileExW(
            source.as_ptr(),
            destination.as_ptr(),
            MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH,
        )
    } == 0
    {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

#[cfg(unix)]
fn sync_directory(path: &Path) -> io::Result<()> {
    File::open(path)?.sync_all()
}

#[cfg(windows)]
fn sync_directory(_: &Path) -> io::Result<()> {
    // The write-through rename orders the record before any native mutation.
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use kd_a11y::{
        LogicalRect, WindowId,
        workspace::{Process, WindowMode},
    };
    use std::cell::Cell;

    #[test]
    fn recovers_legacy_placement_and_keeps_live_zoom_for_reselection() {
        let dir = tempfile::tempdir().unwrap();
        let journal = Journal::new(dir.path().into());
        let mut prior = record(3);
        fs::create_dir_all(&journal.0).unwrap();
        fs::write(
            journal.path(prior.window),
            serde_json::to_vec(&serde_json::json!({
                "window": prior.window, "placement": prior.placement,
            }))
            .unwrap(),
        )
        .unwrap();
        assert_eq!(journal.load(prior.window).unwrap().unwrap().zoom, 0);
        prior.zoom = 2;
        journal.write(&prior).unwrap();
        recover(&journal, |_, _| Ok(()), |_| Ok(())).unwrap();
        let pending = journal.load(prior.window).unwrap().unwrap();
        assert!(pending.placement.is_none());
        assert_eq!(pending.zoom, 2);
        recover(
            &journal,
            |_, _| panic!("no placement"),
            |_| Err(kd_a11y::Error::WindowNotFound),
        )
        .unwrap();
        assert!(journal.load(prior.window).unwrap().is_none());
    }

    fn record(id: u64) -> Record {
        Record {
            window: Window {
                id: WindowId(id),
                owner: Process {
                    pid: 50,
                    started: 12345,
                },
            },
            placement: Some(Placement {
                bounds: LogicalRect {
                    x: -520.0,
                    y: 30.0,
                    width: 400.0,
                    height: 600.0,
                },
                normal_bounds: None,
                mode: WindowMode::Fullscreen,
            }),
            zoom: 0,
            display: None,
            app_view: None,
            app_view_minimized: false,
        }
    }

    #[test]
    fn startup_restores_existing_windows_and_drops_stale_records_only() {
        let dir = tempfile::tempdir().unwrap();
        let journal = Journal::new(dir.path().into());
        for id in 1..=3 {
            journal.write(&record(id)).unwrap();
        }
        drop(journal); // Equivalent to losing all in-memory state on exit.
        let journal = Journal::new(dir.path().into());
        let restored = Cell::new(0);
        recover(
            &journal,
            |entry, placement| {
                assert_eq!(placement.bounds, record(1).placement.unwrap().bounds);
                assert_eq!(placement.mode, WindowMode::Fullscreen);
                match entry.window.id.0 {
                    1 => {
                        restored.set(restored.get() + 1);
                        Ok(())
                    }
                    2 => Err(kd_a11y::Error::WindowNotFound),
                    _ => Err(kd_a11y::Error::PermissionDenied("test desktop")),
                }
            },
            |_| Ok(()),
        )
        .unwrap();
        assert_eq!(restored.get(), 1);
        assert!(!journal.path(record(1).window).exists());
        assert!(!journal.path(record(2).window).exists());
        assert!(journal.path(record(3).window).exists());
        let mut pending = journal.load(record(3).window).unwrap().unwrap();
        restore_placement(&journal, &mut pending, |_, _| Ok(())).unwrap();
        assert!(!journal.path(record(3).window).exists());
    }

    #[test]
    fn startup_recovers_matched_windows_after_the_virtual_display_is_gone() {
        let dir = tempfile::tempdir().unwrap();
        let mut saved = record(6);
        saved.placement.as_mut().unwrap().mode = WindowMode::Normal;
        saved.display = Some(OriginalDisplay {
            id: 2,
            x: -1440.0,
            y: 0.0,
        });
        Journal::new(dir.path().into()).write(&saved).unwrap();

        let journal = Journal::new(dir.path().into());
        let unavailable = || kd_a11y::Error::PermissionDenied("test desktop");
        recover(&journal, |_, _| Err(unavailable()), |_| Ok(())).unwrap();
        assert!(journal.load(saved.window).unwrap().is_some());

        let frame = Cell::new(None);
        recover(
            &journal,
            |entry, placement| {
                assert_eq!(entry.window, saved.window);
                let display = entry.display.unwrap();
                assert_eq!((display.id, display.x, display.y), (2, -1440.0, 0.0));
                frame.set(Some(placement.bounds));
                Ok(())
            },
            |_| Ok(()),
        )
        .unwrap();
        assert_eq!(
            frame.get(),
            saved.placement.map(|placement| placement.bounds)
        );
        assert!(journal.load(saved.window).unwrap().is_none());
    }

    #[test]
    fn replacement_persists_the_normal_frame_before_resizing_fullscreen() {
        let dir = tempfile::tempdir().unwrap();
        let journal = Journal::new(dir.path().into());
        let mut original = record(4);
        journal.write(&original).unwrap();
        let placement = original.placement.as_mut().unwrap();
        placement.normal_bounds = Some(LogicalRect {
            x: -100.0,
            ..placement.bounds
        });
        journal.write(&original).unwrap();
        let mut pending = journal.load(original.window).unwrap().unwrap();
        restore_placement(&journal, &mut pending, |entry, placement| {
            assert_eq!(entry.window, original.window);
            assert_eq!(
                placement.normal_bounds,
                original.placement.unwrap().normal_bounds
            );
            Ok(())
        })
        .unwrap();
        assert!(!journal.path(original.window).exists());
    }
}
