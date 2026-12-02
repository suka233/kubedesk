//! Generates public synthetic identity and password-verifier interoperability vectors.

fn main() -> anyhow::Result<()> {
    use kd_crypto::{DeviceIdentity, PasswordParams, PasswordVerifier, SessionHandshake};
    let client = DeviceIdentity::from_seed([11; 32]);
    let host = DeviceIdentity::from_seed([22; 32]);
    let verifier =
        PasswordVerifier::with_params(b"vector password", PasswordParams::new(64, 1, 1)?)?;
    let mut handshake = SessionHandshake::initiator(&client, Some(host.public_identity()))?;
    println!(
        "{}",
        serde_json::to_string_pretty(&serde_json::json!({
            "clientKey":client.public_identity().to_bytes(),
            "hostKey":host.public_identity().to_bytes(),
            "fingerprint":host.public_identity().fingerprint(),
            "salt":verifier.salt(), "hash":*verifier.export_hash(),
            "memoryKib":64, "iterations":1, "parallelism":1,
            "firstNoiseMessage":handshake.write_message(&[])?,
        }))?
    );
    Ok(())
}
