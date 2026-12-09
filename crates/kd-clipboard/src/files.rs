#[cfg(any(target_os = "macos", target_os = "windows", test))]
use crate::FileProgress;
use crate::{Error, FileContentProvider, FileDescriptor, Result};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs::{self, File},
    io::{self, Read},
    path::PathBuf,
    time::UNIX_EPOCH,
};
#[cfg(any(target_os = "macos", target_os = "windows"))]
use std::{io::Write, path::Path, sync::Arc};
use unicode_normalization::UnicodeNormalization;

pub(crate) fn validate(descriptors: &[FileDescriptor]) -> Result<()> {
    if descriptors.is_empty() || descriptors.len() > 100_000 {
        return Err(Error::Invalid(
            "file list must contain 1..=100000 entries".into(),
        ));
    }
    let mut paths = BTreeMap::new();
    for entry in descriptors {
        let path = &entry.path;
        if path.encode_utf16().count() >= 260
            || path.split('/').any(|part| {
                let stem = part.split('.').next().unwrap_or("").to_ascii_uppercase();
                part.is_empty()
                    || part == "."
                    || part == ".."
                    || part.ends_with([' ', '.'])
                    || part
                        .chars()
                        .any(|c| c.is_control() || "\\:*?\"<>|".contains(c))
                    || matches!(stem.as_str(), "CON" | "PRN" | "AUX" | "NUL")
                    || (stem.len() == 4
                        && (stem.starts_with("COM") || stem.starts_with("LPT"))
                        && matches!(stem.as_bytes()[3], b'1'..=b'9'))
            })
            || (entry.is_directory && entry.size != 0)
        {
            return Err(Error::Invalid(format!(
                "invalid portable file path or size: {path:?}"
            )));
        }
        if paths
            .insert(
                path.nfc().flat_map(char::to_lowercase).collect::<String>(),
                entry.is_directory,
            )
            .is_some()
        {
            return Err(Error::Invalid("duplicate file paths".into()));
        }
    }
    let directories: BTreeSet<&str> = descriptors
        .iter()
        .filter(|entry| entry.is_directory)
        .map(|entry| entry.path.as_str())
        .collect();
    for entry in descriptors {
        let mut parent = entry.path.as_str();
        while let Some((prefix, _)) = parent.rsplit_once('/') {
            if !directories.contains(prefix) {
                return Err(Error::Invalid(
                    "file parents must match explicit directory entries exactly".into(),
                ));
            }
            parent = prefix;
        }
    }
    Ok(())
}

/// Local file selection with a stable descriptor-to-path mapping.
/// Symlinks and non-regular files are rejected rather than followed.
pub struct LocalFiles {
    descriptors: Vec<FileDescriptor>,
    paths: Vec<PathBuf>,
}

impl LocalFiles {
    /// Recursively snapshots selected roots in deterministic path order.
    pub fn from_paths(paths: impl IntoIterator<Item = PathBuf>) -> Result<Self> {
        let mut result = Self {
            descriptors: Vec::new(),
            paths: Vec::new(),
        };
        for path in paths {
            let name = path
                .file_name()
                .and_then(|s| s.to_str())
                .ok_or_else(|| Error::Invalid("file name must be UTF-8".into()))?
                .to_owned();
            result.collect(path, name, false, 100_000)?;
        }
        validate(&result.descriptors)?;
        Ok(result)
    }

    /// Snapshots a drop with portable names and unique names within each directory.
    pub fn from_drag_paths(paths: Vec<PathBuf>, max_entries: usize) -> Result<Self> {
        let mut result = Self {
            descriptors: Vec::new(),
            paths: Vec::new(),
        };
        let mut names = BTreeSet::new();
        for path in paths {
            let leaf = path
                .file_name()
                .and_then(|name| name.to_str())
                .ok_or_else(|| Error::Invalid("file name must be UTF-8".into()))?;
            let name = unique_drag_name(leaf, &mut names);
            result.collect(path, name, true, max_entries)?;
        }
        validate(&result.descriptors)?;
        Ok(result)
    }

    fn collect(
        &mut self,
        path: PathBuf,
        name: String,
        rename: bool,
        max_entries: usize,
    ) -> Result<()> {
        if name.encode_utf16().count() >= 260 {
            return Err(Error::Invalid("file path is too long".into()));
        }
        let meta = fs::symlink_metadata(&path)?;
        if !meta.is_dir() && !meta.is_file() {
            return Err(Error::Invalid(
                "only regular files and directories can be copied".into(),
            ));
        }
        self.descriptors.push(FileDescriptor {
            path: name.clone(),
            size: if meta.is_dir() { 0 } else { meta.len() },
            modified_unix_ms: meta
                .modified()
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .and_then(|d| u64::try_from(d.as_millis()).ok()),
            is_directory: meta.is_dir(),
        });
        self.paths.push(path.clone());
        if self.paths.len() > max_entries {
            return Err(Error::Invalid("too many files".into()));
        }
        if meta.is_dir() {
            let children = fs::read_dir(path)?
                .take(max_entries.saturating_sub(self.paths.len()) + 1)
                .map(|e| e.map(|e| e.path()))
                .collect::<io::Result<Vec<_>>>()?;
            let mut children = children;
            children.sort();
            let mut names = BTreeSet::new();
            for child in children {
                let leaf = child
                    .file_name()
                    .and_then(|s| s.to_str())
                    .ok_or_else(|| Error::Invalid("file name must be UTF-8".into()))?;
                let leaf = if rename {
                    unique_drag_name(leaf, &mut names)
                } else {
                    leaf.to_owned()
                };
                let relative = format!("{name}/{leaf}");
                self.collect(child, relative, rename, max_entries)?;
            }
        }
        Ok(())
    }

    /// Entries in the exact order used by `FileContentProvider::open`.
    pub fn descriptors(&self) -> &[FileDescriptor] {
        &self.descriptors
    }
}

fn unique_drag_name(leaf: &str, names: &mut BTreeSet<String>) -> String {
    let cleaned: String = leaf
        .chars()
        .map(|c| {
            if c.is_control() || "\\:*?\"<>|".contains(c) {
                '_'
            } else {
                c
            }
        })
        .collect();
    let mut name = cleaned.trim_end_matches([' ', '.']).to_owned();
    if name.is_empty()
        || validate(&[FileDescriptor {
            path: name.clone(),
            size: 0,
            modified_unix_ms: None,
            is_directory: false,
        }])
        .is_err()
    {
        name.insert(0, '_');
    }
    let key = |name: &str| name.nfc().flat_map(char::to_lowercase).collect::<String>();
    if names.insert(key(&name)) {
        return name;
    }
    let (stem, suffix) = name
        .rfind('.')
        .filter(|&index| index > 0)
        .map_or((name.as_str(), ""), |index| name.split_at(index));
    for index in 2.. {
        let alternative = format!("{stem} ({index}){suffix}");
        if names.insert(key(&alternative)) {
            return alternative;
        }
    }
    unreachable!("the file selection is bounded")
}

impl FileContentProvider for LocalFiles {
    fn open(&self, index: usize) -> io::Result<Box<dyn Read + Send>> {
        let path = self.paths.get(index).ok_or_else(|| {
            io::Error::new(io::ErrorKind::InvalidInput, "file index out of range")
        })?;
        if !fs::symlink_metadata(path)?.is_file() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "source is no longer a regular file",
            ));
        }
        Ok(Box::new(File::open(path)?))
    }
}

#[cfg(any(target_os = "macos", target_os = "windows", test))]
pub(crate) fn report_error(provider: &dyn FileContentProvider, index: usize, error: &io::Error) {
    provider.progress(FileProgress::Failed {
        index,
        message: error.to_string(),
    });
    tracing::warn!(index, %error, "clipboard file transfer failed");
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
fn set_modified(file: &File, milliseconds: u64) -> io::Result<()> {
    let time = UNIX_EPOCH
        .checked_add(std::time::Duration::from_millis(milliseconds))
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "file time out of range"))?;
    file.set_modified(time)
}

/// Writes a validated selection into a new, private directory owned by the caller.
#[cfg(any(target_os = "macos", target_os = "windows"))]
pub fn materialize(
    descriptors: &[FileDescriptor],
    provider: &Arc<dyn FileContentProvider>,
    destination: &Path,
) -> Result<()> {
    validate(descriptors)?;
    // The caller owns a new private directory. Nothing here is exposed until the
    // whole tree is complete; partial transfers are removed with that directory.
    for (index, entry) in descriptors.iter().enumerate() {
        let target = destination.join(&entry.path);
        if entry.is_directory {
            fs::create_dir_all(target)?;
            continue;
        }
        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent)?;
        }
        let transfer = || -> io::Result<()> {
            let mut reader = provider.open(index)?;
            let mut output = File::options().write(true).create_new(true).open(&target)?;
            let mut total = 0;
            let mut buffer = [0; 64 * 1024];
            loop {
                let count = match reader.read(&mut buffer) {
                    Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                    result => result?,
                };
                if count == 0 {
                    break;
                }
                total += count as u64;
                if total > entry.size {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidData,
                        "provider exceeded declared file size",
                    ));
                }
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
            if let Some(ms) = entry.modified_unix_ms {
                set_modified(&output, ms)?;
            }
            Ok(())
        };
        if let Err(error) = transfer() {
            report_error(provider.as_ref(), index, &error);
            return Err(error.into());
        }
    }
    // Creating children changes their parent's modification time, so restore
    // directory times after the complete tree has been written.
    for (index, entry) in descriptors.iter().enumerate() {
        if entry.is_directory
            && let Some(ms) = entry.modified_unix_ms
        {
            let result =
                File::open(destination.join(&entry.path)).and_then(|file| set_modified(&file, ms));
            if let Err(error) = result {
                report_error(provider.as_ref(), index, &error);
                return Err(error.into());
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn drag_names_clean_invalid_characters_and_number_portable_collisions() {
        let mut names = BTreeSet::new();
        for (original, expected) in [
            (r"quarter\sales:report?.txt", "quarter_sales_report_.txt"),
            ("quarter_sales_report_.TXT", "quarter_sales_report_ (2).TXT"),
            ("quarter_sales_report_.txt", "quarter_sales_report_ (3).txt"),
            ("notes\n\u{7f}.txt", "notes__.txt"),
            ("..", "_"),
            ("CON.txt", "_CON.txt"),
            ("café.png", "café.png"),
            ("cafe\u{301}.png", "cafe\u{301} (2).png"),
        ] {
            assert_eq!(unique_drag_name(original, &mut names), expected);
        }
    }

    #[test]
    fn drag_directory_keeps_empty_subdirectories_and_rejects_an_overlong_nested_path() {
        let root = tempfile::tempdir().unwrap();
        let input = root.path().join("documents");
        fs::create_dir_all(input.join("empty")).unwrap();
        fs::write(input.join("notes.txt"), b"hello").unwrap();
        let files = LocalFiles::from_drag_paths(vec![input.clone()], 3).unwrap();
        assert_eq!(
            files
                .descriptors()
                .iter()
                .map(|entry| (entry.path.as_str(), entry.is_directory, entry.size))
                .collect::<Vec<_>>(),
            [
                ("documents", true, 0),
                ("documents/empty", true, 0),
                ("documents/notes.txt", false, 5),
            ]
        );
        let too_long = input.join("a".repeat(251));
        fs::write(too_long, []).unwrap();
        assert!(
            matches!(LocalFiles::from_drag_paths(vec![input], 4), Err(Error::Invalid(message)) if message == "file path is too long")
        );
    }
    #[cfg(target_os = "macos")]
    #[test]
    fn materialization_preserves_names_bytes_and_modification_times() {
        let source = tempfile::tempdir().unwrap();
        fs::create_dir(source.path().join("目录")).unwrap();
        let source_file = source.path().join("目录/文件.txt");
        fs::write(&source_file, b"file bytes").unwrap();
        set_modified(&File::open(&source_file).unwrap(), 1_700_000_000_000).unwrap();
        set_modified(
            &File::open(source.path().join("目录")).unwrap(),
            1_600_000_000_000,
        )
        .unwrap();
        let local = LocalFiles::from_paths([source.path().join("目录")]).unwrap();
        let entries = local.descriptors().to_vec();
        let provider: Arc<dyn FileContentProvider> = Arc::new(local);
        let target = tempfile::tempdir().unwrap();
        materialize(&entries, &provider, target.path()).unwrap();
        assert_eq!(
            fs::read(target.path().join("目录/文件.txt")).unwrap(),
            b"file bytes"
        );
        for entry in entries {
            let metadata = fs::metadata(target.path().join(entry.path)).unwrap();
            assert_eq!(
                metadata
                    .modified()
                    .unwrap()
                    .duration_since(UNIX_EPOCH)
                    .unwrap()
                    .as_millis(),
                u128::from(entry.modified_unix_ms.unwrap())
            );
        }
    }
    #[test]
    fn descriptors_round_trip_and_paths_are_portable() {
        let dir = tempfile::tempdir().unwrap();
        fs::create_dir(dir.path().join("子目录")).unwrap();
        fs::write(dir.path().join("子目录/数据.txt"), b"hello").unwrap();
        let files = LocalFiles::from_paths([dir.path().join("子目录")]).unwrap();
        let encoded = serde_json::to_vec(files.descriptors()).unwrap();
        let decoded: Vec<FileDescriptor> = serde_json::from_slice(&encoded).unwrap();
        assert_eq!(decoded, files.descriptors());
        let mut content = String::new();
        files.open(1).unwrap().read_to_string(&mut content).unwrap();
        assert_eq!(content, "hello");
        for path in [
            "../escape",
            "/absolute",
            "a\\b",
            "CON.txt",
            "a:b",
            "a/../b",
            "file.",
            "",
        ] {
            assert!(
                validate(&[FileDescriptor {
                    path: path.into(),
                    size: 0,
                    modified_unix_ms: None,
                    is_directory: false
                }])
                .is_err(),
                "{path}"
            );
        }
    }
    #[test]
    fn rejects_collisions_and_file_parents() {
        let entry = |path: &str| FileDescriptor {
            path: path.into(),
            size: 0,
            modified_unix_ms: None,
            is_directory: false,
        };
        assert!(validate(&[entry("a"), entry("A")]).is_err());
        assert!(validate(&[entry("a"), entry("a/b")]).is_err());
        assert!(validate(&[entry("a/b")]).is_err());
        assert!(validate(&[entry("é.txt"), entry("e\u{301}.txt")]).is_err());
        let directory = FileDescriptor {
            is_directory: true,
            ..entry("A")
        };
        assert!(validate(&[directory, entry("a/b")]).is_err());
    }
}
