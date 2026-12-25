#![allow(dead_code)]

pub mod encode_failure;

use std::{
    sync::{
        Arc, Mutex,
        atomic::{AtomicUsize, Ordering},
    },
    time::Duration,
};

use async_trait::async_trait;
use bytes::Bytes;
use kd_capture::{CursorReader, CursorState, LogicalPoint, Point};
use kd_crypto::{DeviceIdentity, MemoryKnownPeers, PasswordParams, PasswordVerifier};
use kd_input::{HidUsage, InputInjector, MomentumPhase, MouseButton, ScrollPhase, ScrollUnit};
use kd_proto::v1::{PasswordKind, Permission};
use kd_session::{
    Result, Role,
    core::{ApprovalDecision, AuthPolicy, Password, SharedAuthPolicy},
    runtime::{
        ApprovalRequest, ExpectedPeer, HostDelegate, HostResources, PathPreference,
        RegistryEncoderFactory, SecureSession, SessionEnd, SessionIdentity, SessionInfo,
        ViewerDelegate, host_hello, viewer_hello,
    },
};
use kd_testkit::{MemoryOptions, memory_link_pair, pattern::PatternCapturer};

pub struct Pair {
    pub viewer: SecureSession,
    pub host: SecureSession,
    pub viewer_cache: MemoryKnownPeers,
}

pub async fn pair(options: MemoryOptions) -> Pair {
    let (viewer, host) = memory_link_pair(options).unwrap();
    pair_on(viewer, host, &mut MemoryKnownPeers::new()).await
}

pub async fn resumable_pair(options: MemoryOptions) -> Pair {
    let (viewer, host) = memory_link_pair(options).unwrap();
    establish_pair(viewer, host, &mut MemoryKnownPeers::new(), true).await
}

pub async fn pair_on(
    viewer: Box<dyn kd_transport::Link>,
    host: Box<dyn kd_transport::Link>,
    viewer_cache: &mut MemoryKnownPeers,
) -> Pair {
    establish_pair(viewer, host, viewer_cache, false).await
}

pub async fn establish_pair(
    viewer: Box<dyn kd_transport::Link>,
    host: Box<dyn kd_transport::Link>,
    viewer_cache: &mut MemoryKnownPeers,
    resumable: bool,
) -> Pair {
    let establish = async |link, role, identity, expected, peers: &mut MemoryKnownPeers| {
        if resumable {
            SecureSession::establish_resumable(
                link,
                role,
                identity,
                expected,
                peers,
                PathPreference::Relay,
            )
            .await
        } else {
            SecureSession::establish(link, role, identity, expected, peers).await
        }
    };
    let a = DeviceIdentity::from_seed([11; 32]);
    let b = DeviceIdentity::from_seed([22; 32]);
    let mut host_cache = MemoryKnownPeers::new();
    let (viewer, host) = tokio::join!(
        establish(
            viewer,
            Role::Controller,
            SessionIdentity {
                key: &a,
                id: "viewer-one",
                name: "Viewer One"
            },
            ExpectedPeer {
                id: "host-one",
                public_key: Some(b.public_identity())
            },
            viewer_cache
        ),
        establish(
            host,
            Role::Device,
            SessionIdentity {
                key: &b,
                id: "host-one",
                name: "Host One"
            },
            ExpectedPeer {
                id: "viewer-one",
                public_key: Some(a.public_identity())
            },
            &mut host_cache
        ),
    );
    Pair {
        viewer: viewer.unwrap(),
        host: host.unwrap(),
        viewer_cache: std::mem::take(viewer_cache),
    }
}

pub fn verifier(password: &[u8]) -> PasswordVerifier {
    PasswordVerifier::with_params(password, PasswordParams::new(64, 1, 1).unwrap()).unwrap()
}

pub fn policy(input: bool) -> SharedAuthPolicy {
    Arc::new(Mutex::new(AuthPolicy {
        fixed_password: Some(verifier(b"correct-password")),
        require_local_approval: false,
        permissions: if input {
            vec![Permission::View, Permission::Input]
        } else {
            vec![Permission::View]
        },
        ..Default::default()
    }))
}

#[derive(Default)]
pub struct Callbacks {
    pub requests: Mutex<Vec<ApprovalRequest>>,
    pub started: AtomicUsize,
    pub ended: AtomicUsize,
    pub refreshed: AtomicUsize,
    pub sas: Mutex<Vec<String>>,
    pub changed: AtomicUsize,
    pub end: Mutex<Option<SessionEnd>>,
}

#[derive(Clone)]
pub struct HostUi {
    pub callbacks: Arc<Callbacks>,
    pub allow: bool,
    pub delay: Duration,
}
impl Default for HostUi {
    fn default() -> Self {
        Self {
            callbacks: Arc::new(Callbacks::default()),
            allow: true,
            delay: Duration::ZERO,
        }
    }
}
#[async_trait(?Send)]
impl HostDelegate for HostUi {
    async fn approve(&self, request: ApprovalRequest) -> ApprovalDecision {
        let requested = request.requested_permissions.clone();
        self.callbacks.requests.lock().unwrap().push(request);
        tokio::time::sleep(self.delay).await;
        if self.allow {
            ApprovalDecision::Allow(requested)
        } else {
            ApprovalDecision::Deny
        }
    }
    async fn one_time_password_used(&self) {
        self.callbacks.refreshed.fetch_add(1, Ordering::SeqCst);
    }
    async fn session_started(&self, _: &SessionInfo, _: &[Permission]) {
        self.callbacks.started.fetch_add(1, Ordering::SeqCst);
    }
    async fn session_ended(&self, end: &SessionEnd) {
        self.callbacks.ended.fetch_add(1, Ordering::SeqCst);
        *self.callbacks.end.lock().unwrap() = Some(end.clone());
    }
}

pub struct ViewerUi {
    pub callbacks: Arc<Callbacks>,
    pub password: &'static [u8],
    pub kind: PasswordKind,
    pub approve_key_change: bool,
}
impl Default for ViewerUi {
    fn default() -> Self {
        Self {
            callbacks: Arc::new(Callbacks::default()),
            password: b"correct-password",
            kind: PasswordKind::Fixed,
            approve_key_change: false,
        }
    }
}
#[async_trait(?Send)]
impl ViewerDelegate for ViewerUi {
    async fn password(&self, offered: &[PasswordKind]) -> Option<Password> {
        let kind = if offered == [PasswordKind::Unspecified] {
            PasswordKind::Unspecified
        } else {
            self.kind
        };
        Some(Password::new(kind, self.password.to_vec()))
    }
    async fn show_sas(&self, info: &SessionInfo) {
        self.callbacks.sas.lock().unwrap().push(info.sas.clone());
    }
    async fn confirm_peer_key_changed(&self, _: &SessionInfo) -> bool {
        self.callbacks.changed.fetch_add(1, Ordering::SeqCst);
        self.approve_key_change
    }
}

pub async fn authenticate(
    pair: &mut Pair,
    policy: SharedAuthPolicy,
    host_ui: &HostUi,
    viewer_ui: &ViewerUi,
    requested: &[Permission],
) -> (
    Result<kd_session::runtime::SessionReady>,
    Result<kd_session::runtime::SessionReady>,
) {
    tokio::join!(
        pair.host
            .authenticate_host(host_hello(&RegistryEncoderFactory), policy, host_ui),
        pair.viewer
            .authenticate_viewer(viewer_hello(requested), viewer_ui, &mut pair.viewer_cache),
    )
}

#[derive(Clone, Debug, PartialEq)]
pub enum Action {
    Move(u64, f64, f64),
    RelativeMove(u64, i32, i32),
    SyncPointer,
    MoveGlobal(f64, f64),
    Button(MouseButton, bool),
    CancelButton(MouseButton, u32),
    Wheel(f64, f64, ScrollUnit),
    Scroll(f64, f64, Option<ScrollPhase>, Option<MomentumPhase>),
    Key(HidUsage, bool),
    Char(char, bool),
    Text(String),
    Release,
}

pub const FN_KEY: HidUsage = HidUsage(0x0001_0097);

pub struct FakeInput(pub Arc<Mutex<Vec<Action>>>);
impl InputInjector for FakeInput {
    fn mouse_move(&mut self, display: u64, x: f64, y: f64) -> kd_input::Result<()> {
        self.0.lock().unwrap().push(Action::Move(display, x, y));
        Ok(())
    }
    fn supports_relative_mouse(&self) -> bool {
        true
    }
    fn mouse_move_relative(&mut self, display: u64, dx: i32, dy: i32) -> kd_input::Result<()> {
        self.0
            .lock()
            .unwrap()
            .push(Action::RelativeMove(display, dx, dy));
        Ok(())
    }
    fn sync_pointer_position(&mut self) -> kd_input::Result<()> {
        self.0.lock().unwrap().push(Action::SyncPointer);
        Ok(())
    }
    fn mouse_move_workspace(&mut self, x: f64, y: f64) -> kd_input::Result<()> {
        self.0.lock().unwrap().push(Action::MoveGlobal(x, y));
        Ok(())
    }
    fn mouse_button(&mut self, button: MouseButton, down: bool) -> kd_input::Result<()> {
        self.0.lock().unwrap().push(Action::Button(button, down));
        Ok(())
    }
    fn cancel_app_view_button(&mut self, button: MouseButton, pid: u32) -> kd_input::Result<()> {
        self.0
            .lock()
            .unwrap()
            .push(Action::CancelButton(button, pid));
        Ok(())
    }
    fn mouse_wheel(&mut self, dx: f64, dy: f64, unit: ScrollUnit) -> kd_input::Result<()> {
        self.0.lock().unwrap().push(Action::Wheel(dx, dy, unit));
        Ok(())
    }
    fn scroll(
        &mut self,
        dx: f64,
        dy: f64,
        phase: Option<ScrollPhase>,
        momentum: Option<MomentumPhase>,
    ) -> kd_input::Result<()> {
        self.0
            .lock()
            .unwrap()
            .push(Action::Scroll(dx, dy, phase, momentum));
        Ok(())
    }
    fn key(&mut self, key: HidUsage, down: bool) -> kd_input::Result<()> {
        // Like the Windows injector, which has no virtual key for Fn.
        if key == FN_KEY {
            return Err(kd_input::InputError::UnsupportedKey(key));
        }
        self.0.lock().unwrap().push(Action::Key(key, down));
        Ok(())
    }
    fn key_char(&mut self, ch: char, down: bool) -> kd_input::Result<()> {
        self.0.lock().unwrap().push(Action::Char(ch, down));
        Ok(())
    }
    fn text(&mut self, text: &str) -> kd_input::Result<()> {
        self.0.lock().unwrap().push(Action::Text(text.into()));
        Ok(())
    }
    fn release_all(&mut self) -> kd_input::Result<()> {
        self.0.lock().unwrap().push(Action::Release);
        Ok(())
    }
}

pub fn fake_cursor() -> CursorState {
    let mut shape =
        kd_capture::CursorShape::new(2, 2, Point { x: 1, y: 1 }, Bytes::from(vec![255; 16]));
    shape.xor_mask = Some(Bytes::from_static(&[0, 1, 0, 0]));
    CursorState {
        shape,
        display_id: Some("pattern-display".into()),
        visible: true,
        position_pixels: Point { x: 17, y: 23 },
        position_points: LogicalPoint { x: 17.0, y: 23.0 },
    }
}

pub fn resources(actions: Arc<Mutex<Vec<Action>>>, width: u32, height: u32) -> HostResources {
    let rebuilt = actions.clone();
    HostResources {
        capturer: Box::new(PatternCapturer::new(width, height).unwrap()),
        cursor: CursorReader::fixed(fake_cursor()),
        input: Box::new(FakeInput(actions)),
        encoders: Box::new(RegistryEncoderFactory),
        rebuild_input: Box::new(move |geometry| {
            assert!(!geometry.is_empty());
            Ok(Box::new(FakeInput(rebuilt.clone())))
        }),
    }
}

/// Ends a test that hangs. A busy CI machine can pause every test for ten seconds.
pub const HANG_LIMIT: Duration = Duration::from_secs(60);

pub async fn wait_for(mut predicate: impl FnMut() -> bool) {
    tokio::time::timeout(HANG_LIMIT / 2, async {
        while !predicate() {
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    })
    .await
    .expect("condition did not become true");
}

pub async fn close_pair(pair: &mut Pair) {
    let (closed, remote) = tokio::join!(
        pair.viewer.close(kd_proto::v1::CloseReason::Normal),
        pair.host.recv_control()
    );
    closed.unwrap();
    remote.unwrap();
    tokio::join!(pair.viewer.shutdown(), pair.host.shutdown());
    assert_eq!(pair.viewer.active_tasks(), 0);
    assert_eq!(pair.host.active_tasks(), 0);
}
