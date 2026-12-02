use std::{
    collections::BTreeMap,
    fs::File,
    io::{Read, Seek, SeekFrom, Write},
    path::{Path, PathBuf},
    sync::Arc,
    time::UNIX_EPOCH,
};

use cap_fs_ext::{DirExt, FollowSymlinks, OpenOptionsFollowExt};
use cap_std::{ambient_authority, fs::Dir};
use kd_proto::v1::{ConflictPolicy, FileEntry, FileErrorCode, FileKind};

use crate::{CHUNK_SIZE, Error, Result, error::reject};

/// Normalizes protocol paths before they reach an operating-system API.
pub(crate) fn normalize(path: &str) -> Result<String> {
    if path.len() > 4096
        || path.starts_with('/')
        || path.contains('\\')
        || path.chars().any(char::is_control)
    {
        return reject(FileErrorCode::InvalidPath);
    }
    let mut parts = Vec::new();
    for part in path.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                if parts.pop().is_none() {
                    return reject(FileErrorCode::InvalidPath);
                }
            }
            _ => {
                if part.contains(':') || part.len() > 255 {
                    return reject(FileErrorCode::InvalidPath);
                }
                #[cfg(windows)]
                {
                    let base = part.split('.').next().unwrap_or("").to_ascii_uppercase();
                    if part.ends_with([' ', '.'])
                        || part.contains(['<', '>', '"', '|', '?', '*'])
                        || matches!(base.as_str(), "CON" | "PRN" | "AUX" | "NUL")
                        || ((base.starts_with("COM") || base.starts_with("LPT"))
                            && base.len() == 4
                            && matches!(base.as_bytes()[3], b'1'..=b'9'))
                    {
                        return reject(FileErrorCode::InvalidPath);
                    }
                }
                parts.push(part);
            }
        }
    }
    Ok(parts.join("/"))
}

pub(crate) fn join(parent: &str, child: &str) -> String {
    if parent.is_empty() {
        child.to_owned()
    } else {
        format!("{parent}/{child}")
    }
}

pub(crate) fn basename(path: &str) -> Result<&str> {
    path.rsplit('/')
        .next()
        .filter(|s| !s.is_empty())
        .ok_or(Error::Rejected(FileErrorCode::InvalidPath))
}

pub(crate) struct SafeFs {
    roots: BTreeMap<String, Arc<Dir>>,
    restricted: bool,
}

impl SafeFs {
    pub(crate) fn new(root: Option<&Path>) -> Result<Self> {
        let mut roots = BTreeMap::new();
        if let Some(root) = root {
            roots.insert(
                String::new(),
                Arc::new(Dir::open_ambient_dir(root, ambient_authority())?),
            );
        } else {
            #[cfg(unix)]
            roots.insert(
                "root".into(),
                Arc::new(Dir::open_ambient_dir("/", ambient_authority())?),
            );
            #[cfg(windows)]
            for letter in b'A'..=b'Z' {
                let name = char::from(letter).to_string();
                let path = format!("{name}:/");
                if let Ok(dir) = Dir::open_ambient_dir(path, ambient_authority()) {
                    roots.insert(name, Arc::new(dir));
                }
            }
            let home = std::env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" });
            if let Some(home) = home
                && let Ok(dir) = Dir::open_ambient_dir(PathBuf::from(home), ambient_authority())
            {
                roots.insert("home".into(), Arc::new(dir));
            }
        }
        Ok(Self {
            roots,
            restricted: root.is_some(),
        })
    }

    pub(crate) fn virtual_listing(&self, path: &str) -> Option<Vec<FileEntry>> {
        if self.restricted || !path.is_empty() {
            return None;
        }
        Some(
            self.roots
                .keys()
                .map(|key| FileEntry {
                    name: match key.as_str() {
                        "root" => "/".into(),
                        "home" => "Home".into(),
                        _ => format!("{key}:"),
                    },
                    relative_path: key.clone(),
                    kind: FileKind::Directory as i32,
                    ..Default::default()
                })
                .collect(),
        )
    }

    fn base(&self, path: &str) -> Result<(Arc<Dir>, String)> {
        let path = normalize(path)?;
        if self.restricted {
            Ok((self.roots[""].clone(), path))
        } else {
            let (key, rest) = path.split_once('/').unwrap_or((&path, ""));
            let dir = self
                .roots
                .get(key)
                .ok_or(Error::Rejected(FileErrorCode::InvalidPath))?;
            Ok((dir.clone(), rest.to_owned()))
        }
    }

    pub(crate) fn directory(&self, path: &str) -> Result<Arc<Dir>> {
        let (mut dir, rest) = self.base(path)?;
        for component in rest.split('/').filter(|s| !s.is_empty()) {
            dir = Arc::new(dir.open_dir_nofollow(component)?);
        }
        Ok(dir)
    }

    pub(crate) fn parent(&self, path: &str) -> Result<(Arc<Dir>, String)> {
        let path = normalize(path)?;
        let (parent, name) = path.rsplit_once('/').unwrap_or(("", &path));
        if name.is_empty() || (!self.restricted && parent.is_empty()) {
            return reject(FileErrorCode::InvalidPath);
        }
        Ok((self.directory(parent)?, name.to_owned()))
    }

    pub(crate) fn stat(&self, path: &str) -> Result<FileEntry> {
        let path = normalize(path)?;
        if path.is_empty() || (!self.restricted && !path.contains('/')) {
            let dir = self.directory(&path)?;
            return entry(basename(&path).unwrap_or(""), dir.dir_metadata()?);
        }
        let (parent, name) = self.parent(&path)?;
        entry(&name, parent.symlink_metadata(&name)?)
    }

    pub(crate) fn mkdir(&self, path: &str) -> Result<()> {
        let (parent, name) = self.parent(path)?;
        Ok(parent.create_dir(name)?)
    }

    pub(crate) fn remove(&self, path: &str, recursive: bool) -> Result<()> {
        let (parent, name) = self.parent(path)?;
        let metadata = parent.symlink_metadata(&name)?;
        if metadata.is_dir() {
            if recursive {
                parent.remove_dir_all(name)?;
            } else {
                parent.remove_dir(name)?;
            }
        } else {
            parent.remove_file_or_symlink(name)?;
        }
        Ok(())
    }

    pub(crate) fn rename(&self, from: &str, to: &str) -> Result<()> {
        let (src, src_name) = self.parent(from)?;
        let (dst, dst_name) = self.parent(to)?;
        if exists(&dst, &dst_name)? {
            return reject(FileErrorCode::AlreadyExists);
        }
        Ok(src.rename(src_name, &dst, dst_name)?)
    }
}

pub(crate) fn entry(name: &str, metadata: cap_std::fs::Metadata) -> Result<FileEntry> {
    // Reject non-round-trippable names rather than producing ambiguous paths.
    if normalize(name)? != name || name.contains('/') {
        return reject(FileErrorCode::InvalidPath);
    }
    Ok(FileEntry {
        name: name.to_owned(),
        size: metadata.len(),
        modified_unix_ms: metadata
            .modified()
            .ok()
            .and_then(|t| t.into_std().duration_since(UNIX_EPOCH).ok())
            .and_then(|d| i64::try_from(d.as_millis()).ok()),
        relative_path: name.to_owned(),
        kind: if metadata.file_type().is_symlink() {
            FileKind::Symlink
        } else if metadata.is_dir() {
            FileKind::Directory
        } else if metadata.is_file() {
            FileKind::Regular
        } else {
            FileKind::Unspecified
        } as i32,
    })
}

pub(crate) fn exists(dir: &Dir, name: &str) -> Result<bool> {
    match dir.symlink_metadata(name) {
        Ok(_) => Ok(true),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Err(e) => Err(e.into()),
    }
}

pub(crate) fn prefix(file: &mut File, length: u64) -> Result<Box<blake3::Hasher>> {
    file.seek(SeekFrom::Start(0))?;
    let mut hasher = Box::new(blake3::Hasher::new());
    let mut buffer = vec![0; CHUNK_SIZE];
    let mut remaining = length;
    while remaining > 0 {
        let size = remaining.min(CHUNK_SIZE as u64) as usize;
        file.read_exact(&mut buffer[..size])?;
        hasher.update(&buffer[..size]);
        remaining -= size as u64;
    }
    Ok(hasher)
}

pub(crate) struct ReadSource {
    pub(crate) file: File,
    pub(crate) total: u64,
    pub(crate) offset: u64,
    pub(crate) hasher: Box<blake3::Hasher>,
}

impl ReadSource {
    pub(crate) fn open(fs: &SafeFs, path: &str, offset: u64) -> Result<Self> {
        let (parent, name) = fs.parent(path)?;
        if !parent.symlink_metadata(&name)?.is_file() {
            return reject(FileErrorCode::InvalidPath);
        }
        let mut options = cap_std::fs::OpenOptions::new();
        options.read(true).follow(FollowSymlinks::No);
        let mut file = parent.open_with(name, &options)?.into_std();
        let metadata = file.metadata()?;
        if !metadata.is_file() {
            return reject(FileErrorCode::InvalidPath);
        }
        if offset > metadata.len() {
            return reject(FileErrorCode::InvalidOffset);
        }
        let hasher = prefix(&mut file, offset)?;
        Ok(Self {
            file,
            total: metadata.len(),
            offset,
            hasher,
        })
    }

    pub(crate) fn chunk(&mut self) -> Result<Vec<u8>> {
        let size = (self.total - self.offset).min(CHUNK_SIZE as u64) as usize;
        let mut data = vec![0; size];
        self.file.read_exact(&mut data)?;
        self.hasher.update(&data);
        self.offset += size as u64;
        Ok(data)
    }
}

pub(crate) enum WritePreparation {
    Ready(WriteTarget),
    Skipped(String),
    Conflict,
}

pub(crate) struct WriteTarget {
    parent: Arc<Dir>,
    name: String,
    part: String,
    file: File,
    overwrite: bool,
    pub(crate) path: String,
    pub(crate) offset: u64,
    pub(crate) total: u64,
    pub(crate) hasher: Box<blake3::Hasher>,
}

impl WriteTarget {
    pub(crate) fn prepare(
        fs: &SafeFs,
        path: &str,
        total: u64,
        resume: u64,
        policy: ConflictPolicy,
    ) -> Result<WritePreparation> {
        let path = normalize(path)?;
        let (parent, mut name) = fs.parent(&path)?;
        if name.to_ascii_lowercase().ends_with(".kdpart") {
            return reject(FileErrorCode::InvalidPath);
        }
        if exists(&parent, &name)? {
            match policy {
                ConflictPolicy::Skip => return Ok(WritePreparation::Skipped(path)),
                ConflictPolicy::Ask => return Ok(WritePreparation::Conflict),
                ConflictPolicy::Rename => {
                    let original = Path::new(&name);
                    let stem = original
                        .file_stem()
                        .and_then(|s| s.to_str())
                        .ok_or(Error::Rejected(FileErrorCode::InvalidPath))?;
                    let extension = original
                        .extension()
                        .and_then(|s| s.to_str())
                        .map(|s| format!(".{s}"))
                        .unwrap_or_default();
                    let mut index = 1u64;
                    loop {
                        let candidate = format!("{stem} ({index}){extension}");
                        if !exists(&parent, &candidate)? {
                            name = candidate;
                            break;
                        }
                        index = index
                            .checked_add(1)
                            .ok_or(Error::Rejected(FileErrorCode::AlreadyExists))?;
                    }
                }
                ConflictPolicy::Overwrite => {
                    if !parent.symlink_metadata(&name)?.is_file() {
                        return reject(FileErrorCode::InvalidPath);
                    }
                }
                _ => return reject(FileErrorCode::InvalidRequest),
            }
        } else if !matches!(
            policy,
            ConflictPolicy::Overwrite
                | ConflictPolicy::Skip
                | ConflictPolicy::Rename
                | ConflictPolicy::Ask
        ) {
            return reject(FileErrorCode::InvalidRequest);
        }
        let part = format!("{name}.kdpart");
        if exists(&parent, &part)? && !parent.symlink_metadata(&part)?.is_file() {
            return reject(FileErrorCode::InvalidPath);
        }
        let mut options = cap_std::fs::OpenOptions::new();
        options
            .read(true)
            .write(true)
            .create(true)
            .follow(FollowSymlinks::No);
        let mut file = parent.open_with(&part, &options)?.into_std();
        if file.try_lock().is_err() {
            return reject(FileErrorCode::Busy);
        }
        let metadata = file.metadata()?;
        if !metadata.is_file() {
            return reject(FileErrorCode::InvalidPath);
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            if metadata.nlink() != 1 {
                return reject(FileErrorCode::PermissionDenied);
            }
        }
        let offset = metadata.len();
        if offset > total || (resume != 0 && resume != offset) {
            return reject(FileErrorCode::InvalidOffset);
        }
        let hasher = prefix(&mut file, offset)?;
        let parent_path = path.rsplit_once('/').map(|(p, _)| p).unwrap_or("");
        Ok(WritePreparation::Ready(Self {
            parent,
            part,
            file,
            overwrite: policy == ConflictPolicy::Overwrite,
            path: join(parent_path, &name),
            name,
            offset,
            total,
            hasher,
        }))
    }

    pub(crate) fn chunk(&mut self, offset: u64, data: &[u8]) -> Result<()> {
        if offset != self.offset
            || data.is_empty()
            || data.len() > CHUNK_SIZE
            || data.len() as u64 > self.total - self.offset
        {
            return reject(FileErrorCode::InvalidOffset);
        }
        self.file.write_all(data)?;
        self.hasher.update(data);
        self.offset += data.len() as u64;
        Ok(())
    }

    pub(crate) fn finish(self, checksum: &[u8]) -> Result<()> {
        // The running hash covers the verified resumed prefix plus every written chunk.
        if self.offset != self.total || self.hasher.finalize().as_bytes() != checksum {
            return reject(FileErrorCode::ChecksumMismatch);
        }
        self.file.sync_all()?;
        if self.overwrite {
            self.parent.rename(&self.part, &self.parent, &self.name)?;
            return Ok(());
        }
        // A hard link publishes without replacing a file that appeared meanwhile.
        // File systems without hard links (FAT, exFAT) fall back to check-then-rename.
        match self.parent.hard_link(&self.part, &self.parent, &self.name) {
            Ok(()) => self.parent.remove_file(&self.part)?,
            Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {
                return Err(error.into());
            }
            Err(_) => {
                if self.parent.symlink_metadata(&self.name).is_ok() {
                    return Err(std::io::Error::from(std::io::ErrorKind::AlreadyExists).into());
                }
                self.parent.rename(&self.part, &self.parent, &self.name)?;
            }
        }
        Ok(())
    }
}
