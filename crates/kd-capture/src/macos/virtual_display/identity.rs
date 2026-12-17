use std::{
    ffi::OsStr,
    fs::{self, DirBuilder, File, OpenOptions, TryLockError},
    os::unix::{
        ffi::OsStrExt,
        fs::{DirBuilderExt, FileExt, OpenOptionsExt},
    },
    path::{Path, PathBuf},
};

use super::*;

impl ProductIdentity {
    pub(super) fn for_app_view_slot(claim: &File) -> Self {
        let mut preference = [0];
        if claim.read_exact_at(&mut preference, 0).is_ok() && preference == [1] {
            Self::Alternate
        } else {
            Self::Original
        }
    }

    pub(super) fn save_app_view_slot(self, claim: &File) {
        // The slot is still locked. A missing hint or an I/O failure leaves native mode recovery available.
        if let Err(error) = claim.write_all_at(&[u8::from(self == Self::Alternate)], 0) {
            tracing::debug!(%error, "could not save application display product preference");
        }
    }
}

/// Stable virtual display identities for a macOS login and host data directory.
#[derive(Clone, Copy)]
pub struct VirtualDisplayScope(u32);

impl VirtualDisplayScope {
    /// Uses an existing host data directory, resolving aliases such as symlinks first.
    pub fn for_data_dir(directory: &Path) -> Result<Self> {
        let directory = fs::canonicalize(directory).map_err(platform_error)?;
        Ok(Self::from_path(directory.as_os_str().as_bytes()))
    }

    fn from_path(path: &[u8]) -> Self {
        // SAFETY: geteuid has no arguments and returns the current effective user ID.
        let uid = unsafe { libc::geteuid() };
        // FNV-1a with fixed parameters keeps existing display identities across upgrades.
        let hash = b"virtual-display-v1\0"
            .iter()
            .copied()
            .chain(uid.to_le_bytes())
            .chain(path.iter().copied())
            .fold(0x811c_9dc5_u32, |hash, byte| {
                (hash ^ u32::from(byte)).wrapping_mul(0x0100_0193)
            });
        Self(hash & !0xf)
    }

    /// Creates a workspace display in the first available workspace slot.
    pub fn workspace(self, width: u32, height: u32) -> Result<VirtualDisplay> {
        VirtualDisplay::create(
            self,
            Kind::Workspace,
            (width, height),
            (width, height),
            false,
        )
    }

    /// Creates a virtual monitor in the normal display inventory.
    pub fn remote(self, width: u32, height: u32) -> Result<VirtualDisplay> {
        VirtualDisplay::create(self, Kind::Remote, (width, height), (width, height), false)
    }

    /// Creates a window matching display with a fixed maximum pixel size.
    pub fn matched(
        self,
        size: (u32, u32),
        limit: (u32, u32),
        hi_dpi: bool,
    ) -> Result<VirtualDisplay> {
        VirtualDisplay::create(self, Kind::Matched, size, limit, hi_dpi)
    }

    /// Creates and positions an application display, preserving the desktop's primary display.
    pub fn app_view(
        self,
        size: (u32, u32),
        limit: (u32, u32),
        hi_dpi: bool,
    ) -> Result<VirtualDisplay> {
        let before = DisplayArrangement::capture().map_err(|error| {
            CaptureError::Platform(format!(
                "saving the desktop before application display creation: {error}"
            ))
        })?;
        before.finish_app_view_creation(VirtualDisplay::create(
            self,
            Kind::AppView,
            size,
            limit,
            hi_dpi,
        ))
    }

    pub(super) fn claim(self, kind: Kind) -> Result<(u32, File)> {
        let directory = slot_directory()?;
        self.claim_in(kind, &directory, serial_online)
    }

    fn claim_in(
        self,
        kind: Kind,
        directory: &Path,
        mut online: impl FnMut(u32) -> Result<bool>,
    ) -> Result<(u32, File)> {
        for slot in kind.slots() {
            let serial = self.0 | slot;
            let file = OpenOptions::new()
                .read(true)
                .write(true)
                .create(true)
                .truncate(false)
                .mode(0o600)
                .custom_flags(libc::O_NOFOLLOW)
                .open(directory.join(format!("{serial:08x}.lock")))
                .map_err(platform_error)?;
            match file.try_lock() {
                Ok(()) if !online(serial)? => return Ok((serial, file)),
                Ok(()) | Err(TryLockError::WouldBlock) => continue,
                Err(TryLockError::Error(error)) => return Err(platform_error(error)),
            }
        }
        Err(CaptureError::VirtualDisplayLimit)
    }
}

impl Default for VirtualDisplayScope {
    fn default() -> Self {
        Self::from_path(b"")
    }
}

impl Kind {
    pub(super) fn slots(self) -> std::ops::Range<u32> {
        match self {
            Self::Workspace => 1..2,
            Self::Remote => 2..4,
            Self::Matched => 4..6,
            // Four applications and one temporary replacement during a resize.
            Self::AppView => 6..11,
            Self::Extended => 11..16,
        }
    }
}

fn slot_directory() -> Result<PathBuf> {
    let mut path = [0u8; libc::PATH_MAX as usize];
    // SAFETY: The buffer is writable. confstr returns the required length including the NUL.
    let length = unsafe {
        libc::confstr(
            libc::_CS_DARWIN_USER_TEMP_DIR,
            path.as_mut_ptr().cast(),
            path.len(),
        )
    };
    let directory = path
        .get(..length)
        .and_then(|bytes| bytes.strip_suffix(&[0]))
        .filter(|bytes| !bytes.is_empty())
        .map(|bytes| Path::new(OsStr::from_bytes(bytes)).join("kubedesk-virtual-displays"))
        .ok_or_else(|| {
            CaptureError::Platform("macOS user temporary directory unavailable".into())
        })?;
    DirBuilder::new()
        .mode(0o700)
        .recursive(true)
        .create(&directory)
        .map_err(platform_error)?;
    Ok(directory)
}

fn serial_online(serial: u32) -> Result<bool> {
    Ok(display_ids(CGGetOnlineDisplayList)?
        .into_iter()
        .any(|id| native_kind(id).is_some() && CGDisplaySerialNumber(id) == serial))
}

pub(super) fn product_online(product: u32, serial: u32) -> Result<bool> {
    Ok(display_ids(CGGetOnlineDisplayList)?.into_iter().any(|id| {
        CGDisplayVendorNumber(id) == VENDOR_ID
            && CGDisplayModelNumber(id) == product
            && CGDisplaySerialNumber(id) == serial
    }))
}

fn platform_error(error: std::io::Error) -> CaptureError {
    CaptureError::Platform(format!("virtual display identity: {error}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{collections::HashSet, time::SystemTime};

    #[test]
    fn display_identities_are_distinct_and_reusable_across_slot_claims() {
        let stamp = SystemTime::now()
            .duration_since(SystemTime::UNIX_EPOCH)
            .unwrap();
        let directory = std::env::temp_dir().join(format!(
            "display-slots-test-{}-{}",
            std::process::id(),
            stamp.as_nanos()
        ));
        fs::create_dir(&directory).unwrap();
        let first_dir = directory.join("primary");
        let second_dir = directory.join("test-host");
        let alias = directory.join("primary-alias");
        fs::create_dir(&first_dir).unwrap();
        fs::create_dir(&second_dir).unwrap();
        std::os::unix::fs::symlink(&first_dir, &alias).unwrap();
        let first = VirtualDisplayScope::for_data_dir(&first_dir).unwrap();
        let reopened = VirtualDisplayScope::for_data_dir(&alias).unwrap();
        let second = VirtualDisplayScope::for_data_dir(&second_dir).unwrap();
        let mut serials = HashSet::new();
        let mut claims = Vec::new();
        for scope in [first, second] {
            for kind in [Kind::Workspace, Kind::Remote, Kind::Matched, Kind::AppView] {
                for slot in kind.slots() {
                    let (serial, claim) = scope.claim_in(kind, &directory, |_| Ok(false)).unwrap();
                    assert_eq!(serial, scope.0 | slot);
                    assert!(serials.insert(serial));
                    claims.push(claim);
                }
            }
        }
        assert!(matches!(
            reopened.claim_in(Kind::AppView, &directory, |_| Ok(false)),
            Err(CaptureError::VirtualDisplayLimit)
        ));
        drop(claims);
        let (serial, claim) = reopened
            .claim_in(Kind::AppView, &directory, |_| Ok(false))
            .unwrap();
        assert_eq!(serial, first.0 | 6);
        assert_eq!(
            ProductIdentity::for_app_view_slot(&claim),
            ProductIdentity::Original
        );
        ProductIdentity::Alternate.save_app_view_slot(&claim);
        drop(claim);
        let (same_slot, claim) = reopened
            .claim_in(Kind::AppView, &directory, |_| Ok(false))
            .unwrap();
        assert_eq!(same_slot, serial);
        assert_eq!(
            ProductIdentity::for_app_view_slot(&claim),
            ProductIdentity::Alternate
        );
        drop(claim);
        let (next, claim) = first
            .claim_in(Kind::AppView, &directory, |candidate| {
                Ok(candidate == serial)
            })
            .unwrap();
        assert_eq!(next, first.0 | 7);
        assert_eq!(
            ProductIdentity::for_app_view_slot(&claim),
            ProductIdentity::Original
        );
        drop(claim);
        fs::remove_dir_all(directory).unwrap();
    }
}
