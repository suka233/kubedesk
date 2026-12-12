//! Runs an authenticated loopback host with a real desktop helper pipe.

use std::{
    fs,
    path::{Path, PathBuf},
    rc::Rc,
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
};

use anyhow::{Context, Result, ensure};
use kd_core::{Approval, HostConfig, HostPolicy, Node, NodeConfig, Permission};

use super::broker::Broker;

/// Starts the normal host and helper in the caller's login session.
pub fn run(data_dir: PathBuf, password_file: &Path, pattern: Option<(u32, u32)>) -> Result<()> {
    let password = fs::read_to_string(password_file).context("read password file")?;
    let password = password.trim_end_matches(['\r', '\n']);
    ensure!(!password.is_empty(), "password file is empty");
    fs::create_dir(&data_dir).context("create a new directory for the test host")?;
    tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::from_default_env())
        .with_writer(std::io::stderr)
        .init();

    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()?;
    let stop = Arc::new(AtomicBool::new(false));
    let result = tokio::task::LocalSet::new().block_on(&runtime, async {
        let broker = Broker::same_login(stop.clone(), pattern)?;
        broker.wait_ready().await?;
        let node = Node::new(NodeConfig {
            data_dir: Some(data_dir),
            server: Some(String::new()),
            listen: "127.0.0.1:0".parse()?,
            ..Default::default()
        })?;
        let slot = AtomicU64::new(1);
        let (mut host, _) = node
            .start_host(
                HostConfig {
                    resources: Some(Rc::new(move || {
                        crate::proxy::resources(
                            broker.clone(),
                            slot.fetch_add(1, Ordering::Relaxed),
                        )
                    })),
                    password: Some(password.into()),
                    approval: Approval::Auto,
                    policy: HostPolicy {
                        permissions: vec![Permission::View],
                        ..Default::default()
                    },
                    ..Default::default()
                },
                false,
                12,
            )
            .await?;
        host.set_lan_discovery(false)?;
        println!(
            "Desktop helper host fingerprint={} listen={}",
            node.fingerprint(),
            node.local_addr()?
        );
        let interrupted = tokio::signal::ctrl_c().await;
        host.stop().await?;
        interrupted.context("wait for Ctrl+C")
    });
    stop.store(true, Ordering::Release);
    result
}
