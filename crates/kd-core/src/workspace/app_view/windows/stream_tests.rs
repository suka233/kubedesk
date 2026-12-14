use std::{
    cell::Cell,
    rc::Rc,
    sync::{Arc, Mutex},
};

use kd_capture::{
    AppWindowCapture, CaptureOptions, Capturer, FrameReceiver, FrameSender, frame_channel,
};
use kd_session::{
    HostSession, ViewerSession,
    runtime::{
        advertise_app_view, advertise_app_view_multi, advertise_app_view_windows,
        advertise_multi_display, host_hello, viewer_hello,
    },
};
use kd_testkit::pattern::PatternCapturer;
use wire::{Permission, session_message::Payload};

use super::{
    tests::{OWNER, ax_window, stage, surface},
    *,
};

#[path = "../../../../../kd-session/tests/support/mod.rs"]
mod support;

const FIRST: Process = Process {
    pid: 49,
    started: 1,
};
const SECOND_WINDOW: u64 = 3;

struct WindowScan {
    owner: Process,
    window: u64,
    classification: WindowClassification,
    updates: WindowUpdates,
}

impl WindowScan {
    fn new(owner: Process, window: u64) -> Self {
        Self {
            owner,
            window,
            classification: WindowClassification::default(),
            updates: WindowUpdates::default(),
        }
    }

    fn scan(
        &mut self,
        stage: &DisplayInfo,
        quartz: &[DesktopWindow],
        placement: Outcome<()>,
    ) -> Outcome<()> {
        let mut ax = ax_window(self.window, false, true, Vec::new());
        ax.window.owner = self.owner;
        self.classification.placement_failed = placement.is_err();
        let live = self.classification.live_windows(
            Some(&self.updates),
            quartz,
            self.owner.pid,
            false,
            || Ok(quartz.to_vec()),
        )?;
        let publication = self.classification.publish(
            &self.updates,
            &live,
            self.owner.pid,
            (Instant::now(), Instant::now()),
            |classification| {
                Ok(inventory(
                    &[ax],
                    quartz,
                    stage,
                    self.owner.pid,
                    true,
                    |_| placement.is_ok(),
                    classification,
                ))
            },
        );
        placement.and(publication)
    }
}

#[derive(Clone)]
struct TestApp {
    owner: Process,
    updates: watch::Receiver<Vec<WindowInfo>>,
}

struct TestLease {
    app: TestApp,
    display: u32,
    _reservation: AppViewReservation,
    exited: watch::Sender<bool>,
}

impl AppViewLease for TestLease {
    fn target(&self) -> AppViewTarget {
        AppViewTarget {
            display: self.display,
            pid: self.app.owner.pid,
            process_started: Some(self.app.owner.started),
            app_name: format!("App {}", self.display),
        }
    }

    fn resize(&mut self, _: MatchWindowSize) -> Outcome<()> {
        Err(Code::Unsupported)
    }

    fn exited(&self) -> watch::Receiver<bool> {
        self.exited.subscribe()
    }

    fn window_changes(&self) -> Option<watch::Receiver<Vec<WindowInfo>>> {
        Some(self.app.updates.clone())
    }

    fn restore(&mut self) -> Outcome<()> {
        Ok(())
    }
}

struct TestBackend {
    apps: [TestApp; 2],
    focus: Rc<Cell<(u32, Option<u64>)>>,
}

#[async_trait(?Send)]
impl AppViewBackend for TestBackend {
    fn availability(&self) -> Code {
        Code::Success
    }

    async fn list(&self) -> Outcome<Vec<wire::WorkspaceApp>> {
        Ok((1..=2)
            .map(|id| wire::WorkspaceApp {
                id,
                name: format!("App {id}"),
                running: true,
                ..Default::default()
            })
            .collect())
    }

    fn knows_app(&self, id: u64) -> bool {
        (1..=2).contains(&id)
    }

    async fn start(
        &self,
        id: u64,
        _: MatchWindowSize,
        seamless: bool,
        _: AppViewStartWindows,
        _stage_limit: Option<(u32, u32)>,
        reservation: AppViewReservation,
    ) -> Outcome<Box<dyn AppViewLease>> {
        assert!(seamless);
        Ok(Box::new(TestLease {
            app: self.apps[id as usize - 1].clone(),
            display: id as u32,
            _reservation: reservation,
            exited: watch::channel(false).0,
        }))
    }

    fn changed(&self, _: Option<AppViewDisplay>) {}

    fn desktop_windows(&self) -> kd_capture::Result<Vec<DesktopWindow>> {
        Ok(Vec::new())
    }

    fn foreground(&self) -> Option<DesktopApplication> {
        Some(DesktopApplication {
            pid: self.focus.get().0,
            name: "App".into(),
        })
    }

    fn activate(&self, pid: u32) -> bool {
        self.focus.set((pid, None));
        true
    }

    fn raise_app_window(&self, target: &AppViewTarget, id: u64, _: Instant) -> bool {
        self.focus.set((target.pid, Some(id)));
        true
    }
}

struct TestCapture {
    desktop: PatternCapturer,
    stages: Arc<Mutex<[DisplayInfo; 2]>>,
    starts: Arc<Mutex<Vec<u64>>>,
    frames: Option<FrameSender>,
}

impl Capturer for TestCapture {
    fn displays(&self) -> kd_capture::Result<Vec<DisplayInfo>> {
        self.desktop.displays()
    }

    fn app_view_display_info(&self, id: u32) -> kd_capture::Result<DisplayInfo> {
        Ok(self.stages.lock().unwrap()[id as usize - 1].clone())
    }

    fn app_view_capture_factory(&self) -> Option<kd_capture::DisplayCaptureFactory> {
        let stages = self.stages.clone();
        let starts = self.starts.clone();
        Some(Box::new(move || {
            Box::new(Self {
                desktop: PatternCapturer::default(),
                stages,
                starts,
                frames: None,
            })
        }))
    }

    fn start(
        &mut self,
        display: &str,
        options: CaptureOptions,
    ) -> kd_capture::Result<FrameReceiver> {
        self.desktop.start(display, options)
    }

    fn stop(&mut self) -> kd_capture::Result<()> {
        self.frames = None;
        self.desktop.stop()
    }

    fn start_app_window(
        &mut self,
        region: &AppWindowCapture,
        _: CaptureOptions,
    ) -> kd_capture::Result<FrameReceiver> {
        self.starts.lock().unwrap().push(region.windows[0].id);
        let (frames, receiver) = frame_channel();
        self.frames = Some(frames);
        self.update_app_window(region)?;
        Ok(receiver)
    }

    fn update_app_window(&mut self, region: &AppWindowCapture) -> kd_capture::Result<()> {
        let pattern = PatternCapturer::new(region.pixels.0, region.pixels.1)?;
        self.frames.as_ref().unwrap().send(pattern.frame_at(0));
        Ok(())
    }
}

#[tokio::test]
async fn surviving_stream_accepts_focus_and_text_during_a_failed_move() {
    tokio::time::timeout(
        Duration::from_secs(20),
        tokio::task::LocalSet::new().run_until(async {
            use support::{Action, HostUi, ViewerUi};

            let mut first_stage = stage();
            first_stage.id = "stage-first".into();
            first_stage.position_points.x = 160.0;
            first_stage.position_pixels.x = 320;
            let second_stage = stage();
            let stages = Arc::new(Mutex::new([first_stage.clone(), second_stage.clone()]));
            let mut first_app = WindowScan::new(FIRST, 2);
            first_app
                .scan(&first_stage, &[surface(2, FIRST.pid, 0, 170.0)], Ok(()))
                .unwrap();
            let mut second_app = WindowScan::new(OWNER, SECOND_WINDOW);
            let mut quartz = [surface(SECOND_WINDOW, OWNER.pid, 0, 810.0)];
            second_app.scan(&second_stage, &quartz, Ok(())).unwrap();
            let focus = Rc::new(Cell::new((FIRST.pid, None)));
            let backend = TestBackend {
                apps: [&first_app, &second_app].map(|app| TestApp {
                    owner: app.owner,
                    updates: app.updates.windows.subscribe(),
                }),
                focus: focus.clone(),
            };
            let starts = Arc::default();
            let input = Arc::default();
            let mut resources = support::resources(Arc::clone(&input), 320, 180);
            resources.capturer = Box::new(TestCapture {
                desktop: PatternCapturer::default(),
                stages: stages.clone(),
                starts: Arc::clone(&starts),
                frames: None,
            });
            let mut pair = support::pair(Default::default()).await;
            let mut offer = host_hello(&*resources.encoders);
            advertise_multi_display(&mut offer);
            advertise_app_view(&mut offer);
            advertise_app_view_multi(&mut offer);
            advertise_app_view_windows(&mut offer);
            let mut request = viewer_hello(&[Permission::View, Permission::Input]);
            request.capabilities.as_mut().unwrap().codecs = vec![wire::Codec::Vp8 as i32];
            let host_ui = HostUi::default();
            let controller = ViewerUi::default();
            let (host_auth, viewer_auth) = tokio::join!(
                pair.host
                    .authenticate_host(offer, support::policy(true), &host_ui),
                pair.viewer
                    .authenticate_viewer(request, &controller, &mut pair.viewer_cache),
            );
            host_auth.unwrap();
            viewer_auth.unwrap();
            let (host, _) = HostSession::new(pair.host, resources, Box::new(host_ui)).unwrap();
            let (viewer, handle, _) = ViewerSession::new(pair.viewer).unwrap();
            let host = tokio::task::spawn_local(host.with_app_view(Box::new(backend)).run());
            let viewer = tokio::task::spawn_local(viewer.run());
            let size = MatchWindowSize {
                width: 1280,
                height: 800,
                max_width: 1280,
                max_height: 800,
                hi_dpi: true,
            };
            handle.list_app_view_apps().await.unwrap();
            let first = handle.start_app_view_windows(1, size).await.unwrap();
            let second = handle.start_app_view_windows(2, size).await.unwrap();
            let mut lists = handle.app_view_window_lists();
            let [first_stream, stream] = {
                let published = lists.wait_for(|lists| lists.len() == 2).await.unwrap();
                [first.app_view_id, second.app_view_id]
                    .map(|app| published[&app].windows[0].stream_id.unwrap())
            };
            handle
                .focus_app_view_display(Some(first_stream))
                .await
                .unwrap();
            support::wait_for(|| focus.get() == (FIRST.pid, Some(2))).await;
            handle.end_app_view_for(first.app_view_id).await.unwrap();
            handle.focus_app_view_display(None).await.unwrap();

            let mut moved_stage = second_stage;
            moved_stage.position_points.x = first_stage.position_points.x;
            moved_stage.position_pixels.x = first_stage.position_pixels.x;
            stages.lock().unwrap()[1] = moved_stage.clone();
            quartz[0].origin.x = 790.0;
            assert_eq!(
                second_app.scan(&moved_stage, &quartz, Err(Code::MoveFailed)),
                Err(Code::MoveFailed)
            );

            handle.focus_app_view_display(Some(stream)).await.unwrap();
            let text = "input during placement retry";
            handle
                .send_input(Payload::TextInput(wire::TextInput { text: text.into() }))
                .await
                .unwrap();
            support::wait_for(|| input.lock().unwrap().contains(&Action::Text(text.into()))).await;
            assert_eq!(focus.get(), (OWNER.pid, Some(SECOND_WINDOW)));
            let remaining = lists.wait_for(|lists| lists.len() == 1).await.unwrap();
            assert_eq!(
                remaining[&second.app_view_id].windows[0].stream_id,
                Some(stream)
            );
            drop(remaining);
            assert_eq!(handle.subscribed_displays(), [stream]);

            quartz[0].origin.x = 180.0;
            second_app.scan(&moved_stage, &quartz, Ok(())).unwrap();
            let recovered = lists
                .wait_for(|lists| lists[&second.app_view_id].windows[0].x_points == 20.0)
                .await
                .unwrap();
            assert_eq!(
                recovered[&second.app_view_id].windows[0].stream_id,
                Some(stream)
            );
            drop(recovered);
            assert_eq!(
                starts
                    .lock()
                    .unwrap()
                    .iter()
                    .filter(|&&id| id == SECOND_WINDOW)
                    .count(),
                1
            );

            second_app.scan(&moved_stage, &[], Ok(())).unwrap();
            lists
                .wait_for(|lists| lists[&second.app_view_id].windows.is_empty())
                .await
                .unwrap();
            assert!(!handle.subscribed_displays().contains(&stream));
            handle.end_app_view_for(second.app_view_id).await.unwrap();
            handle.close(wire::CloseReason::Normal).await.unwrap();
            host.await.unwrap().unwrap();
            viewer.await.unwrap().unwrap();
        }),
    )
    .await
    .unwrap();
}
