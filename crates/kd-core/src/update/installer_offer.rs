use std::{cmp::Ordering, path::Path};

use serde::Serialize;

use super::{Error, Result, StagedArtifact, compare_versions};

#[derive(Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
enum InstallerOfferKind {
    Newer,
    Same,
    Older,
}

/// An opened installer staged in private storage until it is dropped or handed off.
#[derive(Serialize)]
pub struct InstallerOffer {
    #[serde(skip)]
    staged: StagedArtifact,
    kind: InstallerOfferKind,
    version: String,
    installed_version: &'static str,
    file_name: String,
}

impl InstallerOffer {
    fn stage(source: &Path, directory: &Path, version: String) -> Result<Self> {
        let installed_version = env!("CARGO_PKG_VERSION");
        let kind = match compare_versions(&version, installed_version)
            .map_err(|_| Error::UnrecognizedInstaller)?
        {
            Ordering::Greater => InstallerOfferKind::Newer,
            Ordering::Equal => InstallerOfferKind::Same,
            Ordering::Less => InstallerOfferKind::Older,
        };
        let file_name = source
            .file_name()
            .ok_or(Error::UnrecognizedInstaller)?
            .to_string_lossy()
            .into_owned();
        let staged = StagedArtifact::new(directory, " Setup.exe")?;
        std::fs::copy(source, &staged.path)?;
        Ok(Self {
            staged,
            kind,
            version,
            installed_version,
            file_name,
        })
    }
}

#[cfg(windows)]
impl InstallerOffer {
    /// Reads a file's Windows version resource and stages it if its brand and protocol match.
    pub fn open(source: &Path, directory: &Path) -> Result<Self> {
        let version =
            version_resource::installer_version(source).ok_or(Error::UnrecognizedInstaller)?;
        Self::stage(source, directory, version)
    }

    /// Path to the private installer copy.
    pub fn path(&self) -> &Path {
        &self.staged.path
    }

    /// Version reported in the installer resource.
    pub fn version(&self) -> &str {
        &self.version
    }

    /// Transfers cleanup to the detached installer worker.
    pub fn persist(self) {
        self.staged.persist();
    }
}

#[cfg(windows)]
mod version_resource {
    use std::{os::windows::ffi::OsStrExt, path::Path, ptr::null_mut};

    use windows_sys::Win32::Storage::FileSystem::{
        GetFileVersionInfoSizeW, GetFileVersionInfoW, VerQueryValueW,
    };

    pub(super) fn installer_version(source: &Path) -> Option<String> {
        if !source.is_absolute() {
            return None;
        }
        let mut path: Vec<u16> = source.as_os_str().encode_wide().collect();
        if path.len() >= 32768 || path.contains(&0) {
            return None;
        }
        path.push(0);
        let mut unused = 0;
        // SAFETY: path is a live, NUL-terminated UTF-16 string.
        let length = unsafe { GetFileVersionInfoSizeW(path.as_ptr(), &mut unused) };
        if length == 0 || length > 1024 * 1024 {
            return None;
        }
        let mut block = vec![0u16; (length as usize).div_ceil(size_of::<u16>())];
        // SAFETY: block is writable for at least length bytes.
        if unsafe { GetFileVersionInfoW(path.as_ptr(), 0, length, block.as_mut_ptr().cast()) } == 0
        {
            return None;
        }

        let translations = query(&block, r"\VarFileInfo\Translation", 1)?;
        let brand = crate::build_config();
        for pair in translations.chunks_exact(2) {
            let table = format!(r"\StringFileInfo\{:04x}{:04x}", pair[0], pair[1]);
            let string = |name| {
                let value = query(&block, &format!(r"{table}\{name}"), size_of::<u16>())?;
                String::from_utf16(value.strip_suffix(&[0]).unwrap_or(value)).ok()
            };
            if string("ProductName").as_deref() == Some(brand.product_name)
                && string("ApplicationId").as_deref() == Some(brand.application_id)
                && string("InstallProtocol").as_deref() == Some("1")
                && let Some(version) = string("ProductVersion")
            {
                return Some(version);
            }
        }
        None
    }

    fn query<'a>(block: &'a [u16], key: &str, bytes_per_unit: usize) -> Option<&'a [u16]> {
        let key: Vec<u16> = key.encode_utf16().chain([0]).collect();
        let mut value = null_mut();
        let mut length = 0;
        // SAFETY: block contains file version info and key is NUL-terminated.
        if unsafe { VerQueryValueW(block.as_ptr().cast(), key.as_ptr(), &mut value, &mut length) }
            == 0
        {
            return None;
        }
        let offset = value.addr().checked_sub(block.as_ptr().addr())?;
        let size = (length as usize).checked_mul(bytes_per_unit)?;
        let word = size_of::<u16>();
        if !offset.is_multiple_of(word) || !size.is_multiple_of(word) {
            return None;
        }
        block.get(offset / word..offset.checked_add(size)? / word)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stages_newer_same_and_older_installers_and_cleans_up_copies() {
        let original = tempfile::tempdir().unwrap();
        let source = original.path().join("Downloaded installer.exe");
        std::fs::write(&source, b"installer contents").unwrap();
        let updates = tempfile::tempdir().unwrap();
        let current = semver::Version::parse(env!("CARGO_PKG_VERSION")).unwrap();
        let newer = semver::Version::new(current.major + 1, 0, 0);

        for (version, expected) in [
            (newer.to_string(), InstallerOfferKind::Newer),
            (current.to_string(), InstallerOfferKind::Same),
            ("0.0.0-dev".into(), InstallerOfferKind::Older),
        ] {
            let offer = InstallerOffer::stage(&source, updates.path(), version).unwrap();
            assert_eq!(offer.kind, expected);
            assert_eq!(offer.file_name, "Downloaded installer.exe");
            let path = offer.staged.path.clone();
            assert_eq!(path.parent().unwrap().parent(), Some(updates.path()));
            assert_eq!(
                path.file_name().unwrap().to_str().unwrap(),
                format!("{} Setup.exe", crate::build_config().product_name)
            );
            assert_eq!(std::fs::read(&path).unwrap(), b"installer contents");
            drop(offer);
            assert!(!path.parent().unwrap().exists());
            assert!(source.is_file());
        }
        assert_eq!(updates.path().read_dir().unwrap().count(), 0);
    }

    #[test]
    fn preserves_the_staged_file_when_the_original_is_removed() {
        let original = tempfile::tempdir().unwrap();
        let source = original.path().join("Setup.exe");
        std::fs::write(&source, b"installer contents").unwrap();
        let updates = tempfile::tempdir().unwrap();
        let offer = InstallerOffer::stage(&source, updates.path(), "1.0.0".into()).unwrap();
        std::fs::remove_file(&source).unwrap();
        assert_eq!(
            std::fs::read(&offer.staged.path).unwrap(),
            b"installer contents"
        );
    }

    #[test]
    fn invalid_version_or_failed_copy_leaves_no_staged_directory() {
        let updates = tempfile::tempdir().unwrap();
        let missing = updates.path().join("Missing installer.exe");
        assert!(matches!(
            InstallerOffer::stage(&missing, updates.path(), "invalid".into()),
            Err(Error::UnrecognizedInstaller)
        ));
        assert!(matches!(
            InstallerOffer::stage(&missing, updates.path(), "1.0.0".into()),
            Err(Error::Io(_))
        ));
        assert_eq!(updates.path().read_dir().unwrap().count(), 0);
    }
}
