#![cfg(feature = "screen")]

use std::{
    path::Path,
    sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    },
    time::Duration,
};

use kd_core::{
    Approval, CameraBackend, CameraDevice, CameraError, CameraHandle, CameraPhase, CameraState,
    CameraStream, ConnectConfig, HostConfig, HostHandle, HostPolicy, Node, NodeConfig, Permission,
    RemoteSession, SyntheticCamera,
    internal::kd_capture::{Frame, camera::Result as CameraResult},
};
use tokio::{task::LocalSet, time::timeout};

fn node(root: &Path, name: &str) -> Arc<Node> {
    Node::new(NodeConfig {
        data_dir: Some(root.join(name)),
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Default::default()
    })
    .unwrap()
}

#[derive(Default)]
struct Cameras {
    opens: AtomicUsize,
    active: Arc<AtomicUsize>,
}

#[async_trait::async_trait]
impl CameraBackend for Cameras {
    async fn list(&self) -> CameraResult<Vec<CameraDevice>> {
        SyntheticCamera.list().await
    }

    async fn open(&self, id: u32) -> CameraResult<Box<dyn CameraStream>> {
        self.opens.fetch_add(1, Ordering::SeqCst);
        match id {
            3 => Err(CameraError::Busy),
            4 => Err(CameraError::PermissionDenied),
            _ => {
                let frames = SyntheticCamera.open(id).await?;
                self.active.fetch_add(1, Ordering::SeqCst);
                Ok(Box::new(Tracked {
                    frames,
                    active: self.active.clone(),
                }))
            }
        }
    }
}

struct Tracked {
    frames: Box<dyn CameraStream>,
    active: Arc<AtomicUsize>,
}

#[async_trait::async_trait]
impl CameraStream for Tracked {
    async fn frame(&mut self) -> CameraResult<Frame> {
        self.frames.frame().await
    }
}
impl Drop for Tracked {
    fn drop(&mut self) {
        self.active.fetch_sub(1, Ordering::SeqCst);
    }
}

async fn host(node: &Arc<Node>, devices: Arc<Cameras>, allow_camera: bool) -> HostHandle {
    let mut permissions = vec![Permission::View];
    if allow_camera {
        permissions.push(Permission::Camera);
    }
    node.host(HostConfig {
        approval: Approval::Auto,
        pattern: true,
        policy: HostPolicy {
            permissions,
            ..Default::default()
        },
        assistance: kd_core::AssistanceOptions {
            camera: Some(devices),
            ..Default::default()
        },
        ..Default::default()
    })
    .await
    .unwrap()
}

async fn connect(viewer: &Arc<Node>, host: &Arc<Node>) -> RemoteSession {
    viewer
        .connect_direct(
            host.local_addr().unwrap(),
            None,
            ConnectConfig {
                permissions: vec![Permission::View, Permission::Camera],
                ..Default::default()
            },
        )
        .await
        .unwrap()
}

async fn state(camera: &CameraHandle, predicate: impl Fn(&CameraState) -> bool) -> CameraState {
    let mut states = camera.changes();
    let result = timeout(Duration::from_secs(5), states.wait_for(predicate))
        .await
        .unwrap_or_else(|_| panic!("camera state timed out: {:?}", camera.state()))
        .unwrap();
    *result
}

async fn first_frame(camera: &CameraHandle, device: u32) {
    let mut frames = camera.frames();
    let received = timeout(Duration::from_secs(5), frames.wait_for(Option::is_some))
        .await
        .unwrap()
        .unwrap();
    assert_eq!(received.as_ref().unwrap().display_id, u64::from(device));
}

#[tokio::test]
async fn each_open_and_switch_needs_consent_and_revocation_stops_video() {
    LocalSet::new()
        .run_until(async {
            let dirs = tempfile::tempdir().unwrap();
            let (host_node, viewer_node) = (node(dirs.path(), "host"), node(dirs.path(), "viewer"));
            let devices = Arc::new(Cameras::default());
            let mut host = host(&host_node, devices.clone(), true).await;
            let mut session = connect(&viewer_node, &host_node).await;
            let camera = session.features().camera().unwrap();
            let id = session.session_id();
            let local = host.features(id).unwrap().camera().unwrap();
            assert!(!host.host_security().allow_unattended_camera);
            assert!(!session.permissions().contains(&Permission::Camera));
            assert!(
                !host
                    .session_permissions(id)
                    .unwrap()
                    .contains(&Permission::Camera)
            );
            assert!(
                host.set_session_permissions(id, vec![Permission::View, Permission::Camera])
                    .is_err()
            );
            assert_eq!(camera.list().await.unwrap().len(), 2);
            assert_eq!(devices.opens.load(Ordering::SeqCst), 0);
            assert!(
                timeout(Duration::from_secs(5), session.next_frame())
                    .await
                    .unwrap()
                    .is_some()
            );

            camera.open(1).await.unwrap();
            let denied = state(&local, |state| state.phase == CameraPhase::AwaitingConsent).await;
            assert_eq!(devices.opens.load(Ordering::SeqCst), 0);
            assert!(camera.frames().borrow().is_none());
            local.answer(denied.id, false).unwrap();
            state(&camera, |state| state.error == Some(CameraError::Denied)).await;
            assert_eq!(devices.opens.load(Ordering::SeqCst), 0);
            assert!(local.answer(denied.id, true).is_err());

            camera.open(1).await.unwrap();
            let approved = state(&local, |state| {
                state.phase == CameraPhase::AwaitingConsent && state.id != denied.id
            })
            .await;
            assert!(local.answer(denied.id, true).is_err());
            local.answer(approved.id, true).unwrap();
            first_frame(&camera, 1).await;
            assert!(session.permissions().contains(&Permission::Camera));
            assert_eq!(devices.active.load(Ordering::SeqCst), 1);

            camera.switch(2).await.unwrap();
            let next = state(&local, |state| {
                state.phase == CameraPhase::AwaitingConsent && state.device_id == 2
            })
            .await;
            assert!(next.id > approved.id);
            assert_eq!(devices.active.load(Ordering::SeqCst), 0);
            assert!(camera.frames().borrow().is_none());
            local.answer(next.id, true).unwrap();
            first_frame(&camera, 2).await;
            let id = session.session_id();
            host.set_session_permissions(id, vec![Permission::View])
                .unwrap();
            assert!(
                !host
                    .session_permissions(id)
                    .unwrap()
                    .contains(&Permission::Camera)
            );
            state(&camera, |state| state.error == Some(CameraError::Revoked)).await;
            assert!(!session.permissions().contains(&Permission::Camera));
            assert!(camera.frames().borrow().is_none());
            assert_eq!(devices.active.load(Ordering::SeqCst), 0);
            assert!(
                timeout(Duration::from_secs(5), session.next_frame())
                    .await
                    .unwrap()
                    .is_some()
            );
            session.close().await.unwrap();
            host.stop().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn settings_lock_protects_unattended_access_and_turning_it_off_revokes_capture() {
    LocalSet::new()
        .run_until(async {
            let dirs = tempfile::tempdir().unwrap();
            let (host_node, viewer_node) = (node(dirs.path(), "host"), node(dirs.path(), "viewer"));
            let devices = Arc::new(Cameras::default());
            let mut host = host(&host_node, devices.clone(), true).await;
            host.set_settings_pin(Some("123456")).unwrap();
            host.lock_settings();
            let mut settings = host.host_security();
            settings.allow_unattended_camera = true;
            assert!(host.set_host_security(settings.clone()).is_err());
            host.unlock_settings("123456").unwrap();
            host.set_host_security(settings.clone()).unwrap();

            let mut session = connect(&viewer_node, &host_node).await;
            let camera = session.features().camera().unwrap();
            let local = host
                .features(session.session_id())
                .unwrap()
                .camera()
                .unwrap();
            assert!(!session.permissions().contains(&Permission::Camera));
            camera.open(1).await.unwrap();
            first_frame(&camera, 1).await;
            assert_eq!(local.state().phase, CameraPhase::Viewing);
            settings.allow_unattended_camera = false;
            host.set_host_security(settings).unwrap();
            state(&camera, |state| state.error == Some(CameraError::Revoked)).await;
            assert_eq!(devices.active.load(Ordering::SeqCst), 0);
            camera.open(1).await.unwrap();
            state(&local, |state| state.phase == CameraPhase::AwaitingConsent).await;
            camera.close().await.unwrap();
            session.close().await.unwrap();
            host.stop().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn disabled_policy_and_camera_failures_have_distinct_outcomes() {
    LocalSet::new()
        .run_until(async {
            let dirs = tempfile::tempdir().unwrap();
            let (host_node, viewer_node) = (node(dirs.path(), "host"), node(dirs.path(), "viewer"));
            let devices = Arc::new(Cameras::default());
            let mut disabled = host(&host_node, devices.clone(), false).await;
            let mut session = connect(&viewer_node, &host_node).await;
            let camera = session.features().camera().unwrap();
            assert_eq!(camera.list().await, Err(CameraError::PolicyDisabled));
            camera.open(1).await.unwrap();
            state(&camera, |state| {
                state.error == Some(CameraError::PolicyDisabled)
            })
            .await;
            assert_eq!(devices.opens.load(Ordering::SeqCst), 0);
            session.close().await.unwrap();
            disabled.stop().await.unwrap();

            let mut host = host(&host_node, devices.clone(), true).await;
            let mut session = connect(&viewer_node, &host_node).await;
            let camera = session.features().camera().unwrap();
            let local = host
                .features(session.session_id())
                .unwrap()
                .camera()
                .unwrap();
            let mut before = 0;
            for (device, failure) in [
                (3, CameraError::Busy),
                (4, CameraError::PermissionDenied),
                (99, CameraError::NotFound),
            ] {
                camera.open(device).await.unwrap();
                let request = state(&local, |state| {
                    state.phase == CameraPhase::AwaitingConsent && state.id > before
                })
                .await;
                local.answer(request.id, true).unwrap();
                before = request.id;
                state(&camera, |state| state.error == Some(failure)).await;
                assert!(camera.frames().borrow().is_none());
                assert!(!session.permissions().contains(&Permission::Camera));
            }
            session.close().await.unwrap();
            host.stop().await.unwrap();
        })
        .await;
}
