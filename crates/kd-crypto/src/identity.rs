use curve25519_dalek::edwards::CompressedEdwardsY;
use ed25519_dalek::{Signature, Signer, SigningKey, VerifyingKey};
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;
use zeroize::Zeroizing;

use crate::{Error, Result};

/// A canonical, nonidentity, prime-order Ed25519 public key.
#[derive(Clone, Copy, Debug, Eq)]
pub struct PublicIdentity([u8; 32]);

impl PartialEq for PublicIdentity {
    fn eq(&self, other: &Self) -> bool {
        bool::from(self.0.ct_eq(&other.0))
    }
}

impl std::hash::Hash for PublicIdentity {
    fn hash<H: std::hash::Hasher>(&self, state: &mut H) {
        self.0.hash(state);
    }
}

impl PublicIdentity {
    /// Validates and imports an Ed25519 public key.
    pub fn from_bytes(bytes: [u8; 32]) -> Result<Self> {
        let point = CompressedEdwardsY(bytes)
            .decompress()
            .ok_or(Error::InvalidIdentity)?;
        if point.is_small_order()
            || !point.is_torsion_free()
            || !bool::from(point.compress().to_bytes().ct_eq(&bytes))
        {
            return Err(Error::InvalidIdentity);
        }
        Ok(Self(bytes))
    }

    /// Returns the Ed25519 public key bytes.
    pub fn to_bytes(self) -> [u8; 32] {
        self.0
    }

    /// Borrows the Ed25519 public key bytes.
    pub fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }

    /// Verifies this identity's signature over a TLS leaf key digest.
    pub fn verify_tls_binding(&self, spki_sha256: &[u8; 32], signature: &[u8; 64]) -> bool {
        VerifyingKey::from_bytes(self.as_bytes()).is_ok_and(|key| {
            key.verify_strict(
                &tls_binding_message(spki_sha256),
                &Signature::from_bytes(signature),
            )
            .is_ok()
        })
    }

    /// Checks that the authenticated device rejected this exact recovery request.
    pub fn verify_recovery_rejection(&self, request: &[u8], signature: &[u8; 64]) -> bool {
        VerifyingKey::from_bytes(self.as_bytes()).is_ok_and(|key| {
            key.verify_strict(
                &recovery_rejection(request),
                &Signature::from_bytes(signature),
            )
            .is_ok()
        })
    }

    /// Converts the validated Ed25519 point to its X25519 Montgomery coordinate.
    pub fn to_montgomery(self) -> [u8; 32] {
        // Construction already checked that decompression succeeds.
        CompressedEdwardsY(self.0)
            .decompress()
            .expect("validated public identity")
            .to_montgomery()
            .to_bytes()
    }

    /// Displays the first 80 SHA-256 bits as five groups of RFC 4648 base32.
    ///
    /// Each consecutive two-byte chunk is independently base32 encoded to four
    /// characters without `=` padding, retaining exactly eighty digest bits.
    pub fn fingerprint(self) -> String {
        const ALPHABET: &[u8; 32] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
        let digest = Sha256::digest(self.0);
        let mut out = String::with_capacity(24);
        for (index, chunk) in digest[..10].chunks_exact(2).enumerate() {
            if index > 0 {
                out.push('-');
            }
            let bits = u16::from_be_bytes([chunk[0], chunk[1]]) as u32;
            for shift in [11, 6, 1] {
                out.push(ALPHABET[((bits >> shift) & 31) as usize] as char);
            }
            out.push(ALPHABET[((bits & 1) << 4) as usize] as char);
        }
        out
    }
}

const TLS_BINDING_PREFIX: &[u8] = b"kubedesk-tls-binding-v1\0";

fn tls_binding_message(spki_sha256: &[u8; 32]) -> [u8; TLS_BINDING_PREFIX.len() + 32] {
    let mut message = [0; TLS_BINDING_PREFIX.len() + 32];
    message[..TLS_BINDING_PREFIX.len()].copy_from_slice(TLS_BINDING_PREFIX);
    message[TLS_BINDING_PREFIX.len()..].copy_from_slice(spki_sha256);
    message
}

fn recovery_rejection(request: &[u8]) -> Vec<u8> {
    let mut message = Vec::from(b"kd-session-recovery-rejected-v1\0".as_slice());
    message.extend_from_slice(request);
    message
}

/// A device's Ed25519 signing key and deterministically derived Noise identity.
///
/// Secret bytes are erased when the identity is dropped.
pub struct DeviceIdentity(SigningKey);

impl DeviceIdentity {
    /// Generates a fresh identity using the operating system or browser CSPRNG.
    pub fn generate() -> Result<Self> {
        let mut seed = Zeroizing::new([0u8; 32]);
        getrandom::getrandom(seed.as_mut()).map_err(|_| Error::RandomUnavailable)?;
        Ok(Self::from_seed(*seed))
    }

    /// Imports an identity from a 32-byte Ed25519 seed.
    pub fn from_seed(seed: [u8; 32]) -> Self {
        let seed = Zeroizing::new(seed);
        Self(SigningKey::from_bytes(&seed))
    }

    /// Exports the secret seed in an erase-on-drop buffer.
    pub fn to_seed(&self) -> Zeroizing<[u8; 32]> {
        Zeroizing::new(self.0.to_bytes())
    }

    /// Returns the device's Ed25519 public identity.
    pub fn public_identity(&self) -> PublicIdentity {
        PublicIdentity(self.0.verifying_key().to_bytes())
    }

    /// Signs a rejection when the device no longer has the requested logical session.
    pub fn sign_recovery_rejection(&self, request: &[u8]) -> [u8; 64] {
        self.0.sign(&recovery_rejection(request)).to_bytes()
    }

    pub(crate) fn noise_secret(&self) -> Zeroizing<[u8; 32]> {
        let mut bytes = Zeroizing::new(self.0.to_scalar_bytes());
        bytes[0] &= 248;
        bytes[31] &= 127;
        bytes[31] |= 64;
        bytes
    }

    /// Creates a secret seed file without overwriting an existing identity.
    ///
    /// Unix files are created with mode 0600. On Windows the installer must
    /// restrict the parent directory's ACL to the appropriate service accounts.
    #[cfg(feature = "std-fs")]
    pub fn write_file(&self, path: impl AsRef<std::path::Path>) -> Result<()> {
        use std::io::Write;
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(path)?;
        file.write_all(self.to_seed().as_ref())?;
        file.sync_all()?;
        Ok(())
    }

    /// Reads exactly one seed from a regular file, checking mode 0600 on Unix.
    #[cfg(feature = "std-fs")]
    pub fn read_file(path: impl AsRef<std::path::Path>) -> Result<Self> {
        use std::io::Read;
        let mut file = std::fs::File::open(path)?;
        let metadata = file.metadata()?;
        if !metadata.is_file() || metadata.len() != 32 {
            return Err(std::io::Error::other("invalid identity file").into());
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            if metadata.permissions().mode() & 0o777 != 0o600 {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::PermissionDenied,
                    "identity file must have mode 0600",
                )
                .into());
            }
        }
        let mut seed = Zeroizing::new([0u8; 32]);
        file.read_exact(seed.as_mut())?;
        let mut extra = [0u8; 1];
        if file.read(&mut extra)? != 0 {
            return Err(std::io::Error::other("invalid identity file length").into());
        }
        Ok(Self::from_seed(*seed))
    }
}
