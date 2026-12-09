use std::{
    fs,
    io::{self, Read, Write},
    os::unix::fs::PermissionsExt,
    path::{Path, PathBuf},
};

const MAX_TOKEN_BYTES: u64 = 4096;

pub(super) struct TokenStore(PathBuf);

fn valid(token: &str) -> bool {
    !token.is_empty() && token.len() as u64 <= MAX_TOKEN_BYTES && !token.contains('\0')
}

impl TokenStore {
    pub(super) fn new(directory: &Path) -> Self {
        Self(directory.join("wayland-restore-token"))
    }

    // The portal invalidates a token after use, so only the replacement from Start
    // may be saved again. A cancelled or failed request must leave no stale token.
    pub(super) fn take(&self) -> io::Result<Option<String>> {
        let metadata = match fs::symlink_metadata(&self.0) {
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
            result => result?,
        };
        let result = (|| {
            if !metadata.is_file() || metadata.permissions().mode() & 0o077 != 0 {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    "restore token file is not private",
                ));
            }
            let mut token = String::new();
            fs::File::open(&self.0)?
                .take(MAX_TOKEN_BYTES + 1)
                .read_to_string(&mut token)?;
            if !valid(&token) {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    "invalid restore token",
                ));
            }
            Ok(Some(token))
        })();
        fs::remove_file(&self.0)?;
        result
    }

    pub(super) fn write(&self, token: &str) -> io::Result<()> {
        if !valid(token) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "invalid restore token",
            ));
        }
        let directory = self.0.parent().expect("token path has a parent");
        fs::create_dir_all(directory)?;
        let mut file = tempfile::NamedTempFile::new_in(directory)?;
        file.as_file()
            .set_permissions(fs::Permissions::from_mode(0o600))?;
        file.write_all(token.as_bytes())?;
        file.as_file().sync_all()?;
        file.persist(&self.0)?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tokens_rotate_privately_and_are_consumed_once() {
        let directory = tempfile::tempdir().unwrap();
        let tokens = TokenStore::new(directory.path());
        assert_eq!(tokens.take().unwrap(), None);
        tokens.write("old-token").unwrap();
        tokens.write("new-token").unwrap();
        assert_eq!(
            fs::metadata(&tokens.0).unwrap().permissions().mode() & 0o777,
            0o600
        );
        assert_eq!(tokens.take().unwrap().as_deref(), Some("new-token"));
        assert_eq!(tokens.take().unwrap(), None);
    }

    #[test]
    fn invalid_or_public_tokens_are_removed() {
        let directory = tempfile::tempdir().unwrap();
        let tokens = TokenStore::new(directory.path());
        tokens.write("token").unwrap();
        fs::set_permissions(&tokens.0, fs::Permissions::from_mode(0o644)).unwrap();
        assert_eq!(
            tokens.take().unwrap_err().kind(),
            io::ErrorKind::InvalidData
        );
        assert!(!tokens.0.exists());
        fs::write(&tokens.0, []).unwrap();
        fs::set_permissions(&tokens.0, fs::Permissions::from_mode(0o600)).unwrap();
        assert_eq!(
            tokens.take().unwrap_err().kind(),
            io::ErrorKind::InvalidData
        );
        assert!(!tokens.0.exists());
    }
}
