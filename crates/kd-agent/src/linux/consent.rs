//! Presents an approval in the logged-in desktop when no panel is attached.

use async_trait::async_trait;
use std::{path::PathBuf, process::Stdio};
use tokio::{
    process::Command,
    sync::{Mutex, watch},
};

use crate::control::Fallback;

use super::session::Seat;

pub(super) struct Consent {
    executable: PathBuf,
    seats: watch::Receiver<Seat>,
    prompt: Mutex<()>,
}

impl Consent {
    pub fn new(executable: PathBuf, seats: watch::Receiver<Seat>) -> Self {
        Self {
            executable,
            seats,
            prompt: Mutex::new(()),
        }
    }
}

fn display_text(text: &str) -> String {
    text.chars()
        .filter(|ch| {
            !ch.is_control() && !matches!(*ch, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')
        })
        .take(160)
        .collect()
}

#[async_trait(?Send)]
impl Fallback for Consent {
    async fn approve(&self, request: kd_core::ApprovalRequest) -> bool {
        let Ok(_prompt) = self.prompt.try_lock() else {
            return false;
        };
        let mut seats = self.seats.clone();
        let seat = seats.borrow_and_update().clone();
        if !seat.interactive() {
            return false;
        }
        let Ok(desktop) = &seat.desktop else {
            return false;
        };
        // The dialog translates these keys for the desktop's language.
        let mut permissions: Vec<&str> = Vec::new();
        for permission in &request.requested_permissions {
            use kd_core::Permission::*;
            let key = match permission {
                View => "view",
                Input => "input",
                ClipboardRead | ClipboardWrite => "clipboard",
                FileRead | FileWrite => "file",
                Terminal => "terminal",
                Tunnel => "tunnel",
                Chat => "chat",
                Audio => "audio",
                Agent => "agent",
                Restart => "restart",
                Privacy => "privacy",
                Voice => "voice",
                Camera => "camera",
                Annotation => "annotation",
                Unspecified => continue,
            };
            if !permissions.contains(&key) {
                permissions.push(key);
            }
        }
        let permissions = permissions.join(",");
        let mut command = Command::from(desktop.command(&self.executable, None));
        let child = command
            .arg(if request.first_contact {
                "true"
            } else {
                "false"
            })
            .arg(display_text(&request.peer.name))
            .arg(display_text(&request.peer.id))
            .arg(display_text(&request.peer.fingerprint))
            .arg(display_text(&request.peer.sas))
            .arg(permissions)
            .stdin(Stdio::null())
            .kill_on_drop(true)
            .spawn();
        let mut child = match child {
            Ok(child) => child,
            Err(error) => {
                tracing::warn!(%error, "could not open desktop approval");
                return false;
            }
        };
        tokio::select! {
            biased;
            _ = seats.changed() => false,
            status = child.wait() => status.is_ok_and(|status| status.success()),
        }
    }

    async fn agent(&self, _: u64, _: String, _: serde_json::Value) -> bool {
        false
    }
}
