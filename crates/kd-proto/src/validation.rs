use thiserror::Error;

/// A device id does not satisfy the public ASCII identifier grammar.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Error)]
pub enum DeviceIdError {
    /// The id must contain between two and thirty-two ASCII bytes.
    #[error("device id must be 2..=32 ASCII characters long")]
    InvalidLength,
    /// The first byte must be an ASCII letter.
    #[error("device id must begin with an ASCII letter")]
    InvalidStart,
    /// Only ASCII letters, digits, underscores and hyphens are allowed.
    #[error("device id may contain only ASCII letters, digits, '_' and '-'")]
    InvalidCharacter,
}

/// Validates a case-sensitive id: `[A-Za-z][A-Za-z0-9_-]{1,31}`.
pub fn validate_device_id(id: &str) -> Result<(), DeviceIdError> {
    if !(2..=32).contains(&id.len()) {
        return Err(DeviceIdError::InvalidLength);
    }
    let bytes = id.as_bytes();
    if !bytes[0].is_ascii_alphabetic() {
        return Err(DeviceIdError::InvalidStart);
    }
    if !bytes
        .iter()
        .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
    {
        return Err(DeviceIdError::InvalidCharacter);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_short_ids_and_both_length_boundaries() {
        for id in ["Ab", "a1", "A_", "z-", "Ab_09-z", &"a".repeat(32)] {
            assert_eq!(validate_device_id(id), Ok(()), "{id}");
        }
    }

    #[test]
    fn rejects_invalid_lengths_starts_and_non_ascii_characters() {
        for id in ["", "a", &"a".repeat(33)] {
            assert_eq!(validate_device_id(id), Err(DeviceIdError::InvalidLength));
        }
        for id in ["1a", "-a", "_a", "éa"] {
            assert_eq!(validate_device_id(id), Err(DeviceIdError::InvalidStart));
        }
        for id in ["a.", "a b", "a/", "a\n", "aé", "a中", "a\0"] {
            assert_eq!(validate_device_id(id), Err(DeviceIdError::InvalidCharacter));
        }
    }
}
