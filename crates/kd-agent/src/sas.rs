//! Reversible ownership of the shared software secure-attention policy.

use serde::{Deserialize, Serialize};

pub const VALUE_NAME: &str = "SoftwareSASGeneration";
pub const POLICY_KEY: &str = r"SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System";
pub const BACKUP_NAME: &str = "SasOriginal";

/// Exact registry bytes, preserving type and absence as well as value.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Value {
    pub kind: u32,
    pub bytes: Vec<u8>,
}

impl Value {
    pub fn dword(value: u32) -> Self {
        Self {
            kind: 4,
            bytes: value.to_le_bytes().to_vec(),
        }
    }
}

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Io(#[from] std::io::Error),
    #[error("invalid saved policy: {0}")]
    Backup(#[from] serde_json::Error),
    #[error("unsupported software secure-attention policy value")]
    Policy,
}

pub trait Registry {
    fn policy(&self) -> std::io::Result<Option<Value>>;
    fn set_policy(&mut self, value: Option<&Value>) -> std::io::Result<()>;
    fn backup(&self) -> std::io::Result<Option<String>>;
    /// Persist and flush before changing the shared policy.
    fn set_backup(&mut self, value: Option<&str>) -> std::io::Result<()>;
}

/// Enables service SAS while retaining the original snapshot across reinstalls.
pub fn install(registry: &mut impl Registry) -> Result<(), Error> {
    if let Some(saved) = registry.backup()? {
        let _: Option<Value> = serde_json::from_str(&saved)?;
    } else {
        let original = registry.policy()?;
        let saved = serde_json::to_string(&original)?;
        registry.set_backup(Some(&saved))?;
    }
    let current = registry.policy()?;
    let enabled = match current {
        None => 1,
        Some(ref value) if value.kind == 4 && value.bytes.len() == 4 => {
            let number = u32::from_le_bytes(
                value
                    .bytes
                    .as_slice()
                    .try_into()
                    .map_err(|_| Error::Policy)?,
            );
            if number > 3 {
                return Err(Error::Policy);
            }
            number | 1
        }
        Some(_) => 1,
    };
    registry.set_policy(Some(&Value::dword(enabled)))?;
    Ok(())
}

/// Restores the exact original value; a failed restore keeps the backup for retry.
pub fn uninstall(registry: &mut impl Registry) -> Result<(), Error> {
    if let Some(saved) = registry.backup()? {
        let original: Option<Value> = serde_json::from_str(&saved)?;
        registry.set_policy(original.as_ref())?;
        registry.set_backup(None)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Default)]
    struct Memory {
        policy: Option<Value>,
        backup: Option<String>,
        fail_policy: bool,
        fail_backup: bool,
    }
    impl Registry for Memory {
        fn policy(&self) -> std::io::Result<Option<Value>> {
            Ok(self.policy.clone())
        }
        fn backup(&self) -> std::io::Result<Option<String>> {
            Ok(self.backup.clone())
        }
        fn set_policy(&mut self, value: Option<&Value>) -> std::io::Result<()> {
            if self.fail_policy {
                return Err(std::io::Error::other("write failed"));
            }
            self.policy = value.cloned();
            Ok(())
        }
        fn set_backup(&mut self, value: Option<&str>) -> std::io::Result<()> {
            if self.fail_backup {
                return Err(std::io::Error::other("flush failed"));
            }
            self.backup = value.map(str::to_owned);
            Ok(())
        }
    }

    #[test]
    fn restores_absence_every_supported_value_and_raw_registry_types() {
        for original in [
            None,
            Some(Value::dword(0)),
            Some(Value::dword(1)),
            Some(Value::dword(2)),
            Some(Value::dword(3)),
            Some(Value {
                kind: 3,
                bytes: vec![0, 255, 10],
            }),
        ] {
            let mut registry = Memory {
                policy: original.clone(),
                ..Default::default()
            };
            install(&mut registry).unwrap();
            let enabled = if original == Some(Value::dword(2)) || original == Some(Value::dword(3))
            {
                3
            } else {
                1
            };
            assert_eq!(registry.policy, Some(Value::dword(enabled)));
            install(&mut registry).unwrap();
            uninstall(&mut registry).unwrap();
            assert_eq!(registry.policy, original);
            assert!(registry.backup.is_none());
            uninstall(&mut registry).unwrap();
            assert_eq!(registry.policy, original);
        }
    }

    #[test]
    fn failures_keep_original_recoverable_and_do_not_mutate_without_backup() {
        let mut registry = Memory {
            policy: Some(Value::dword(2)),
            fail_backup: true,
            ..Default::default()
        };
        assert!(install(&mut registry).is_err());
        assert_eq!(registry.policy, Some(Value::dword(2)));
        registry.fail_backup = false;
        install(&mut registry).unwrap();
        registry.fail_policy = true;
        assert!(uninstall(&mut registry).is_err());
        assert!(registry.backup.is_some());
        registry.fail_policy = false;
        uninstall(&mut registry).unwrap();
        assert_eq!(registry.policy, Some(Value::dword(2)));
    }
}
