use std::{
    fs::{self, File, OpenOptions},
    io::{self, Write},
    path::{Path, PathBuf},
};
use tracing_subscriber::EnvFilter;

#[cfg(windows)]
pub(crate) const LOG_LIMIT: u64 = 8 * 1024 * 1024;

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
    use std::sync::Mutex;
    let writer = LogFile::open(&directory.join("agent.log"), LOG_LIMIT)?;
    let subscriber = tracing_subscriber::fmt()
        .with_ansi(false)
        .with_env_filter(filter(&std::env::var("RUST_LOG").unwrap_or_default()))
        .with_writer(Mutex::new(writer))
        .finish();
    tracing::subscriber::set_global_default(subscriber)?;
    Ok(())
}

#[cfg(windows)]
pub(crate) fn init_helper() -> anyhow::Result<std::sync::mpsc::Receiver<String>> {
    use std::sync::mpsc::{SyncSender, sync_channel};
    struct PipeLog(SyncSender<String>);
    impl Write for PipeLog {
        fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
            let prefix = &bytes[..bytes.len().min(4096)];
            let _ = self
                .0
                .try_send(String::from_utf8_lossy(prefix).into_owned());
            Ok(bytes.len())
        }

        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    let (sender, receiver) = sync_channel(crate::protocol::MAX_HELPER_DIAGNOSTICS);
    let subscriber = tracing_subscriber::fmt()
        .with_ansi(false)
        .with_env_filter(filter(&std::env::var("RUST_LOG").unwrap_or_default()))
        .with_writer(move || PipeLog(sender.clone()))
        .finish();
    tracing::subscriber::set_global_default(subscriber)?;
    Ok(receiver)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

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
}
