use anyhow::{Context, Result, ensure};
use clap::Args;
use kd_sdk::{
    WindowsSessionCandidate, WindowsSessionConnection, WindowsSessionKind, WindowsSessionPhase,
    WindowsSessions,
};
use serde_json::{Value, json};
use tokio::sync::watch;

use crate::{ClientConfig, Connection};

#[derive(Args)]
pub(crate) struct List {
    #[command(flatten)]
    connection: Connection,
    /// Output a JSON array for automation.
    #[arg(long)]
    json: bool,
}

pub(crate) async fn list(config: ClientConfig, mut args: List) -> Result<()> {
    ensure!(
        args.connection.agent_token.is_none(),
        "Windows session listing requires interactive authentication"
    );
    let desk = crate::builder(config, args.connection.server.take()).build()?;
    let mut options = crate::options(&mut args.connection);
    options.permissions = vec![kd_sdk::Permission::Chat];
    let mut remote = crate::open_remote(&desk, &args.connection, options).await?;
    let windows = remote
        .windows_sessions()
        .context("host does not support Windows session selection")?;
    let items = windows.borrow().candidates().to_vec();
    remote.close().await?;
    if args.json {
        println!(
            "{}",
            serde_json::to_string(&items.iter().map(candidate_json).collect::<Vec<_>>())?
        );
    } else {
        for candidate in items {
            let user = if candidate.username.is_empty() {
                "Console (login screen)"
            } else {
                &candidate.username
            };
            let state = if active(&candidate) {
                "active"
            } else {
                "disconnected (cannot be selected)"
            };
            let logon = candidate
                .logon_time_ms
                .map_or_else(|| "-".into(), |time| time.to_string());
            println!(
                "{}\t{}\t{}\t{}\t{logon}",
                candidate.id,
                kind(&candidate),
                state,
                user
            );
        }
    }
    Ok(())
}

fn active(candidate: &WindowsSessionCandidate) -> bool {
    candidate.connection() == WindowsSessionConnection::Active
}

fn kind(candidate: &WindowsSessionCandidate) -> &'static str {
    match candidate.kind() {
        WindowsSessionKind::Console => "console",
        WindowsSessionKind::Rdp => "rdp",
        WindowsSessionKind::Unspecified => "unknown",
    }
}

fn candidate_json(candidate: &WindowsSessionCandidate) -> Value {
    let active = active(candidate);
    json!({
        "id": candidate.id,
        "kind": kind(candidate),
        "state": if active { "active" } else { "disconnected" },
        "selectable": active,
        "reason": (!active).then_some("disconnected"),
        "username": (!candidate.username.is_empty()).then_some(&candidate.username),
        "logon_time_ms": candidate.logon_time_ms,
    })
}

pub(crate) async fn next(
    windows: &mut Option<watch::Receiver<WindowsSessions>>,
) -> WindowsSessions {
    if let Some(current) = windows
        && current.changed().await.is_ok()
    {
        return current.borrow_and_update().clone();
    }
    *windows = None;
    std::future::pending().await
}

pub(crate) fn print_status(windows: &WindowsSessions, json_output: bool) {
    let phase = match windows.status.phase() {
        WindowsSessionPhase::Active => "active",
        WindowsSessionPhase::Disconnected => "disconnected",
        WindowsSessionPhase::Unavailable => "unavailable",
        WindowsSessionPhase::Choosing => "choosing",
        WindowsSessionPhase::Unspecified => return,
    };
    if json_output {
        println!(
            "{}",
            json!({"type": "windows_session", "phase": phase, "current": windows.current().map(candidate_json)})
        );
    } else if let Some(current) = windows.current() {
        eprintln!(
            "Windows session {} ({}) is {phase}",
            current.id,
            kind(current)
        );
    } else {
        eprintln!("Windows session is {phase}");
    }
}
