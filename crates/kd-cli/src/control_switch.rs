use std::{path::PathBuf, time::Duration};

use anyhow::{Context, Result, bail, ensure};
use clap::Args;
use kd_sdk::{
    Approval, ConnectOptions, HostEvent, HostHandle, HostOptions, KubeDesk, Permission,
    RemoteSession,
    unstable_internal::{SwitchError, SwitchState},
};

#[derive(Args)]
pub(crate) struct SwitchTest {
    /// Separate data directory for the original controlled device.
    #[arg(long)]
    peer_data_dir: PathBuf,
    /// Reject the reversal and verify that the original session still delivers frames.
    #[arg(long)]
    decline: bool,
}

pub(crate) async fn run(directory: Option<PathBuf>, test: SwitchTest) -> Result<()> {
    let directory = directory.context("switch-test requires --data-dir and --peer-data-dir")?;
    std::fs::create_dir_all(&directory)?;
    std::fs::create_dir_all(&test.peer_data_dir)?;
    ensure!(
        directory.canonicalize()? != test.peer_data_dir.canonicalize()?,
        "Use two separate data directories"
    );
    tokio::time::timeout(Duration::from_secs(35), exercise(directory, test))
        .await
        .context("Local role switch did not finish in time")?
}

async fn exercise(directory: PathBuf, test: SwitchTest) -> Result<()> {
    let node = |directory| {
        KubeDesk::builder()
            .data_dir(directory)
            .server("")
            .listen(([127, 0, 0, 1], 0).into())
            .build()
    };
    let a = node(directory)?;
    let b = node(test.peer_data_dir)?;
    ensure!(
        a.public_key() != b.public_key(),
        "The two test devices need different identities"
    );
    let host_options = || HostOptions {
        pattern: true,
        approval: Approval::Prompt,
        ..Default::default()
    };
    let mut a_host = a.host(host_options()).await?;
    let mut b_host = b.host(host_options()).await?;
    b_host.switch_responder().set_available(true);
    let (session, ()) = tokio::try_join!(
        async {
            a.connect_direct(
                b.local_addr()?,
                Some(b.public_key()),
                ConnectOptions {
                    switch_control: true,
                    permissions: vec![Permission::View],
                    ..Default::default()
                },
            )
            .await
            .map_err(anyhow::Error::from)
        },
        async {
            loop {
                if let HostEvent::ConnectionRequest(request) = b_host.next_event().await? {
                    ensure!(
                        b_host.approve(request.request_id, true),
                        "Initial approval expired"
                    );
                    break Ok::<_, anyhow::Error>(());
                }
            }
        },
    )?;
    let mut original = session;
    let id = original.session_id().to_owned();
    println!("original_session {id}");
    let switch = original
        .switch_initiator()
        .context("Peer did not negotiate role switching")?;
    let issuer = a_host.switch_issuer();
    let (requested, reversed) = tokio::join!(
        switch.request(&issuer, |event| {
            if let Ok(json) = serde_json::to_string(&event) {
                println!("{json}");
            }
        }),
        accept(&b, &mut b_host, test.decline),
    );
    let reversed = reversed?;
    if test.decline {
        ensure!(
            matches!(requested, Err(SwitchError::Declined)),
            "The controller did not receive the rejection"
        );
        ensure!(
            original.next_frame().await.is_some(),
            "The original session stopped delivering frames"
        );
        println!("original_session_preserved {id}");
    } else {
        requested?;
        let mut reversed = reversed.context("New controller did not receive a session")?;
        let permissions = [
            Permission::View,
            Permission::Input,
            Permission::ClipboardRead,
            Permission::ClipboardWrite,
        ];
        ensure!(
            reversed.permissions() == permissions,
            "Unexpected reverse-session grants"
        );
        let new_id = reversed.session_id().to_owned();
        loop {
            match a_host.next_event().await? {
                HostEvent::ConnectionRequest(_) => {
                    bail!("Reverse session displayed a second approval prompt")
                }
                HostEvent::SessionStarted { session_id, .. } if session_id == new_id => break,
                _ => {}
            }
        }
        ensure!(
            original.wait_closed().await == "Closed(Normal)",
            "The original controller did not close normally"
        );
        loop {
            if let HostEvent::SessionEnded {
                session_id,
                reason_code,
                ..
            } = b_host.next_event().await?
                && session_id == id
            {
                ensure!(
                    reason_code == "normal",
                    "The original host did not close normally"
                );
                break;
            }
        }
        println!("reverse_session {new_id}");
        println!("original_session_closed {id}");
        reversed.close().await?;
    }
    original.close().await?;
    a_host.stop().await?;
    b_host.stop().await?;
    Ok(())
}

async fn accept(
    desk: &KubeDesk,
    host: &mut HostHandle,
    decline: bool,
) -> Result<Option<RemoteSession>> {
    let responder = host.switch_responder();
    let mut reversed = None;
    loop {
        let HostEvent::ControlSwitch(event) = host.next_event().await? else {
            continue;
        };
        match event.state {
            SwitchState::Incoming { .. } => {
                responder.answer(&event.session_id, event.request_id, !decline)?
            }
            SwitchState::Connecting => {
                let target = responder.take_target(&event.session_id, event.request_id)?;
                let result = desk.connect_switch(target).await;
                responder.connected(
                    &event.session_id,
                    event.request_id,
                    result
                        .as_ref()
                        .map(|session| session.session_id().to_owned())
                        .map_err(|error| *error),
                )?;
                reversed = Some(result?);
            }
            SwitchState::Completed { .. } => return Ok(reversed),
            SwitchState::Failed {
                reason: SwitchError::Declined,
            } if decline => return Ok(None),
            SwitchState::Failed { reason } => return Err(reason.into()),
            SwitchState::Requested => {}
        }
    }
}
