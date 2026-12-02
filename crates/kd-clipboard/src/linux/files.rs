use crate::{Error, FileContentProvider, FileDescriptor, FileProgress, Result};
use std::{
    ffi::OsString,
    fs::{self, File},
    io::{self, Read, Write},
    os::unix::{
        ffi::{OsStrExt, OsStringExt},
        fs::PermissionsExt,
    },
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    time::{Duration, UNIX_EPOCH},
};

pub(super) struct Deferred {
    pub entries: Vec<FileDescriptor>,
    pub provider: Arc<dyn FileContentProvider>,
    cache: Mutex<Option<std::result::Result<tempfile::TempDir, String>>>,
}

impl Deferred {
    pub fn new(entries: Vec<FileDescriptor>, provider: Arc<dyn FileContentProvider>) -> Self {
        Self {
            entries,
            provider,
            cache: Mutex::new(None),
        }
    }

    pub fn uris(&self) -> Result<Vec<u8>> {
        let mut cache = self
            .cache
            .lock()
            .map_err(|_| Error::Platform("file cache poisoned".into()))?;
        if cache.is_none() {
            let result = (|| {
                let directory = tempfile::Builder::new()
                    .prefix("clipboard-files-")
                    .permissions(fs::Permissions::from_mode(0o700))
                    .tempdir()?;
                materialize(&self.entries, self.provider.as_ref(), directory.path())?;
                Ok(directory)
            })();
            *cache = Some(result.map_err(|error: Error| error.to_string()));
        }
        let directory = match cache.as_ref() {
            Some(Ok(directory)) => directory,
            Some(Err(error)) => return Err(Error::Platform(error.clone())),
            None => return Err(Error::Platform("file cache unavailable".into())),
        };
        let mut result = String::new();
        for root in self
            .entries
            .iter()
            .filter(|entry| !entry.path.contains('/'))
        {
            result.push_str(&file_uri(&directory.path().join(&root.path)));
            result.push_str("\r\n");
        }
        Ok(result.into_bytes())
    }
}

fn set_modified(file: &File, milliseconds: u64) -> io::Result<()> {
    let time = UNIX_EPOCH
        .checked_add(Duration::from_millis(milliseconds))
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "file time out of range"))?;
    file.set_modified(time)
}

fn materialize(
    entries: &[FileDescriptor],
    provider: &dyn FileContentProvider,
    destination: &Path,
) -> Result<()> {
    for (index, entry) in entries.iter().enumerate() {
        let result = (|| -> io::Result<()> {
            let target = destination.join(&entry.path);
            if entry.is_directory {
                fs::create_dir_all(target)?;
                return Ok(());
            }
            if let Some(parent) = target.parent() {
                fs::create_dir_all(parent)?;
            }
            let mut source = provider.open(index)?;
            let mut output = File::options().write(true).create_new(true).open(&target)?;
            let mut total = 0u64;
            let mut buffer = [0; 64 * 1024];
            loop {
                let count = match source.read(&mut buffer) {
                    Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                    result => result?,
                };
                if count == 0 {
                    break;
                }
                total = total
                    .checked_add(count as u64)
                    .filter(|total| *total <= entry.size)
                    .ok_or_else(|| {
                        io::Error::new(
                            io::ErrorKind::InvalidData,
                            "provider exceeded declared file size",
                        )
                    })?;
                output.write_all(&buffer[..count])?;
                provider.progress(FileProgress::Advanced {
                    index,
                    bytes: total,
                    total: entry.size,
                });
            }
            if total != entry.size {
                return Err(io::Error::new(
                    io::ErrorKind::UnexpectedEof,
                    "provider returned a truncated file",
                ));
            }
            if let Some(time) = entry.modified_unix_ms {
                set_modified(&output, time)?;
            }
            Ok(())
        })();
        if let Err(error) = result {
            provider.progress(FileProgress::Failed {
                index,
                message: error.to_string(),
            });
            tracing::warn!(index, %error, "clipboard file transfer failed");
            return Err(error.into());
        }
    }
    for (index, entry) in entries.iter().enumerate().rev() {
        if entry.is_directory
            && let Some(time) = entry.modified_unix_ms
        {
            let result = File::open(destination.join(&entry.path))
                .and_then(|file| set_modified(&file, time));
            if let Err(error) = result {
                provider.progress(FileProgress::Failed {
                    index,
                    message: error.to_string(),
                });
                return Err(error.into());
            }
        }
    }
    Ok(())
}

fn file_uri(path: &Path) -> String {
    use std::fmt::Write;
    let mut uri = String::from("file://");
    for byte in path.as_os_str().as_bytes() {
        if byte.is_ascii_alphanumeric() || b"/-._~".contains(byte) {
            uri.push(char::from(*byte));
        } else {
            write!(uri, "%{byte:02X}").expect("writing to a String cannot fail");
        }
    }
    uri
}

pub(super) fn paths(bytes: &[u8], gnome: bool) -> Result<Vec<PathBuf>> {
    let text =
        std::str::from_utf8(bytes).map_err(|_| Error::Invalid("invalid file URI list".into()))?;
    let mut lines = text.lines();
    if gnome && !matches!(lines.next(), Some("copy" | "cut")) {
        return Err(Error::Invalid("invalid copied-files operation".into()));
    }
    let mut result = Vec::new();
    for line in lines.filter(|line| !line.is_empty() && !line.starts_with('#')) {
        let path = line
            .strip_prefix("file://")
            .ok_or_else(|| Error::Invalid("clipboard URI must be a local file".into()))?;
        let path = if let Some(path) = path.strip_prefix("localhost/") {
            format!("/{path}")
        } else {
            path.to_owned()
        };
        if !path.starts_with('/') || path.contains(['?', '#']) {
            return Err(Error::Invalid(
                "clipboard URI must be an absolute local file".into(),
            ));
        }
        let mut decoded = Vec::new();
        let input = path.as_bytes();
        let mut index = 0;
        while index < input.len() {
            if input[index] == b'%' {
                let digits = input
                    .get(index + 1..index + 3)
                    .ok_or_else(|| Error::Invalid("truncated URI escape".into()))?;
                let hi = char::from(digits[0])
                    .to_digit(16)
                    .ok_or_else(|| Error::Invalid("invalid URI escape".into()))?;
                let lo = char::from(digits[1])
                    .to_digit(16)
                    .ok_or_else(|| Error::Invalid("invalid URI escape".into()))?;
                decoded.push((hi * 16 + lo) as u8);
                index += 3;
            } else {
                decoded.push(input[index]);
                index += 1;
            }
        }
        if decoded.contains(&0) {
            return Err(Error::Invalid("NUL in file URI".into()));
        }
        result.push(PathBuf::from(OsString::from_vec(decoded)));
        if result.len() > 100_000 {
            return Err(Error::Invalid("too many clipboard files".into()));
        }
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    struct Short(AtomicUsize);
    impl FileContentProvider for Short {
        fn open(&self, _: usize) -> io::Result<Box<dyn Read + Send>> {
            self.0.fetch_add(1, Ordering::SeqCst);
            Ok(Box::new(io::Cursor::new(b"short")))
        }
    }
    #[test]
    fn local_uri_encoding_and_boundary_validation() {
        let path = PathBuf::from("/tmp/中文 space#%.txt");
        let uri = file_uri(&path);
        assert_eq!(paths(uri.as_bytes(), false).unwrap(), [path]);
        assert_eq!(
            paths(b"copy\nfile://localhost/tmp/a\n", true).unwrap(),
            [PathBuf::from("/tmp/a")]
        );
        for invalid in [
            "https://example.com/file",
            "file://example.com/tmp/a",
            "file:///tmp/%",
            "file:///tmp/%00",
            "file:///tmp/%GG",
            "file:///tmp/a?b",
        ] {
            assert!(paths(invalid.as_bytes(), false).is_err());
        }
    }
    #[test]
    fn failure_is_cached_without_exposing_partial_files() {
        let provider = Arc::new(Short(AtomicUsize::new(0)));
        let deferred = Deferred::new(
            vec![FileDescriptor {
                path: "file.txt".into(),
                size: 10,
                is_directory: false,
                modified_unix_ms: None,
            }],
            provider.clone(),
        );
        assert_eq!(provider.0.load(Ordering::SeqCst), 0);
        assert!(deferred.uris().is_err());
        assert!(deferred.uris().is_err());
        assert_eq!(provider.0.load(Ordering::SeqCst), 1);
    }
}
