use std::{
    fs,
    io::{self, Write},
};

use zeroize::Zeroizing;

use super::SavedPassword;

impl SavedPassword {
    pub(super) fn read_bytes(&self) -> io::Result<Option<Zeroizing<Vec<u8>>>> {
        match fs::symlink_metadata(&self.path) {
            Ok(metadata) if metadata.is_file() => {}
            Ok(_) => return Err(io::Error::other("invalid saved password file")),
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
            Err(error) => return Err(error),
        }
        let bytes = Zeroizing::new(fs::read(&self.path)?);
        #[cfg(windows)]
        let bytes = super::windows::unprotect(&bytes)?;
        Ok(Some(bytes))
    }

    pub(super) fn write_bytes(&self, bytes: &[u8]) -> io::Result<()> {
        let directory = self.path.parent().expect("saved password parent");
        crate::prepare_data_directory(directory, false).map_err(io::Error::other)?;
        let mut file = tempfile::NamedTempFile::new_in(directory)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            file.as_file()
                .set_permissions(fs::Permissions::from_mode(0o600))?;
        }
        #[cfg(windows)]
        let encrypted = super::windows::protect(bytes)?;
        #[cfg(windows)]
        let bytes = encrypted.as_slice();
        file.write_all(bytes)?;
        file.as_file().sync_all()?;
        file.persist(&self.path).map_err(|error| error.error)?;
        Ok(())
    }

    pub(super) fn delete(&self) -> io::Result<()> {
        match fs::remove_file(&self.path) {
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
            result => result,
        }
    }
}
