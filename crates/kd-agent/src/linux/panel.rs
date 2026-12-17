//! Authenticates Linux panel peers using the connected socket's kernel credentials.

use crate::{
    control::{self, Panel, PanelPeer},
    control_protocol::{Command, Failure},
};
use std::{io, path::Path, rc::Rc};
use tokio::{net::UnixStream, sync::watch, task::JoinSet};

use super::session::Seat;

fn authorized(peer: u32, seat_user: Option<u32>) -> bool {
    peer == 0 || seat_user == Some(peer)
}

fn allowed(command: &Command, administrator: bool, can_approve: bool) -> Result<(), Failure> {
    if matches!(command, Command::Approve { .. }) {
        return if can_approve {
            Ok(())
        } else {
            Err(Failure::new(
                "permission_denied",
                "Approval requires the unlocked console",
            ))
        };
    }
    if administrator
        || matches!(
            command,
            Command::CheckSettingsUnlocked | Command::Disconnect { .. }
        )
    {
        Ok(())
    } else {
        Err(Failure::new(
            "permission_denied",
            "Service settings require a local administrator",
        ))
    }
}

async fn serve_peer(
    stream: UnixStream,
    panel: Rc<Panel>,
    seats: watch::Receiver<Seat>,
) -> io::Result<()> {
    let uid = stream.peer_cred()?.uid();
    let login = seats.borrow().login.clone();
    if !authorized(uid, login.as_ref().map(|login| login.uid)) {
        return Err(io::ErrorKind::PermissionDenied.into());
    }
    let administrator = uid == 0
        || seats
            .borrow()
            .account
            .as_ref()
            .is_some_and(|user| user.uid == uid && user.administrator);
    let interactive = login
        .as_ref()
        .is_some_and(|login| login.uid == uid && login.user_session());
    let peer_seats = seats.clone();
    let valid = move || {
        if uid == 0 && !interactive {
            return true;
        }
        let seat = peer_seats.borrow();
        seat.login
            .as_ref()
            .zip(login.as_ref())
            .is_some_and(|(now, initial)| now.uid == uid && now.id == initial.id)
            && (uid == 0
                || administrator == seat.account.as_ref().is_some_and(|user| user.administrator))
    };
    panel
        .serve_peer(
            stream,
            PanelPeer {
                session: None,
                console_login: None,
                interactive,
                settings_read_only: !administrator,
                near_console: interactive,
                #[cfg(test)]
                display_console: None,
            },
            valid,
            move |command| {
                allowed(
                    command,
                    administrator,
                    interactive && seats.borrow().interactive(),
                )
            },
        )
        .await
}

pub(super) async fn serve(
    path: &Path,
    panel: Rc<Panel>,
    seats: watch::Receiver<Seat>,
) -> io::Result<()> {
    let listener = control::bind_unix(path, 0, 0o666)?;
    struct Socket<'a>(&'a Path);
    impl Drop for Socket<'_> {
        fn drop(&mut self) {
            let _ = std::fs::remove_file(self.0);
        }
    }
    let _socket = Socket(path);
    let mut peers = JoinSet::new();
    loop {
        tokio::select! {
            accepted = listener.accept(), if peers.len() < 16 => {
                let (stream, _) = accepted?;
                peers.spawn_local(serve_peer(stream, panel.clone(), seats.clone()));
            }
            _ = peers.join_next(), if !peers.is_empty() => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_root_and_current_seat_user_enter() {
        assert!(authorized(0, None));
        assert!(authorized(42, Some(42)));
        assert!(!authorized(42, None));
        assert!(!authorized(43, Some(42)));
    }

    #[test]
    fn only_administrators_change_settings_and_only_the_console_approves() {
        let command = Command::SetPassword { password: None };
        assert!(allowed(&command, true, false).is_ok());
        assert!(allowed(&command, false, true).is_err());
        let drm_capture = Command::DrmCapture { enabled: true };
        assert!(allowed(&drm_capture, true, false).is_ok());
        assert!(allowed(&drm_capture, false, true).is_err());
        let approval = Command::Approve {
            id: "example".into(),
            permissions: None,
        };
        assert!(allowed(&approval, false, true).is_ok());
        assert!(allowed(&approval, true, false).is_err());
    }
}
