use std::{fs, io, path::Path};

use serde::{Deserialize, Serialize};

const OUTCOME_FILE: &str = "install-outcome.json";

#[derive(Debug, Deserialize, Serialize, PartialEq, Eq)]
pub(super) struct InstallOutcome {
    succeeded: bool,
    cancelled: bool,
    error: String,
    exit_code: Option<i32>,
    version: String,
}

pub(super) fn take(directory: &Path) -> io::Result<Option<InstallOutcome>> {
    let path = directory.join(OUTCOME_FILE);
    let bytes = match fs::read(&path) {
        Ok(bytes) => bytes,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(error),
    };
    match fs::remove_file(path) {
        Ok(()) => serde_json::from_slice(&bytes)
            .map(Some)
            .map_err(io::Error::other),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn takes_success_cancellation_and_failure_once() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join(OUTCOME_FILE);
        for (succeeded, cancelled, code, error) in [
            (true, false, 0, ""),
            (false, true, 1223, ""),
            (false, false, 32, "Installer exited with 32"),
        ] {
            let outcome = InstallOutcome {
                succeeded,
                cancelled,
                error: error.into(),
                exit_code: Some(code),
                version: "1.0.0".into(),
            };
            fs::write(&path, serde_json::to_vec(&outcome).unwrap()).unwrap();
            assert_eq!(take(directory.path()).unwrap(), Some(outcome));
            assert!(!path.exists());
            assert_eq!(take(directory.path()).unwrap(), None);
        }
    }

    #[test]
    fn removes_a_malformed_outcome_after_the_first_read() {
        let directory = tempfile::tempdir().unwrap();
        fs::write(directory.path().join(OUTCOME_FILE), b"{").unwrap();
        assert!(take(directory.path()).is_err());
        assert_eq!(take(directory.path()).unwrap(), None);
    }
}
