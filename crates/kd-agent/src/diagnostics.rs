#[cfg(any(windows, test))]
use std::sync::{Arc, Mutex, mpsc::SyncSender};
use std::{
    fs::{self, File, OpenOptions},
    io::{self, Write},
    path::{Path, PathBuf},
};
use tracing_subscriber::EnvFilter;

#[cfg(windows)]
pub(crate) const LOG_LIMIT: u64 = 8 * 1024 * 1024;
#[cfg(any(windows, test))]
pub(crate) const HELPER_LOG: &str = "desktop-helper.log";

pub(crate) fn filter(directives: &str) -> EnvFilter {
    // A target-specific directive should not suppress the service's lifecycle logs.
    EnvFilter::builder().parse_lossy(format!("info,{directives}"))
}

pub(crate) struct LogFile {
    path: PathBuf,
    previous: PathBuf,
    file: Option<File>,
    length: u64,
    limit: u64,
}

impl LogFile {
    pub(crate) fn open(path: &Path, limit: u64) -> io::Result<Self> {
        let file = Self::append(path)?;
        let length = file.metadata()?.len();
        Ok(Self {
            path: path.into(),
            previous: path.with_extension("log.1"),
            file: Some(file),
            length,
            limit,
        })
    }

    fn append(path: &Path) -> io::Result<File> {
        OpenOptions::new().create(true).append(true).open(path)
    }

    fn rotate(&mut self) -> io::Result<()> {
        drop(self.file.take());
        match fs::remove_file(&self.previous) {
            Ok(()) => {}
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(error),
        }
        fs::rename(&self.path, &self.previous)?;
        self.length = 0;
        Ok(())
    }
}

impl Write for LogFile {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        let length = bytes.len() as u64;
        if length > self.limit {
            return Ok(bytes.len());
        }
        if self.length + length > self.limit {
            self.rotate()?;
        }
        if self.file.is_none() {
            self.file = Some(Self::append(&self.path)?);
        }
        let written = self.file.as_mut().expect("open log file").write(bytes)?;
        self.length += written as u64;
        Ok(written)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.file.as_mut().map_or(Ok(()), File::flush)
    }
}

#[cfg(windows)]
pub(crate) fn init_file(directory: &Path) -> anyhow::Result<()> {
    let writer = LogFile::open(&directory.join("agent.log"), LOG_LIMIT)?;
    let subscriber = tracing_subscriber::fmt()
        .with_ansi(false)
        .with_env_filter(filter(&std::env::var("RUST_LOG").unwrap_or_default()))
        .with_writer(Mutex::new(writer))
        .finish();
    tracing::subscriber::set_global_default(subscriber)?;
    Ok(())
}

#[cfg(any(windows, test))]
#[derive(Clone)]
struct HelperLog {
    file: Option<Arc<Mutex<LogFile>>>,
    pipe: SyncSender<String>,
}

#[cfg(any(windows, test))]
impl Write for HelperLog {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        if let Some(file) = &self.file
            && let Err(error) = file
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .write_all(bytes)
        {
            let _ = self
                .pipe
                .try_send(format!("could not write desktop helper log: {error}"));
        }
        let prefix = &bytes[..bytes.len().min(4096)];
        let _ = self
            .pipe
            .try_send(String::from_utf8_lossy(prefix).into_owned());
        Ok(bytes.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

#[cfg(windows)]
pub(crate) fn init_helper(
    directory: Option<&Path>,
) -> anyhow::Result<std::sync::mpsc::Receiver<String>> {
    let file = directory.map(|dir| LogFile::open(&dir.join(HELPER_LOG), LOG_LIMIT));
    let (file, error) = match file {
        Some(Ok(file)) => (Some(Arc::new(Mutex::new(file))), None),
        Some(Err(error)) => (None, Some(error)),
        None => (None, None),
    };

    let (pipe, receiver) = std::sync::mpsc::sync_channel(crate::protocol::MAX_HELPER_DIAGNOSTICS);
    let writer = HelperLog { file, pipe };
    let subscriber = tracing_subscriber::fmt()
        .with_ansi(false)
        .with_env_filter(filter(&std::env::var("RUST_LOG").unwrap_or_default()))
        .with_writer(move || writer.clone())
        .finish();
    tracing::subscriber::set_global_default(subscriber)?;
    let previous = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |panic| {
        let thread = std::thread::current();
        tracing::error!(thread = thread.name().unwrap_or("unnamed"), %panic, "desktop helper panicked");
        previous(panic);
    }));
    if let Some(error) = error {
        tracing::warn!(%error, "could not open desktop helper log");
    }
    tracing::info!(pid = std::process::id(), "desktop helper starting");
    Ok(receiver)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn service_lifecycle_is_logged_with_empty_or_target_only_directives() {
        let directory = tempfile::tempdir().unwrap();
        for directives in ["", "example=debug"] {
            let path = directory.path().join("agent.log");
            File::create(&path).unwrap();
            let previous = tracing_subscriber::EnvFilter::try_new(directives).unwrap();
            let subscriber = tracing_subscriber::fmt()
                .with_env_filter(previous)
                .with_writer(Mutex::new(LogFile::open(&path, 1024).unwrap()))
                .finish();
            tracing::subscriber::with_default(subscriber, || tracing::info!("service running"));
            assert_eq!(fs::metadata(&path).unwrap().len(), 0);
            let subscriber = tracing_subscriber::fmt()
                .with_env_filter(filter(directives))
                .with_writer(Mutex::new(LogFile::open(&path, 1024).unwrap()))
                .finish();
            tracing::subscriber::with_default(subscriber, || tracing::info!("service running"));
            assert!(
                fs::read_to_string(path)
                    .unwrap()
                    .contains("service running")
            );
        }
    }

    #[test]
    fn rotating_log_retains_one_previous_file() {
        let directory = tempfile::tempdir().unwrap();
        let active = directory.path().join("agent.log");
        let previous = directory.path().join("agent.log.1");
        let mut file = LogFile::open(&active, 12).unwrap();
        file.write_all(b"first entry\n").unwrap();
        file.write_all(b"second\n").unwrap();
        assert_eq!(fs::read(&previous).unwrap(), b"first entry\n");
        file.write_all(b"third entry\n").unwrap();
        assert_eq!(fs::read(&previous).unwrap(), b"second\n");
        assert_eq!(fs::read(&active).unwrap(), b"third entry\n");
    }

    #[test]
    fn helper_log_keeps_writing_when_the_diagnostic_pipe_queue_is_full() {
        let directory = tempfile::tempdir().unwrap();
        let active = directory.path().join(HELPER_LOG);
        let (pipe, receiver) = std::sync::mpsc::sync_channel(1);
        let mut writer = HelperLog {
            file: Some(Arc::new(Mutex::new(LogFile::open(&active, 20).unwrap()))),
            pipe,
        };
        writer.write_all(b"helper starting\n").unwrap();
        writer.write_all(b"helper panicked\n").unwrap();

        assert_eq!(receiver.try_recv().unwrap(), "helper starting\n");
        assert!(receiver.try_recv().is_err());
        assert_eq!(fs::read(&active).unwrap(), b"helper panicked\n");
        assert_eq!(
            fs::read(active.with_extension("log.1")).unwrap(),
            b"helper starting\n"
        );
    }
}
