//! Authorizations that outlive a lost connection.
//!
//! A controller whose connection was lost, such as a phone that was suspended for minutes, may come
//! back with the same key and continue without a password or local approval. A session that either
//! side ended on purpose stays ended. The records live in memory only.

use std::{
    cell::Cell,
    rc::Rc,
    sync::{Arc, Mutex},
    time::{Duration, SystemTime},
};

use kd_proto::v1::{Close, CloseReason, PasswordKind, Permission};
use kd_session::{
    SecureSession,
    runtime::{RecoveryHandle, SessionEnd},
};
use tokio::sync::watch;

use crate::SessionApproval;

/// How long an authorization is kept after the connection was lost.
const KEEP: Duration = Duration::from_secs(10 * 60);
/// How long a returning controller waits for its previous session to release the desktop.
const CLOSE_WAIT: Duration = Duration::from_secs(5);
/// Enough to tell returning controllers why their session ended. The oldest go first.
const CAPACITY: usize = 64;

type RecoveryId = [u8; 32];

/// What a session was allowed to do, and what that rested on.
#[derive(Clone, Debug)]
pub(crate) struct Authorization {
    pub permissions: Vec<Permission>,
    pub approval: SessionApproval,
    /// The kind of password the controller first signed in with, and when a fixed one was set. A
    /// continued session checks none, so whatever depends on the password goes by this.
    pub password: (Option<PasswordKind>, Option<SystemTime>),
    /// The Windows login whose user approved the session.
    pub login: Option<u64>,
    /// The service desktop helper that served the session.
    pub desktop: Option<u64>,
}

enum State {
    Live(Option<RecoveryHandle>),
    /// A returning controller is being authenticated.
    Claimed,
    Lost(SystemTime, Authorization),
    Ended(Close),
}

/// How a session was ended on purpose, and which controller had it disconnected.
pub(crate) fn ending(reason: CloseReason, disconnected_by: Option<String>) -> Close {
    Close {
        reason: reason as i32,
        disconnected_by,
    }
}

struct Entry {
    token: u64,
    /// The name of the session on this device.
    session: String,
    id: Option<RecoveryId>,
    /// The session this one continues. Its controller may not have learned the new identifier.
    previous: Option<RecoveryId>,
    controller: [u8; 32],
    /// The controller has to authenticate again, for example after a password change.
    revoked: bool,
    /// How the session has to end. It counts before that happens, and even if the connection is
    /// lost first.
    ending: Option<Close>,
    state: State,
}

impl Entry {
    fn end(&mut self, ending: &Close) {
        self.ending.get_or_insert_with(|| ending.clone());
    }
}

#[derive(Default)]
struct Entries {
    next: u64,
    list: Vec<Entry>,
}

impl Entries {
    fn get(&mut self, token: u64) -> Option<&mut Entry> {
        self.list.iter_mut().find(|entry| entry.token == token)
    }

    /// Whoever ends one session of a controller does not expect another one to come back.
    fn end_waiting(&mut self, controller: [u8; 32], ending: &Close) {
        for entry in &mut self.list {
            if entry.controller == controller
                && matches!(entry.state, State::Lost(..) | State::Claimed)
            {
                entry.end(ending);
            }
        }
    }
}

pub(crate) struct Registry {
    entries: Mutex<Entries>,
    changed: watch::Sender<()>,
}

impl Default for Registry {
    fn default() -> Self {
        Self {
            entries: Mutex::default(),
            changed: watch::channel(()).0,
        }
    }
}

/// The answer for a returning controller.
pub(crate) enum Claim {
    /// The authorization is set aside for this connection until the claim is dropped.
    Held(Claimed),
    /// The controller has to authenticate. Tells why the session it named cannot continue.
    Unavailable(CloseReason),
    /// The session was ended on purpose.
    Refused(Close),
}

/// Takes an authorization out of circulation, and puts it back unless a session continues it.
pub(crate) struct Claimed {
    registry: Arc<Registry>,
    token: u64,
    previous: Option<RecoveryId>,
    lost: Option<(SystemTime, Authorization)>,
}

impl Claimed {
    pub(crate) fn authorization(&self) -> &Authorization {
        &self.lost.as_ref().expect("claim in use").1
    }
}

impl Drop for Claimed {
    fn drop(&mut self) {
        if let Some((at, authorization)) = self.lost.take() {
            if let Some(entry) = self.registry.lock().get(self.token) {
                entry.state = State::Lost(at, authorization);
            }
            self.registry.changed.send_replace(());
        }
    }
}

/// What tells how a running session ended.
pub(crate) struct Observed {
    id: Option<RecoveryId>,
    recovery: Option<RecoveryHandle>,
    end: watch::Receiver<SessionEnd>,
    local_close: watch::Receiver<Option<CloseReason>>,
    login: Option<Rc<Cell<Option<u64>>>>,
}

impl Observed {
    pub(crate) fn new(session: &SecureSession, login: Option<Rc<Cell<Option<u64>>>>) -> Self {
        let recovery = session.recovery_handle();
        Self {
            id: recovery.as_ref().and_then(RecoveryHandle::id),
            recovery,
            end: session.ended(),
            local_close: session.local_close(),
            login,
        }
    }
}

/// A running session. Dropping it records how the session ended.
pub(crate) struct LiveSession {
    registry: Arc<Registry>,
    token: u64,
    session: Observed,
    pub authorization: Authorization,
}

impl LiveSession {
    /// How the session has to end, if that was decided while its controller was returning.
    pub(crate) fn ending(&self) -> Option<Close> {
        self.registry.lock().get(self.token)?.ending.clone()
    }
}

impl Drop for LiveSession {
    fn drop(&mut self) {
        let closed = *self.session.local_close.borrow();
        self.authorization.login = self.session.login.as_ref().and_then(|login| login.get());
        let state = match (&*self.session.end.borrow(), closed) {
            // The link can be dead already when this side closes the session.
            (SessionEnd::Disconnected(_), None) => {
                State::Lost(SystemTime::now(), self.authorization.clone())
            }
            (SessionEnd::DisconnectedBy(name), _) => {
                State::Ended(ending(CloseReason::DisconnectedByHost, Some(name.clone())))
            }
            (&SessionEnd::Closed(reason), _) | (_, Some(reason)) => {
                State::Ended(ending(reason, None))
            }
            (SessionEnd::Open, None) => State::Ended(ending(CloseReason::Unspecified, None)),
        };
        self.registry.finish(self.token, state, closed);
    }
}

impl Registry {
    fn lock(&self) -> std::sync::MutexGuard<'_, Entries> {
        self.entries.lock().expect("session records poisoned")
    }

    /// Records a session that has just been authorized. `continues` is the claim it was granted on.
    pub(crate) fn start(
        self: &Arc<Self>,
        continues: Option<Claimed>,
        name: &str,
        controller: [u8; 32],
        revoked: bool,
        session: Observed,
        authorization: Authorization,
    ) -> LiveSession {
        let mut entries = self.lock();
        let continued = continues.and_then(|mut claim| {
            claim.lost = None;
            let entry = entries.get(claim.token)?;
            entry.session = name.into();
            entry.previous = claim.previous.or(entry.id);
            entry.id = session.id;
            entry.state = State::Live(session.recovery.clone());
            Some(entry.token)
        });
        let token = continued.unwrap_or_else(|| {
            if entries.list.len() >= CAPACITY
                && let Some(oldest) = entries
                    .list
                    .iter()
                    .position(|entry| matches!(entry.state, State::Lost(..) | State::Ended(_)))
            {
                entries.list.remove(oldest);
            }
            entries.next += 1;
            let token = entries.next;
            entries.list.push(Entry {
                token,
                session: name.into(),
                id: session.id,
                previous: None,
                controller,
                revoked,
                ending: None,
                state: State::Live(session.recovery.clone()),
            });
            token
        });
        drop(entries);
        LiveSession {
            registry: self.clone(),
            token,
            session,
            authorization,
        }
    }

    fn finish(&self, token: u64, state: State, closed: Option<CloseReason>) {
        let mut entries = self.lock();
        if let Some(entry) = entries.get(token) {
            entry.state = state;
            let controller = entry.controller;
            if let State::Ended(ending) = &entry.state
                && let Some(CloseReason::DisconnectedByHost | CloseReason::EndedByPolicy) = closed
            {
                let ending = ending.clone();
                entries.end_waiting(controller, &ending);
            }
        }
        drop(entries);
        self.changed.send_replace(());
    }

    /// Requires every controller to authenticate again after its connection is lost.
    pub(crate) fn revoke_all(&self) {
        for entry in &mut self.lock().list {
            entry.revoked = true;
        }
    }

    /// Keeps a session from being continued, whether it still runs or has lost its connection.
    /// Closing a running one is up to the caller.
    pub(crate) fn end(&self, name: &str, ending: Close) {
        let mut entries = self.lock();
        if let Some(entry) = entries.list.iter_mut().find(|entry| entry.session == name) {
            entry.end(&ending);
            let controller = entry.controller;
            entries.end_waiting(controller, &ending);
        }
    }

    /// Does the same as [`Self::end`] for every session.
    pub(crate) fn end_all(&self, reason: CloseReason) {
        for entry in &mut self.lock().list {
            entry.end(&ending(reason, None));
        }
    }

    /// Looks up the session a controller names, or without a name its latest lost one. A named
    /// session that is still running here is closed first, so that the two never overlap.
    pub(crate) async fn claim(
        self: &Arc<Self>,
        controller: [u8; 32],
        named: &[u8],
    ) -> kd_session::Result<Claim> {
        let mut changes = self.changed.subscribe();
        tokio::time::timeout(CLOSE_WAIT, async {
            loop {
                changes.borrow_and_update();
                if let Some(claim) = self.try_claim(controller, named) {
                    return claim;
                }
                let _ = changes.changed().await;
            }
        })
        .await
        .map_err(|_| kd_session::Error::Timeout)
    }

    fn try_claim(self: &Arc<Self>, controller: [u8; 32], named: &[u8]) -> Option<Claim> {
        let named_id = RecoveryId::try_from(named).ok();
        let usable = |at: &SystemTime| at.elapsed().is_ok_and(|elapsed| elapsed < KEEP);
        let mut entries = self.lock();
        let entry = entries.list.iter_mut().rev().find(|entry| {
            entry.controller == controller
                && if named.is_empty() {
                    !entry.revoked
                        && entry.ending.is_none()
                        && matches!(&entry.state, State::Lost(at, _) if usable(at))
                } else {
                    named_id.is_some() && (entry.id == named_id || entry.previous == named_id)
                }
        });
        let Some(entry) = entry else {
            // Every session since this process started is on record, unless the list was full.
            let complete = entries.next == entries.list.len() as u64;
            return Some(Claim::Unavailable(if !named.is_empty() && complete {
                CloseReason::HostShutdown
            } else {
                CloseReason::Unspecified
            }));
        };
        if let Some(ending) = &entry.ending {
            return Some(Claim::Refused(ending.clone()));
        }
        match &entry.state {
            State::Live(recovery) => {
                if let Some(recovery) = recovery {
                    recovery.abort();
                }
                None
            }
            State::Claimed => None,
            State::Ended(ending) => Some(Claim::Refused(ending.clone())),
            State::Lost(..) if entry.revoked => Some(Claim::Unavailable(CloseReason::AuthFailed)),
            State::Lost(at, _) if !usable(at) => {
                Some(Claim::Unavailable(CloseReason::ConnectionLost))
            }
            State::Lost(at, authorization) => {
                let lost = Some((*at, authorization.clone()));
                entry.state = State::Claimed;
                Some(Claim::Held(Claimed {
                    registry: self.clone(),
                    token: entry.token,
                    previous: named_id,
                    lost,
                }))
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ServiceDesktopAccess;

    const PHONE: [u8; 32] = [1; 32];
    const LAPTOP: [u8; 32] = [2; 32];

    struct Session {
        live: Option<LiveSession>,
        end: watch::Sender<SessionEnd>,
        local_close: watch::Sender<Option<CloseReason>>,
    }

    impl Session {
        fn start(
            registry: &Arc<Registry>,
            controller: [u8; 32],
            id: u8,
            continues: Option<Claimed>,
        ) -> Self {
            let (end, ended) = watch::channel(SessionEnd::Open);
            let (local_close, local_closed) = watch::channel(None);
            let live = registry.start(
                continues,
                &id.to_string(),
                controller,
                false,
                Observed {
                    id: Some([id; 32]),
                    recovery: None,
                    end: ended,
                    local_close: local_closed,
                    login: None,
                },
                Authorization {
                    permissions: vec![Permission::View, Permission::Input],
                    approval: SessionApproval::User,
                    password: (None, None),
                    login: None,
                    desktop: None,
                },
            );
            Self {
                live: Some(live),
                end,
                local_close,
            }
        }

        fn lose_connection(&mut self) {
            self.end
                .send_replace(SessionEnd::Disconnected("timed out".into()));
            self.live = None;
        }

        /// The other side is unreachable, so it never confirms the close.
        fn close_here(&mut self, reason: CloseReason) {
            self.local_close.send_replace(Some(reason));
            self.lose_connection();
        }
    }

    fn unavailable(claim: Option<Claim>) -> CloseReason {
        match claim {
            Some(Claim::Unavailable(reason)) => reason,
            Some(Claim::Held(..)) => panic!("held"),
            Some(Claim::Refused(end)) => panic!("refused: {end:?}"),
            None => panic!("pending"),
        }
    }

    fn refused(claim: Option<Claim>) -> Close {
        match claim {
            Some(Claim::Refused(end)) => end,
            Some(Claim::Unavailable(reason)) => panic!("unavailable: {reason:?}"),
            Some(Claim::Held(..)) => panic!("held"),
            None => panic!("pending"),
        }
    }

    fn held(claim: Option<Claim>) -> Claimed {
        match claim {
            Some(Claim::Held(claim)) => claim,
            Some(Claim::Unavailable(reason)) => panic!("unavailable: {reason:?}"),
            Some(Claim::Refused(end)) => panic!("refused: {end:?}"),
            None => panic!("pending"),
        }
    }

    #[test]
    fn a_lost_session_continues_once_and_only_for_its_controller() {
        let registry = Arc::new(Registry::default());
        let mut session = Session::start(&registry, PHONE, 1, None);
        session
            .live
            .as_mut()
            .unwrap()
            .authorization
            .permissions
            .pop();
        session.lose_connection();

        unavailable(registry.try_claim(LAPTOP, &[1; 32]));
        unavailable(registry.try_claim(LAPTOP, &[]));

        // An attempt that fails before the session starts does not use up the authorization.
        drop(held(registry.try_claim(PHONE, &[1; 32])));
        let claim = held(registry.try_claim(PHONE, &[1; 32]));
        assert_eq!(claim.authorization().permissions, [Permission::View]);
        assert!(registry.try_claim(PHONE, &[1; 32]).is_none());
        unavailable(registry.try_claim(PHONE, &[]));

        let mut next = Session::start(&registry, PHONE, 2, Some(claim));
        unavailable(registry.try_claim(PHONE, &[]));
        next.lose_connection();
        // The controller may have missed that its first attempt succeeded.
        drop(held(registry.try_claim(PHONE, &[1; 32])));
        let claim = held(registry.try_claim(PHONE, &[2; 32]));
        let _next = Session::start(&registry, PHONE, 3, Some(claim));
        assert_eq!(registry.lock().list.len(), 1);
    }

    #[test]
    fn a_session_ended_on_purpose_stays_ended() {
        for reason in [CloseReason::DisconnectedByHost, CloseReason::EndedByPolicy] {
            let registry = Arc::new(Registry::default());
            let mut lost = Session::start(&registry, PHONE, 1, None);
            let mut other = Session::start(&registry, LAPTOP, 2, None);
            lost.lose_connection();
            other.lose_connection();
            Session::start(&registry, PHONE, 3, None).close_here(reason);
            for id in [1, 3] {
                assert_eq!(
                    refused(registry.try_claim(PHONE, &[id; 32])),
                    ending(reason, None)
                );
            }
            unavailable(registry.try_claim(PHONE, &[]));
            held(registry.try_claim(LAPTOP, &[2; 32]));
        }

        let registry = Arc::new(Registry::default());
        for (id, reason) in [(1, CloseReason::Normal), (2, CloseReason::IdleTimeout)] {
            let mut session = Session::start(&registry, PHONE, id, None);
            session.end.send_replace(SessionEnd::Closed(reason));
            session.live = None;
            assert_eq!(
                refused(registry.try_claim(PHONE, &[id; 32])),
                ending(reason, None)
            );
            unavailable(registry.try_claim(PHONE, &[]));
        }
    }

    #[test]
    fn ending_a_session_counts_even_if_its_connection_is_lost_first() {
        let reason = CloseReason::DisconnectedByHost;
        let by_laptop = ending(reason, Some("Laptop".into()));
        for (one, told) in [(true, by_laptop.clone()), (false, ending(reason, None))] {
            let end = |registry: &Registry| {
                if one {
                    registry.end("1", by_laptop.clone());
                } else {
                    registry.end_all(reason);
                }
            };
            // Still running, but the connection dies before the session is told.
            let registry = Arc::new(Registry::default());
            let mut session = Session::start(&registry, PHONE, 1, None);
            end(&registry);
            session.lose_connection();
            assert_eq!(refused(registry.try_claim(PHONE, &[1; 32])), told);
            unavailable(registry.try_claim(PHONE, &[]));

            // Lost already.
            let registry = Arc::new(Registry::default());
            Session::start(&registry, PHONE, 1, None).lose_connection();
            end(&registry);
            assert_eq!(refused(registry.try_claim(PHONE, &[1; 32])), told);

            // The controller is just returning.
            let registry = Arc::new(Registry::default());
            Session::start(&registry, PHONE, 1, None).lose_connection();
            let claim = held(registry.try_claim(PHONE, &[1; 32]));
            end(&registry);
            drop(claim);
            assert_eq!(refused(registry.try_claim(PHONE, &[1; 32])), told);

            // It has just returned.
            let registry = Arc::new(Registry::default());
            Session::start(&registry, PHONE, 1, None).lose_connection();
            let claim = held(registry.try_claim(PHONE, &[1; 32]));
            end(&registry);
            let mut next = Session::start(&registry, PHONE, 2, Some(claim));
            assert_eq!(next.live.as_ref().unwrap().ending(), Some(told.clone()));
            next.lose_connection();
            assert_eq!(refused(registry.try_claim(PHONE, &[2; 32])), told);
        }

        let registry = Arc::new(Registry::default());
        let mut other = Session::start(&registry, LAPTOP, 2, None);
        let _session = Session::start(&registry, PHONE, 1, None);
        registry.end("1", by_laptop);
        assert_eq!(other.live.as_ref().unwrap().ending(), None);
        other.lose_connection();
        held(registry.try_claim(LAPTOP, &[2; 32]));
    }

    #[test]
    fn a_new_password_or_the_end_of_hosting_withdraws_every_authorization() {
        let registry = Arc::new(Registry::default());
        let mut lost = Session::start(&registry, PHONE, 1, None);
        let mut running = Session::start(&registry, LAPTOP, 2, None);
        lost.lose_connection();
        let claim = held(registry.try_claim(PHONE, &[1; 32]));
        registry.revoke_all();
        drop(claim);
        running.lose_connection();
        for (controller, id) in [(PHONE, 1), (LAPTOP, 2)] {
            assert_eq!(
                unavailable(registry.try_claim(controller, &[id; 32])),
                CloseReason::AuthFailed
            );
            unavailable(registry.try_claim(controller, &[]));
        }

        let mut lost = Session::start(&registry, PHONE, 3, None);
        lost.lose_connection();
        registry.end_all(CloseReason::HostShutdown);
        assert_eq!(
            refused(registry.try_claim(PHONE, &[3; 32])),
            ending(CloseReason::HostShutdown, None)
        );
    }

    #[test]
    fn an_authorization_expires_and_an_unknown_session_means_a_restart() {
        let registry = Arc::new(Registry::default());
        Session::start(&registry, PHONE, 1, None).lose_connection();
        if let State::Lost(at, _) = &mut registry.lock().list[0].state {
            *at -= KEEP;
        }
        unavailable(registry.try_claim(PHONE, &[]));
        assert_eq!(
            unavailable(registry.try_claim(PHONE, &[1; 32])),
            CloseReason::ConnectionLost
        );
        assert_eq!(
            unavailable(registry.try_claim(PHONE, &[9; 32])),
            CloseReason::HostShutdown
        );

        for _ in 0..CAPACITY {
            Session::start(&registry, LAPTOP, 2, None).lose_connection();
        }
        assert_eq!(registry.lock().list.len(), CAPACITY);
        // The record may simply have been dropped, so there is nothing to tell for sure.
        assert_eq!(
            unavailable(registry.try_claim(PHONE, &[1; 32])),
            CloseReason::Unspecified
        );
    }

    #[tokio::test(start_paused = true)]
    async fn a_returning_controller_waits_for_its_previous_session_to_end() {
        let registry = Arc::new(Registry::default());
        let mut session = Session::start(&registry, PHONE, 1, None);
        assert!(matches!(
            registry.claim(PHONE, &[1; 32]).await,
            Err(kd_session::Error::Timeout)
        ));
        let (claim, ()) = tokio::join!(registry.claim(PHONE, &[1; 32]), async {
            tokio::time::sleep(Duration::from_secs(1)).await;
            session.lose_connection();
        });
        assert!(matches!(claim, Ok(Claim::Held(..))));
    }

    struct Desktops {
        host: crate::HostHandle,
        device: Arc<crate::Node>,
        controller: Arc<crate::Node>,
        /// Another controller of the same desktop.
        laptop: Arc<crate::Node>,
        /// Sessions that started (`true`) or ended on the device.
        changes: std::collections::VecDeque<(bool, String)>,
        _data: tempfile::TempDir,
    }

    type DesktopState = Rc<Cell<(u64, ServiceDesktopAccess)>>;

    /// A desktop that a background service attaches through its helper.
    fn service_desktop(state: DesktopState) -> crate::ServiceDesktop {
        crate::ServiceDesktop {
            state: Rc::new(move || state.get()),
            open: Rc::new(|_| {
                Box::pin(async {
                    Ok(crate::ServiceDesktopResources {
                        desktop: crate::pattern_resources()?,
                        clipboard: None,
                        #[cfg(feature = "audio")]
                        audio: kd_session::runtime::FeatureOptions::default().audio,
                        #[cfg(feature = "audio")]
                        audio_available: false,
                    })
                })
            }),
        }
    }

    impl Desktops {
        async fn new(service: Option<DesktopState>) -> Self {
            let data = tempfile::tempdir().unwrap();
            let node = |name| {
                crate::Node::new(crate::NodeConfig {
                    data_dir: Some(data.path().join(name)),
                    server: Some(String::new()),
                    listen: ([127, 0, 0, 1], 0).into(),
                    ..Default::default()
                })
                .unwrap()
            };
            let device = node("device");
            let config = crate::HostConfig {
                pattern: true,
                approval: crate::Approval::Prompt,
                ..Default::default()
            };
            let host = match service {
                Some(state) => {
                    device
                        .start_service_host(config, service_desktop(state), 12)
                        .await
                }
                None => device.host(config).await,
            }
            .unwrap();
            Self {
                host,
                device,
                controller: node("controller"),
                laptop: node("laptop"),
                changes: Default::default(),
                _data: data,
            }
        }

        fn options(permissions: &[Permission]) -> crate::ConnectConfig {
            crate::ConnectConfig {
                permissions: permissions.to_vec(),
                ..Default::default()
            }
        }

        /// Returns the session and whether somebody had to approve it.
        async fn connect(&mut self, permissions: &[Permission]) -> (crate::RemoteSession, bool) {
            self.connect_with(Self::options(permissions)).await
        }

        async fn connect_with(
            &mut self,
            options: crate::ConnectConfig,
        ) -> (crate::RemoteSession, bool) {
            self.connect_from(self.controller.clone(), options).await
        }

        async fn connect_from(
            &mut self,
            controller: Arc<crate::Node>,
            options: crate::ConnectConfig,
        ) -> (crate::RemoteSession, bool) {
            let connect = controller.connect_direct(
                self.device.local_addr().unwrap(),
                Some(self.device.public_key()),
                options,
            );
            tokio::pin!(connect);
            let mut approved = false;
            loop {
                tokio::select! {
                    session = &mut connect => return (session.unwrap(), approved),
                    event = self.host.next_event() => match event.unwrap() {
                        crate::HostEvent::ConnectionRequest(request) => {
                            approved = self.host.approve(request.request_id, true);
                        }
                        event => self.changes.extend(change(event)),
                    }
                }
            }
        }

        async fn reopen(
            &self,
            lost: &crate::RemoteSession,
            permissions: &[Permission],
        ) -> crate::Result<crate::RemoteSession> {
            let target = self.device.local_addr().unwrap().to_string();
            Box::pin(
                self.controller
                    .connect_unattended(&target, lost, Self::options(permissions)),
            )
            .await
        }

        async fn next_change(&mut self) -> (bool, String) {
            loop {
                if let Some(change) = self.changes.pop_front() {
                    return change;
                }
                let event = self.host.next_event().await.unwrap();
                assert!(!matches!(event, crate::HostEvent::ConnectionRequest(_)));
                self.changes.extend(change(event));
            }
        }
    }

    fn change(event: crate::HostEvent) -> Option<(bool, String)> {
        match event {
            crate::HostEvent::SessionStarted { session_id, .. } => Some((true, session_id)),
            crate::HostEvent::SessionEnded { session_id, .. } => Some((false, session_id)),
            _ => None,
        }
    }

    async fn local(test: impl Future<Output = ()>) {
        tokio::task::LocalSet::new()
            .run_until(tokio::time::timeout(Duration::from_secs(60), test))
            .await
            .unwrap();
    }

    fn not_resumable(result: crate::Result<crate::RemoteSession>) -> Close {
        match result {
            Err(crate::Error::Session(kd_session::Error::SessionNotResumable(end))) => end,
            Err(error) => panic!("{error}"),
            Ok(_) => panic!("the session continued"),
        }
    }

    #[tokio::test]
    async fn a_controller_that_returns_early_replaces_its_previous_session() {
        local(async {
            let permissions = [Permission::View, Permission::Chat];
            let mut desktops = Desktops::new(None).await;
            let (mut first, approved) = desktops.connect(&permissions).await;
            assert!(approved);
            let (true, original) = desktops.next_change().await else {
                panic!("no session")
            };

            first.abandon();
            let mut second = desktops.reopen(&first, &permissions).await.unwrap();
            assert_eq!(second.permissions(), permissions);
            assert_eq!(desktops.next_change().await, (false, original));
            assert!(desktops.next_change().await.0);

            second.abandon();
            desktops
                .host
                .set_password(Some("a new password".into()))
                .unwrap();
            assert_eq!(
                not_resumable(desktops.reopen(&second, &permissions).await),
                ending(CloseReason::AuthFailed, None)
            );
        })
        .await;
    }

    #[tokio::test]
    async fn several_lost_sessions_continue_each_with_its_own_permissions() {
        local(async {
            let mut desktops = Desktops::new(None).await;
            let wanted = [
                &[Permission::View, Permission::Input, Permission::Chat][..],
                &[Permission::Tunnel],
                &[Permission::View],
            ];
            let mut sessions = Vec::new();
            for permissions in wanted {
                let (session, approved) = desktops.connect(permissions).await;
                assert!(approved);
                assert_eq!(session.permissions(), permissions);
                sessions.push(session);
            }
            for session in &mut sessions {
                session.abandon();
            }
            let mut continued = Vec::new();
            for (session, permissions) in sessions.iter().zip(wanted).rev() {
                let session = desktops.reopen(session, permissions).await.unwrap();
                assert_eq!(session.permissions(), permissions);
                continued.push(session);
            }
            assert!(
                continued
                    .iter()
                    .all(|session| session.close_reason().is_none())
            );
        })
        .await;
    }

    #[tokio::test]
    async fn a_continued_session_still_goes_by_the_password_of_the_first_one() {
        local(async {
            let permissions = [Permission::View];
            let mut desktops = Desktops::new(None).await;
            for kind in [None, Some(PasswordKind::OneTime), Some(PasswordKind::Fixed)] {
                let password = match kind {
                    Some(PasswordKind::OneTime) => {
                        Some(desktops.host.refresh_one_time_password().unwrap())
                    }
                    Some(_) => {
                        let password = "a fixed password".to_owned();
                        desktops.host.set_password(Some(password.clone())).unwrap();
                        Some(password)
                    }
                    None => None,
                };
                let (mut session, _) = desktops
                    .connect_with(crate::ConnectConfig {
                        password,
                        ..Desktops::options(&permissions)
                    })
                    .await;
                for _ in 0..2 {
                    session.abandon();
                    session = desktops.reopen(&session, &permissions).await.unwrap();
                }
                session.abandon();
                let controller = desktops.controller.public_key();
                let claim = desktops
                    .device
                    .resumable
                    .claim(controller, &session.recovery_id().unwrap())
                    .await;
                let claim = held(claim.ok());
                let (checked, set_at) = claim.authorization().password;
                assert_eq!(checked, kind);
                assert_eq!(set_at.is_some(), kind == Some(PasswordKind::Fixed));
            }
        })
        .await;
    }

    #[tokio::test]
    async fn a_session_disconnected_on_the_device_cannot_return_by_itself() {
        local(async {
            let permissions = [Permission::View];
            let mut desktops = Desktops::new(None).await;
            let (mut session, _) = desktops.connect(&permissions).await;
            let (_, id) = desktops.next_change().await;
            session.abandon();
            assert!(desktops.host.disconnect_session(&id));
            assert_eq!(
                not_resumable(desktops.reopen(&session, &permissions).await),
                ending(CloseReason::DisconnectedByHost, None)
            );
            // A person who connects again is asked for approval as usual.
            assert!(desktops.connect(&permissions).await.1);
        })
        .await;
    }

    /// The number of a session on the desktop it controls, and whether it may disconnect others.
    async fn participant(session: &crate::RemoteSession) -> (u64, bool) {
        let mut changes = session.collaboration().unwrap().changes();
        let mut state = changes.latest();
        loop {
            if let Some(id) = state.self_id {
                return (id, state.can_disconnect.unwrap());
            }
            state = changes.changed().await.unwrap();
        }
    }

    #[cfg(all(feature = "screen", feature = "input"))]
    #[tokio::test]
    async fn a_continued_session_disconnects_others_only_if_it_began_with_the_fixed_password() {
        local(async {
            let permissions = [Permission::View, Permission::Input];
            let mut desktops = Desktops::new(None).await;
            let fixed = "a fixed password";
            desktops.host.set_password(Some(fixed.into())).unwrap();
            for allowed in [false, true] {
                let password = if allowed {
                    fixed.to_owned()
                } else {
                    desktops.host.refresh_one_time_password().unwrap()
                };
                let options = crate::ConnectConfig {
                    password: Some(password),
                    ..Desktops::options(&permissions)
                };
                let (mut session, _) = desktops.connect_with(options).await;
                assert_eq!(participant(&session).await.1, allowed);
                for _ in 0..2 {
                    session.abandon();
                    session = desktops.reopen(&session, &permissions).await.unwrap();
                    assert_eq!(participant(&session).await.1, allowed);
                }
                session.close().await.unwrap();
            }
        })
        .await;
    }

    #[cfg(all(feature = "screen", feature = "input"))]
    #[tokio::test]
    async fn a_session_that_another_controller_disconnects_cannot_return_by_itself() {
        local(async {
            let permissions = [Permission::View, Permission::Input];
            let mut desktops = Desktops::new(None).await;
            let fixed = "a fixed password";
            desktops.host.set_password(Some(fixed.into())).unwrap();
            let options = crate::ConnectConfig {
                password: Some(fixed.into()),
                account_display_name: Some("Laptop".into()),
                ..Desktops::options(&permissions)
            };
            let laptop = desktops.laptop.clone();
            let (laptop, _) = desktops.connect_from(laptop, options).await;
            let laptop = laptop.collaboration().unwrap();
            // The other controller is approved every time instead, which is much faster.
            desktops.host.set_password(None).unwrap();
            let by_laptop = ending(CloseReason::DisconnectedByHost, Some("Laptop".into()));

            for delay in [0, 1, 10, 40].map(Duration::from_millis) {
                // The connection is lost while the session is being disconnected.
                let (mut session, approved) = desktops.connect(&permissions).await;
                assert!(approved);
                let (target, _) = participant(&session).await;
                let (disconnected, ()) = tokio::join!(laptop.disconnect(target), async {
                    tokio::time::sleep(delay).await;
                    session.abandon();
                });
                disconnected.unwrap();
                assert_eq!(
                    not_resumable(desktops.reopen(&session, &permissions).await),
                    by_laptop
                );

                // The session is disconnected while it returns.
                let (mut session, approved) = desktops.connect(&permissions).await;
                assert!(approved);
                let (target, _) = participant(&session).await;
                session.abandon();
                let (reopened, disconnected) =
                    tokio::join!(desktops.reopen(&session, &permissions), async {
                        tokio::time::sleep(delay).await;
                        laptop.disconnect(target).await
                    });
                if disconnected.is_ok() {
                    assert_eq!(not_resumable(reopened), by_laptop);
                } else {
                    // It was back already.
                    let mut session = reopened.unwrap();
                    participant(&session).await;
                    session.close().await.unwrap();
                }
            }
        })
        .await;
    }

    #[tokio::test]
    async fn a_service_continues_a_session_on_the_same_desktop_even_if_it_was_locked() {
        local(async {
            let permissions = [Permission::View];
            let state = Rc::new(Cell::new((1, ServiceDesktopAccess::Interactive)));
            let mut desktops = Desktops::new(Some(state.clone())).await;
            let (mut session, approved) = desktops.connect(&permissions).await;
            assert!(approved);
            session.abandon();
            state.set((1, ServiceDesktopAccess::Locked));
            let mut session = desktops.reopen(&session, &permissions).await.unwrap();
            assert_eq!(session.permissions(), permissions);

            session.abandon();
            let starting = kd_proto::v1::DesktopUnavailable::HelperPending;
            state.set((1, ServiceDesktopAccess::Unavailable(starting)));
            assert!(matches!(
                desktops.reopen(&session, &permissions).await,
                Err(crate::Error::Session(kd_session::Error::DesktopUnavailable(reason)))
                    if reason == starting
            ));
            // Whoever approved the session may not be the one using the new desktop.
            state.set((2, ServiceDesktopAccess::Interactive));
            assert_eq!(
                not_resumable(desktops.reopen(&session, &permissions).await),
                ending(CloseReason::AuthFailed, None)
            );
        })
        .await;
    }

    #[tokio::test]
    async fn a_new_connection_continues_without_approval_unless_it_wants_more() {
        local(async {
            let mut desktops = Desktops::new(None).await;
            for (permissions, asks) in [
                (&[Permission::View][..], false),
                (&[Permission::View, Permission::Chat], true),
            ] {
                let (mut session, _) = desktops.connect(&[Permission::View]).await;
                let (_, id) = desktops.next_change().await;
                session.abandon();
                // Stands for the end of the recovery window.
                let controller = desktops.controller.public_key();
                let claim = desktops
                    .device
                    .resumable
                    .claim(controller, &session.recovery_id().unwrap())
                    .await;
                drop(claim.unwrap());
                assert_eq!(desktops.next_change().await, (false, id));
                let (mut session, approved) = desktops.connect(permissions).await;
                assert_eq!(
                    (approved, session.permissions()),
                    (asks, permissions.into())
                );
                assert!(desktops.next_change().await.0);
                session.close().await.unwrap();
                assert!(!desktops.next_change().await.0);
            }
        })
        .await;
    }
}
