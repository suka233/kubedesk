use std::time::Duration;

use kd_proto::v1::{CloseReason, Permission, SessionMessage, session_message::Payload};
use tokio::time::Instant;

/// Recent controller activity in an authorized incoming session.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ActivityKind {
    Input,
    Clipboard,
    FileTransfer,
    Terminal,
}

#[derive(Default)]
pub(super) struct ActivityThrottle([Option<Instant>; 4]);
impl ActivityThrottle {
    pub fn allow(&mut self, kind: ActivityKind, now: Instant) -> bool {
        let slot = &mut self.0[kind as usize];
        if slot.is_some_and(|last| now.duration_since(last) < Duration::from_secs(1)) {
            return false;
        }
        *slot = Some(now);
        true
    }
}

pub(super) fn authorized_activity(
    message: &SessionMessage,
    grants: &[Permission],
) -> Option<ActivityKind> {
    use Payload::*;
    let (kind, permission) = match message.payload.as_ref()? {
        MouseMove(_) | MouseButton(_) | MouseWheel(_) | KeyEvent(_) | TextInput(_) => {
            (ActivityKind::Input, Permission::Input)
        }
        ClipboardOffer(_) | ClipboardData(_) => {
            (ActivityKind::Clipboard, Permission::ClipboardWrite)
        }
        ClipboardRequest(_) => (ActivityKind::Clipboard, Permission::ClipboardRead),
        ListDir(_) | Stat(_) | OpenRead(_) => (ActivityKind::FileTransfer, Permission::FileRead),
        OpenWrite(_)
        | FileChunk(_)
        | Mkdir(_)
        | Remove(_)
        | Rename(_)
        | FileConflictResolution(_) => (ActivityKind::FileTransfer, Permission::FileWrite),
        TermOpen(_) | TermData(_) | TermResize(_) => (ActivityKind::Terminal, Permission::Terminal),
        _ => return None,
    };
    grants.contains(&permission).then_some(kind)
}

// Bulk replies keep long downloads and terminal output visible without IPC per chunk.
pub(super) fn authorized_outgoing_activity(
    message: &SessionMessage,
    grants: &[Permission],
) -> Option<ActivityKind> {
    let (kind, permission) = match message.payload.as_ref()? {
        Payload::FileChunk(_) | Payload::FileDone(_) => {
            (ActivityKind::FileTransfer, Permission::FileRead)
        }
        Payload::ClipboardData(_) => (ActivityKind::Clipboard, Permission::ClipboardRead),
        Payload::TermData(_) => (ActivityKind::Terminal, Permission::Terminal),
        _ => return None,
    };
    grants.contains(&permission).then_some(kind)
}

pub(super) fn idle_activity(
    message: &SessionMessage,
    grants: &[Permission],
    outgoing: bool,
) -> bool {
    use Payload::*;
    let allowed = match message.payload.as_ref() {
        Some(ChatMessage(_)) => !outgoing && grants.contains(&Permission::Chat),
        Some(TunnelOpen(_) | TunnelResult(_)) => grants.contains(&Permission::Tunnel),
        Some(
            FileAck(_) | FileDone(_) | FileError(_) | FileConflict(_) | DirListing(_)
            | StatResult(_),
        ) => grants.contains(&Permission::FileRead) || grants.contains(&Permission::FileWrite),
        Some(TermExit(_)) => grants.contains(&Permission::Terminal),
        _ => false,
    };
    allowed
        || if outgoing {
            authorized_outgoing_activity(message, grants).is_some()
        } else {
            authorized_activity(message, grants).is_some()
        }
}

/// Health of the authenticated path, independent of frame delivery.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LinkHealth {
    Good,
    Stalled,
    Reconnecting,
}

/// Current link health and the transport's recovery round.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct LinkStatus {
    pub health: LinkHealth,
    pub attempt: Option<u32>,
}
impl LinkStatus {
    pub(super) fn observe(age: Duration, recovery: Option<&super::MigrationStatus>) -> Self {
        if let Some(status) = recovery.filter(|status| !status.connected) {
            Self {
                health: LinkHealth::Reconnecting,
                attempt: Some(status.attempt.max(1)),
            }
        } else {
            Self {
                health: if age >= Duration::from_secs(3) {
                    LinkHealth::Stalled
                } else {
                    LinkHealth::Good
                },
                attempt: None,
            }
        }
    }
}

pub(super) async fn monitor_link(
    session: std::sync::Arc<super::SecureSession>,
    status: tokio::sync::watch::Sender<LinkStatus>,
) {
    let mut tick = tokio::time::interval(Duration::from_millis(500));
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut migration = session.migration_status();
    let mut ended = session.ended();
    loop {
        if *ended.borrow() != super::SessionEnd::Open {
            return;
        }
        let recovery = migration.as_ref().map(|status| status.borrow().clone());
        let next = LinkStatus::observe(session.receive_age(), recovery.as_ref());
        if *status.borrow() != next {
            status.send_replace(next);
            let _ = session.events.send(super::SessionEvent::LinkStatus(next));
        }
        tokio::select! {
            _ = tick.tick() => {},
            _ = super::migration::next_status(&mut migration) => {},
            _ = ended.changed() => return,
        }
    }
}

pub(super) fn compatible_close(reason: CloseReason, supported: bool) -> CloseReason {
    match (supported, reason) {
        (
            false,
            CloseReason::DisconnectedByHost
            | CloseReason::HostShutdown
            | CloseReason::WindowsSessionEnded,
        ) => CloseReason::Normal,
        (false, CloseReason::EndedByPolicy) => CloseReason::PermissionDenied,
        _ => reason,
    }
}

#[derive(Default)]
pub(super) struct InputMonitor {
    failures: u8,
}
impl InputMonitor {
    pub fn injected(&mut self, succeeded: bool) {
        self.failures = if succeeded {
            0
        } else {
            self.failures.saturating_add(1)
        };
    }
    pub fn status(
        &mut self,
        platform: Option<kd_input::InputIssue>,
    ) -> kd_proto::v1::HostInputIssue {
        use kd_input::InputIssue as I;
        use kd_proto::v1::HostInputIssue as W;
        if platform.is_some() {
            self.failures = 0;
        }
        match platform {
            Some(I::AccessibilityMissing) => W::AccessibilityMissing,
            Some(I::SecureDesktop) => W::SecureDesktop,
            Some(I::ElevatedWindow) => W::ElevatedWindow,
            Some(I::InjectionFailed) => W::InjectionFailed,
            None if self.failures >= 3 => W::InjectionFailed,
            None => W::Ok,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn activity_is_authorized_and_throttled_per_kind() {
        let now = Instant::now();
        let mut throttle = ActivityThrottle::default();
        assert!(throttle.allow(ActivityKind::Input, now));
        for _ in 0..1000 {
            assert!(!throttle.allow(ActivityKind::Input, now + Duration::from_millis(999)));
        }
        assert!(throttle.allow(ActivityKind::Clipboard, now));
        assert!(throttle.allow(ActivityKind::Input, now + Duration::from_secs(1)));
        let event = SessionMessage {
            payload: Some(Payload::MouseMove(Default::default())),
        };
        assert_eq!(authorized_activity(&event, &[]), None);
        assert_eq!(
            authorized_activity(&event, &[Permission::Input]),
            Some(ActivityKind::Input)
        );
    }
    #[test]
    fn idle_clock_counts_authorized_features_but_never_video_or_keepalives() {
        for (payload, permission) in [
            (Payload::MouseMove(Default::default()), Permission::Input),
            (
                Payload::ClipboardOffer(Default::default()),
                Permission::ClipboardWrite,
            ),
            (
                Payload::OpenWrite(Default::default()),
                Permission::FileWrite,
            ),
            (Payload::TermData(Default::default()), Permission::Terminal),
            (Payload::TunnelOpen(Default::default()), Permission::Tunnel),
            (Payload::ChatMessage(Default::default()), Permission::Chat),
        ] {
            let message = SessionMessage {
                payload: Some(payload),
            };
            assert!(idle_activity(&message, &[permission], false));
            assert!(!idle_activity(&message, &[], false));
        }
        for payload in [
            Payload::VideoFrame(Default::default()),
            Payload::Ping(Default::default()),
            Payload::VideoFeedback(Default::default()),
        ] {
            assert!(!idle_activity(
                &SessionMessage {
                    payload: Some(payload)
                },
                &[Permission::View, Permission::Input],
                false
            ));
        }
        assert!(!idle_activity(
            &SessionMessage {
                payload: Some(Payload::ChatMessage(Default::default()))
            },
            &[Permission::Chat],
            true
        ));
    }
    #[test]
    fn bulk_download_activity_requires_its_directional_grant() {
        let message = SessionMessage {
            payload: Some(Payload::FileChunk(Default::default())),
        };
        assert_eq!(
            authorized_outgoing_activity(&message, &[Permission::FileWrite]),
            None
        );
        assert_eq!(
            authorized_outgoing_activity(&message, &[Permission::FileRead]),
            Some(ActivityKind::FileTransfer)
        );
        assert_eq!(authorized_activity(&message, &[Permission::FileRead]), None);
        assert_eq!(
            authorized_activity(&message, &[Permission::FileWrite]),
            Some(ActivityKind::FileTransfer)
        );
    }
    #[test]
    fn stalled_recovers_on_any_received_packet() {
        assert_eq!(
            LinkStatus::observe(Duration::from_secs(3), None).health,
            LinkHealth::Stalled
        );
        assert_eq!(
            LinkStatus::observe(Duration::ZERO, None).health,
            LinkHealth::Good
        );
    }
    #[test]
    fn older_peers_only_receive_existing_close_reasons() {
        assert_eq!(
            compatible_close(CloseReason::IdleTimeout, false),
            CloseReason::IdleTimeout
        );
        for reason in [
            CloseReason::DisconnectedByHost,
            CloseReason::HostShutdown,
            CloseReason::EndedByPolicy,
            CloseReason::WindowsSessionEnded,
        ] {
            assert_eq!(compatible_close(reason, true), reason);
            assert!((compatible_close(reason, false) as i32) <= CloseReason::InternalError as i32);
        }
    }
}
