use anyhow::Result;
use base64::{
    Engine,
    prelude::{BASE64_STANDARD, BASE64_URL_SAFE_NO_PAD},
};
use clap::Parser;
use kd_server::{
    config::{AdminCommand, Cli, Command, KeyCommand},
    start,
};
use tracing_subscriber::EnvFilter;
use zeroize::Zeroizing;

#[tokio::main]
async fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(
            EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info")),
        )
        .init();
    let cli = Cli::parse();
    let config = cli.configuration()?;
    match cli.command {
        Some(Command::Admin {
            command:
                AdminCommand::Create {
                    username,
                    password,
                    generate_password,
                },
        }) => {
            if generate_password {
                let _lock = config.lock_initialization()?;
                let mut entropy = Zeroizing::new([0; 32]);
                getrandom::getrandom(&mut *entropy)
                    .map_err(|_| anyhow::anyhow!("random source unavailable"))?;
                let password = Zeroizing::new(BASE64_URL_SAFE_NO_PAD.encode(&entropy[..]));
                kd_server::create_admin(&config, username.clone(), password.to_string()).await?;
                println!("Administrator created: {username}");
                println!("Password: {}", password.as_str());
                println!(
                    "Sign-in link: {}",
                    kd_server::create_admin_login_link(&config, &username).await?
                );
            } else {
                let password = if let Some(password) = password {
                    password
                } else {
                    use std::io::Read;
                    let mut input = String::new();
                    std::io::stdin().read_to_string(&mut input)?;
                    input.trim_end_matches(['\r', '\n']).to_owned()
                };
                kd_server::create_admin(&config, username, password).await?;
                println!("Administrator created");
            }
        }
        Some(Command::Admin {
            command: AdminCommand::AllowTwoStepSetup { username },
        }) => {
            kd_server::allow_two_step_setup(&config, &username).await?;
            println!("Two-step verification setup allowed for 30 minutes");
        }
        Some(Command::Admin {
            command: AdminCommand::LoginLink { username },
        }) => {
            println!(
                "{}",
                kd_server::create_admin_login_link(&config, &username).await?
            );
        }
        Some(Command::Key {
            command: KeyCommand::Show,
        }) => {
            let identity =
                kd_crypto::DeviceIdentity::read_file(config.data_dir.join("identity.key"))?;
            let key = identity.public_identity();
            println!("Public key: {}", BASE64_STANDARD.encode(key.as_bytes()));
            println!("Fingerprint: {}", key.fingerprint());
        }
        None => {
            let server = {
                let _lock = config.lock_initialization()?;
                start(config).await?
            };
            shutdown_signal().await?;
            server.shutdown().await?;
        }
    }
    Ok(())
}

async fn shutdown_signal() -> Result<()> {
    #[cfg(unix)]
    {
        let mut terminate =
            tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())?;
        tokio::select! {
            result = tokio::signal::ctrl_c() => result?,
            _ = terminate.recv() => {},
        }
    }
    #[cfg(not(unix))]
    tokio::signal::ctrl_c().await?;
    Ok(())
}
