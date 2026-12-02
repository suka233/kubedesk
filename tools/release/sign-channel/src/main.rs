use std::{env, fs, path::PathBuf};

use anyhow::{Context, bail};
use base64::{Engine, prelude::BASE64_STANDARD};
use ed25519_dalek::{Signer, SigningKey};
use zeroize::Zeroizing;

fn main() -> anyhow::Result<()> {
    if !cfg!(target_os = "macos") {
        bail!("channel signing is supported only on macOS");
    }
    let mut args = env::args_os().skip(1);
    let manifest = args.next().map(PathBuf::from).context(
        "Usage: sign-channel <channel.json>; set KD_UPDATE_PRIVATE_KEY to a private seed file",
    )?;
    if args.next().is_some() {
        bail!("Usage: sign-channel <channel.json>");
    }
    let key_path =
        env::var_os("KD_UPDATE_PRIVATE_KEY").context("KD_UPDATE_PRIVATE_KEY is not set")?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if fs::metadata(&key_path)?.permissions().mode() & 0o077 != 0 {
            bail!("private key file must not be accessible by other users");
        }
    }
    let encoded = Zeroizing::new(fs::read(&key_path).context("read private seed file")?);
    let seed = Zeroizing::new(if encoded.len() == 32 {
        encoded.to_vec()
    } else {
        BASE64_STANDARD
            .decode(std::str::from_utf8(&encoded)?.trim())
            .context("decode base64 private seed")?
    });
    let seed: Zeroizing<[u8; 32]> = Zeroizing::new(
        seed.as_slice()
            .try_into()
            .context("private seed must contain exactly 32 bytes")?,
    );
    let key = SigningKey::from_bytes(&seed);
    let bytes = fs::read(&manifest).context("read channel")?;
    let signature = key.sign(&bytes).to_bytes();
    kd_core::update::verify_channel(&bytes, &signature, &key.verifying_key().to_bytes())?;
    let mut output = manifest.into_os_string();
    output.push(".sig");
    fs::write(PathBuf::from(output), signature).context("write detached signature")?;
    println!(
        "update_public_key = {:?}",
        BASE64_STANDARD.encode(key.verifying_key().to_bytes())
    );
    Ok(())
}
