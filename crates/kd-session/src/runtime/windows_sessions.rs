//! Windows interactive desktop selection on an authenticated connection.

use std::{future::Future, pin::Pin, rc::Rc, sync::Arc, time::Duration};

use kd_proto::v1::{self as wire, Permission, windows_session_selector::Target};
use tokio::sync::watch;

use super::{FeatureAvailability, HostResources};
use crate::{Error, Result};

pub use wire::{
    WindowsSessionCandidate, WindowsSessionConnection, WindowsSessionKind, WindowsSessionPhase,
    WindowsSessionSelection, WindowsSessionStatus,
};

/// An optional initial Windows session preference.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum WindowsSessionSelector {
    /// The physical console, including its login screen.
    Console,
    /// An exact WTS session ID.
    Id(u32),
    /// A case-insensitive account name, optionally qualified with its domain.
    User(String),
}

impl std::str::FromStr for WindowsSessionSelector {
    type Err = &'static str;

    fn from_str(value: &str) -> std::result::Result<Self, Self::Err> {
        let value = value.trim();
        if value.is_empty() || value.len() > 512 || value.chars().any(char::is_control) {
            return Err("expected console, a Windows session number, or a username");
        }
        if value.eq_ignore_ascii_case("console") {
            Ok(Self::Console)
        } else if value.bytes().all(|byte| byte.is_ascii_digit()) {
            match value.parse() {
                Ok(id) if !matches!(id, 0 | u32::MAX) => Ok(Self::Id(id)),
                _ => Err("invalid Windows session number"),
            }
        } else {
            Ok(Self::User(value.into()))
        }
    }
}

impl WindowsSessionSelector {
    /// Resolves the preference against one inventory. Ambiguous names need a session ID.
    pub fn resolve<'a>(
        &self,
        candidates: &'a [WindowsSessionCandidate],
    ) -> std::result::Result<&'a WindowsSessionCandidate, WindowsSessionSelection> {
        if *self == Self::Console {
            let mut consoles = candidates
                .iter()
                .filter(|candidate| candidate.kind() == WindowsSessionKind::Console);
            let first = consoles
                .next()
                .ok_or(WindowsSessionSelection::Unavailable)?;
            return std::iter::once(first)
                .chain(consoles)
                .find(|candidate| selectable(candidate))
                .ok_or(WindowsSessionSelection::Disconnected);
        }
        let mut matches = candidates.iter().filter(|candidate| match self {
            Self::Console => unreachable!("console resolved above"),
            Self::Id(id) => *id == candidate.id,
            Self::User(user) => {
                let user = user.to_lowercase();
                let username = candidate.username.to_lowercase();
                !username.is_empty()
                    && (username == user
                        || (!user.contains('\\')
                            && username.rsplit('\\').next() == Some(user.as_str())))
            }
        });
        let candidate = matches.next().ok_or(WindowsSessionSelection::Unavailable)?;
        if matches.next().is_some() {
            return Err(WindowsSessionSelection::Unavailable);
        }
        if !selectable(candidate) {
            return Err(WindowsSessionSelection::Disconnected);
        }
        Ok(candidate)
    }

    pub(crate) fn from_wire(selector: &wire::WindowsSessionSelector) -> Result<Self> {
        match &selector.target {
            Some(Target::Console(true)) => Ok(Self::Console),
            Some(Target::Id(id)) if *id > 0 && *id < u32::MAX => Ok(Self::Id(*id)),
            Some(Target::Username(name))
                if !name.is_empty() && name.len() <= 512 && !name.chars().any(char::is_control) =>
            {
                Ok(Self::User(name.clone()))
            }
            _ => Err(Error::Protocol("invalid Windows session preference")),
        }
    }

    /// Sends the preference without requesting any pre-authentication desktop metadata.
    pub fn advertise(&self, hello: &mut wire::Hello) {
        hello.windows_session_hint = Some(wire::WindowsSessionSelector {
            target: Some(match self {
                Self::Console => Target::Console(true),
                Self::Id(id) => Target::Id(*id),
                Self::User(name) => Target::Username(name.clone()),
            }),
        });
    }
}

pub(crate) fn advertise(hello: &mut wire::Hello) {
    if let Some(capabilities) = hello.capabilities.as_mut() {
        capabilities
            .features
            .push(wire::Feature::WindowsSessions as i32);
    }
}

/// What a session that follows no login reports. Controllers wait for an active login,
/// and insist on the one they named, so they are given one that answers to it.
pub(super) fn detached_status(named: Option<&WindowsSessionSelector>) -> WindowsSessionStatus {
    let mut current = WindowsSessionCandidate {
        id: 1,
        key: 1,
        kind: WindowsSessionKind::Console as i32,
        connection: WindowsSessionConnection::Active as i32,
        ..Default::default()
    };
    match named {
        Some(WindowsSessionSelector::Id(id)) => current.id = *id,
        Some(WindowsSessionSelector::User(name)) => {
            current.username.clone_from(name);
            current.logon_time_ms = Some(0);
        }
        Some(WindowsSessionSelector::Console) | None => {}
    }
    WindowsSessionStatus {
        phase: WindowsSessionPhase::Active as i32,
        current: Some(current),
        input_epoch: 1,
        detached: true,
    }
}

/// Whether the session has a desktop that can be attached.
pub fn selectable(candidate: &WindowsSessionCandidate) -> bool {
    candidate.connection() == WindowsSessionConnection::Active
}

/// Whether an active candidate has a user on the physical console.
pub fn windows_console_user(candidate: &WindowsSessionCandidate) -> bool {
    selectable(candidate)
        && candidate.kind() == WindowsSessionKind::Console
        && !candidate.username.is_empty()
}

/// Picks a desktop for pre-authentication confirmation and for older controllers.
pub fn default_windows_session(
    candidates: &[WindowsSessionCandidate],
) -> Option<&WindowsSessionCandidate> {
    candidates
        .iter()
        .filter(|candidate| selectable(candidate))
        .min_by_key(|candidate| {
            (
                candidate.username.is_empty(),
                candidate.kind() != WindowsSessionKind::Console,
                candidate.id,
            )
        })
}

/// The selected login's state in a fresh inventory.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum WindowsLoginState {
    /// The same login is attached to a desktop.
    Active,
    /// The same login remains, but its client disconnected.
    Disconnected,
    /// The selected login ended or its WTS ID was recycled.
    Ended,
}

/// Tests the identity of a selected login independently of its connection state.
pub fn windows_login_state(
    selected: &WindowsSessionCandidate,
    candidates: &[WindowsSessionCandidate],
) -> WindowsLoginState {
    match candidates
        .iter()
        .find(|candidate| candidate.id == selected.id && candidate.key == selected.key)
    {
        Some(candidate) if selectable(candidate) => WindowsLoginState::Active,
        Some(_) => WindowsLoginState::Disconnected,
        None => WindowsLoginState::Ended,
    }
}

pub(super) fn validate_candidate(candidate: &WindowsSessionCandidate) -> Result<()> {
    if candidate.id == 0
        || candidate.id == u32::MAX
        || candidate.key == 0
        || candidate.kind() == WindowsSessionKind::Unspecified
        || candidate.connection() == WindowsSessionConnection::Unspecified
        || candidate.username.len() > 512
        || candidate.username.chars().any(char::is_control)
        || (candidate.username.is_empty()
            && (candidate.kind() != WindowsSessionKind::Console
                || candidate.logon_time_ms.is_some()))
        || (!candidate.username.is_empty() && candidate.logon_time_ms.is_none())
    {
        return Err(Error::Protocol("invalid Windows session candidate"));
    }
    Ok(())
}

pub(super) fn validate_inventory(candidates: &[WindowsSessionCandidate]) -> Result<()> {
    if candidates.len() > 256 {
        return Err(Error::Protocol("too many Windows sessions"));
    }
    for (i, candidate) in candidates.iter().enumerate() {
        validate_candidate(candidate)?;
        if candidates[..i]
            .iter()
            .any(|previous| previous.id == candidate.id || previous.key == candidate.key)
        {
            return Err(Error::Protocol("duplicate Windows session candidate"));
        }
    }
    Ok(())
}

/// Current inventory and binding as observed by the authenticated controller.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct WindowsSessions {
    /// The last complete inventory. An initial singleton appears in `current`.
    pub candidates: Vec<WindowsSessionCandidate>,
    /// The current phase and, once chosen, the selected Windows session.
    pub status: WindowsSessionStatus,
}

impl WindowsSessions {
    /// Current Windows session, including while disconnected.
    pub fn current(&self) -> Option<&WindowsSessionCandidate> {
        self.status.current.as_ref()
    }

    /// Iterates over the inventory, treating an initial singleton as an inventory of one.
    pub fn candidates(&self) -> &[WindowsSessionCandidate] {
        if self.candidates.is_empty() {
            self.current().map_or(&[], std::slice::from_ref)
        } else {
            &self.candidates
        }
    }
}

/// Owner-thread platform resources prepared for the selected desktop.
pub struct WindowsDesktop {
    /// Latest physical keyboard or mouse activity confirmed in this login.
    pub local_input: Option<watch::Receiver<Option<tokio::time::Instant>>>,
    /// Desktop capture, input, cursor and encoders.
    pub resources: HostResources,
    /// File, terminal, clipboard and voice resources for this user.
    pub user: Arc<dyn FeatureAvailability>,
    /// Annotation renderer in the selected login, when available.
    pub annotation: Option<Arc<dyn kd_assist::annotation::Overlay>>,
    /// Audio served by the selected desktop helper.
    #[cfg(feature = "audio")]
    pub audio: Arc<dyn super::AudioBackend>,
    /// System operations served by the selected desktop helper.
    #[cfg(feature = "assist")]
    pub system: Arc<dyn super::SystemBackend>,
    /// Workspace in the same interactive login.
    #[cfg(feature = "workspace")]
    pub workspace: Option<WindowsWorkspace>,
}

/// The selected login's workspace backend.
#[cfg(feature = "workspace")]
pub struct WindowsWorkspace {
    /// Runs workspace actions on the selected desktop.
    pub desktop: Box<dyn super::WorkspaceDesktop>,
    /// Window capture factory for the selected desktop.
    pub capture: Arc<super::WorkspaceCaptureFactory>,
    /// Retires the workspace if the user helper exits.
    pub available: watch::Receiver<bool>,
    /// Writes screenshots to the selected user's clipboard.
    pub screenshot: Arc<dyn super::WorkspaceScreenshotBackend>,
}

/// The Windows service integration. Called on the authenticated host's owner thread.
#[async_trait::async_trait(?Send)]
pub trait WindowsSessionHost {
    /// Advertises Windows desktop selection without including an inventory in Hello.
    fn advertise(&self, hello: &mut wire::Hello) {
        advertise(hello);
    }
    /// Enumerates interactive sessions. An error means the inventory is temporarily unknown.
    fn candidates(&self) -> Result<Vec<WindowsSessionCandidate>>;
    /// Authorizes and prepares resources pinned to this candidate's login identity.
    async fn activate(
        &self,
        candidate: &WindowsSessionCandidate,
        permissions: Vec<Permission>,
    ) -> std::result::Result<WindowsDesktop, WindowsSessionSelection>;
    /// Exposes attachment changes to local console interactions.
    fn current_desktop(&self, _candidate: Option<&WindowsSessionCandidate>) {}
    /// Updates the backend used for local end-of-session policy actions.
    #[cfg(feature = "assist")]
    fn current_system(&self, _system: Option<Arc<dyn super::SystemBackend>>) {}
}

pub(super) struct WindowsFeatures {
    pub epoch: u64,
    pub available: watch::Sender<bool>,
    pub user: Arc<dyn FeatureAvailability>,
    #[cfg(feature = "audio")]
    pub console_user: bool,
    #[cfg(feature = "audio")]
    pub audio: Arc<dyn super::AudioBackend>,
    #[cfg(feature = "assist")]
    pub system: Arc<dyn super::SystemBackend>,
    #[cfg(feature = "workspace")]
    pub screenshot: Option<Arc<dyn super::WorkspaceScreenshotBackend>>,
}

type Activation = std::result::Result<WindowsDesktop, WindowsSessionSelection>;
type Preparing = Pin<Box<dyn Future<Output = Activation>>>;

pub(super) enum HostWindowsEvent {
    Poll,
    DesktopFailed,
    Activated(u64, WindowsSessionCandidate, Box<Activation>),
}

pub(super) struct HostWindowsSessions {
    pub backend: Rc<dyn WindowsSessionHost>,
    pub negotiated: bool,
    pub inventory: Vec<WindowsSessionCandidate>,
    pub status: WindowsSessionStatus,
    pub inactive_resources: Option<super::host::SessionResources>,
    pub features: watch::Sender<Option<Arc<WindowsFeatures>>>,
    pub interval: tokio::time::Interval,
    pub announced: bool,
    pub retry_at: tokio::time::Instant,
    pending: Option<(u64, WindowsSessionCandidate, Preparing)>,
}

impl HostWindowsSessions {
    pub fn new(backend: Rc<dyn WindowsSessionHost>, negotiated: bool) -> Self {
        let mut interval = tokio::time::interval(Duration::from_millis(250));
        interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        Self {
            backend,
            negotiated,
            inventory: Vec::new(),
            status: WindowsSessionStatus {
                phase: WindowsSessionPhase::Choosing as i32,
                ..Default::default()
            },
            inactive_resources: None,
            features: watch::channel(None).0,
            interval,
            announced: false,
            retry_at: tokio::time::Instant::now(),
            pending: None,
        }
    }

    pub fn active(&self) -> bool {
        self.status.phase() == WindowsSessionPhase::Active
    }

    pub fn preparing(&self) -> bool {
        self.pending.is_some()
    }

    pub fn prepare(
        &mut self,
        id: u64,
        candidate: WindowsSessionCandidate,
        permissions: Vec<Permission>,
    ) {
        let backend = self.backend.clone();
        let target = candidate.clone();
        self.pending = Some((
            id,
            candidate,
            Box::pin(async move { backend.activate(&target, permissions).await }),
        ));
    }

    pub async fn next(&mut self) -> HostWindowsEvent {
        tokio::select! {
            _ = self.interval.tick() => HostWindowsEvent::Poll,
            event = async {
                match &mut self.pending {
                    Some((id, candidate, preparing)) => HostWindowsEvent::Activated(*id, candidate.clone(), Box::new(preparing.await)),
                    None => std::future::pending().await,
                }
            } => { self.pending = None; event }
        }
    }

    pub fn retire(&self) -> Option<Arc<WindowsFeatures>> {
        let retired = self.features.send_replace(None);
        if let Some(features) = &retired {
            features.available.send_replace(false);
        }
        retired
    }
}

impl Drop for HostWindowsSessions {
    fn drop(&mut self) {
        let _ = self.retire();
    }
}

#[cfg(test)]
pub(super) mod tests {
    use super::*;

    pub fn candidate(id: u32, kind: WindowsSessionKind, username: &str) -> WindowsSessionCandidate {
        WindowsSessionCandidate {
            id,
            key: u64::from(id),
            kind: kind as i32,
            connection: WindowsSessionConnection::Active as i32,
            username: username.into(),
            logon_time_ms: (!username.is_empty()).then_some(10),
        }
    }

    #[test]
    fn only_console() {
        let inventory = [candidate(1, WindowsSessionKind::Console, "")];
        assert_eq!(default_windows_session(&inventory), Some(&inventory[0]));
        assert_eq!(
            WindowsSessionSelector::Console.resolve(&inventory),
            Ok(&inventory[0])
        );
    }

    #[test]
    fn console_login_screen_and_active_rdp() {
        let inventory = [
            candidate(1, WindowsSessionKind::Console, ""),
            candidate(3, WindowsSessionKind::Rdp, "EXAMPLE\\Test"),
        ];
        assert_eq!(default_windows_session(&inventory), Some(&inventory[1]));
        assert_eq!(
            "test"
                .parse::<WindowsSessionSelector>()
                .unwrap()
                .resolve(&inventory),
            Ok(&inventory[1])
        );
    }

    #[test]
    fn multiple_rdp_and_ambiguous_user() {
        let inventory = [
            candidate(2, WindowsSessionKind::Rdp, "ONE\\Test"),
            candidate(3, WindowsSessionKind::Rdp, "TWO\\test"),
        ];
        assert_eq!(
            WindowsSessionSelector::Id(3).resolve(&inventory),
            Ok(&inventory[1])
        );
        assert_eq!(
            WindowsSessionSelector::User("test".into()).resolve(&inventory),
            Err(WindowsSessionSelection::Unavailable)
        );
        assert_eq!(
            WindowsSessionSelector::User("two\\TEST".into()).resolve(&inventory),
            Ok(&inventory[1])
        );
    }

    #[test]
    fn disconnected_is_visible_but_not_selectable() {
        let active = candidate(2, WindowsSessionKind::Rdp, "Test");
        let mut offline = active.clone();
        offline.connection = WindowsSessionConnection::Disconnected as i32;
        assert_eq!(
            windows_login_state(&active, std::slice::from_ref(&offline)),
            WindowsLoginState::Disconnected
        );
        assert_eq!(
            WindowsSessionSelector::Id(2).resolve(&[offline]),
            Err(WindowsSessionSelection::Disconnected)
        );
        assert_eq!(
            windows_login_state(&active, std::slice::from_ref(&active)),
            WindowsLoginState::Active
        );
    }

    #[test]
    fn logoff_or_id_reuse_retires_the_selection() {
        let selected = candidate(1, WindowsSessionKind::Console, "Test");
        assert_eq!(
            windows_login_state(&selected, &[]),
            WindowsLoginState::Ended
        );
        let mut reused = selected.clone();
        reused.key += 1;
        assert_eq!(
            windows_login_state(&selected, &[reused]),
            WindowsLoginState::Ended
        );
    }
}
