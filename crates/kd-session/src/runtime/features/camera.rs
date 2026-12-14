use super::*;
use kd_capture::camera::{
    CameraBackend, CameraDevice, CameraError as Failure, CameraResolution, CameraStream, MAX_FPS,
    MAX_HEIGHT, MAX_WIDTH, Result as CameraResult,
};
use kd_codec::{CodecKind, EncodedPacket, EncoderConfig};
use serde::{Deserialize, Serialize};
use std::time::{Duration, Instant};
use tokio::{sync::oneshot, time::timeout};
use wire::{CameraPhase as WirePhase, camera_request::Action};

use super::super::codec_worker::{SessionCodec, codec_timeout};

const CONSENT_TIMEOUT: Duration = Duration::from_secs(30);
const DEVICE_TIMEOUT: Duration = Duration::from_secs(40);
const FRAME_TIMEOUT: Duration = Duration::from_secs(5);
const IO_TIMEOUT: Duration = Duration::from_secs(3);
const MAX_DEVICES: usize = 64;
const MAX_RESOLUTIONS: usize = 256;
const MAX_PACKET: usize = 1024 * 1024;

/// Live administrator and local authorization limits for one incoming session.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct CameraPolicy {
    /// The effective policy allows camera operations for this controller.
    pub allowed: bool,
    /// The session authenticated unattended and local settings allow automatic opens.
    pub unattended: bool,
}

/// Camera activity from the perspective of the local endpoint.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CameraPhase {
    /// No request or capture is active. The last failure may be available.
    #[default]
    Idle,
    /// The controller is opening a camera stream.
    Requesting,
    /// The host is waiting for an answer from its local user.
    AwaitingConsent,
    /// Consent was obtained and the operating system is opening the camera.
    Starting,
    /// The camera is being viewed.
    Viewing,
}

/// One session's camera state, including the ID needed to answer a local prompt.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct CameraState {
    pub id: u64,
    pub device_id: u32,
    pub phase: CameraPhase,
    pub error: Option<Failure>,
}

struct Active {
    answer: Option<oneshot::Sender<bool>>,
    stop: watch::Sender<bool>,
    finished: watch::Receiver<bool>,
    prompt: Option<Prompt>,
}

struct Prompt(Arc<std::sync::atomic::AtomicUsize>);
impl Prompt {
    fn new(count: Arc<std::sync::atomic::AtomicUsize>) -> Self {
        count.fetch_add(1, Ordering::AcqRel);
        Self(count)
    }
}
impl Drop for Prompt {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::AcqRel);
    }
}

pub(super) struct CameraControl {
    active: Mutex<Option<Active>>,
    manual_only: AtomicBool,
    next: AtomicU64,
    operations: tokio::sync::Mutex<()>,
    state: watch::Sender<CameraState>,
    frames: watch::Sender<Option<Arc<super::super::PresentedFrame>>>,
}
impl Default for CameraControl {
    fn default() -> Self {
        Self {
            active: Mutex::new(None),
            manual_only: AtomicBool::new(false),
            next: AtomicU64::new(1),
            operations: tokio::sync::Mutex::new(()),
            state: watch::channel(CameraState::default()).0,
            frames: watch::channel(None).0,
        }
    }
}

/// Video-only camera controls on a negotiated authenticated desktop session.
#[derive(Clone)]
pub struct CameraHandle(Arc<Context>);
impl CameraHandle {
    pub(super) fn new(ctx: &Arc<Context>) -> Option<Self> {
        let negotiated = &ctx.session.ready()?.negotiated;
        (negotiated.features.contains(&wire::Feature::Camera)
            && negotiated.channels.contains(&wire::ChannelKind::Camera)
            && (ctx.session.info().role == Role::Controller || ctx.options.camera_policy.is_some()))
        .then(|| Self(ctx.clone()))
    }

    /// Current camera state on this endpoint.
    pub fn state(&self) -> CameraState {
        *self.0.camera.state.borrow()
    }

    /// Watches camera requests, state changes and termination.
    pub fn changes(&self) -> watch::Receiver<CameraState> {
        self.0.camera.state.subscribe()
    }

    /// Latest decoded camera frame, cleared when the current stream ends.
    pub fn frames(&self) -> watch::Receiver<Option<Arc<super::super::PresentedFrame>>> {
        self.0.camera.frames.subscribe()
    }

    /// Lists devices without opening capture on the host.
    pub async fn list(&self) -> CameraResult<Vec<CameraDevice>> {
        let ctx = &self.0;
        viewer(ctx)?;
        timeout(IO_TIMEOUT, async {
            let (send, mut receive) = ctx
                .session
                .open_channel(ChannelKind::Camera)
                .await
                .map_err(|_| Failure::Unavailable)?;
            request(&send, Action::List(true)).await?;
            let reply = read_reply(&mut receive).await?;
            let failure = decode_failure(reply.failure)?;
            if let Some(error) = failure {
                return Err(error);
            }
            if reply.phase != WirePhase::Listed as i32 || reply.devices.len() > MAX_DEVICES {
                return Err(Failure::Failed);
            }
            reply
                .devices
                .into_iter()
                .map(|item| {
                    if item.id == 0
                        || item.name.len() > 1024
                        || item.resolutions.len() > MAX_RESOLUTIONS
                    {
                        return Err(Failure::Failed);
                    }
                    Ok(CameraDevice {
                        id: item.id,
                        name: item.name,
                        resolutions: item
                            .resolutions
                            .into_iter()
                            .map(|size| CameraResolution {
                                width: size.width,
                                height: size.height,
                            })
                            .collect(),
                    })
                })
                .collect()
        })
        .await
        .map_err(|_| Failure::Timeout)?
    }

    /// Requests a camera. Its asynchronous outcome is delivered through `changes()`.
    pub async fn open(&self, device_id: u32) -> CameraResult<()> {
        let _operation = self.0.camera.operations.lock().await;
        self.start(device_id)
    }

    /// Stops the current camera before requesting fresh consent for another device.
    pub async fn switch(&self, device_id: u32) -> CameraResult<()> {
        let _operation = self.0.camera.operations.lock().await;
        viewer(&self.0)?;
        self.stop().await?;
        self.start(device_id)
    }

    /// Ends the current view on either endpoint. A host stop also cancels consent.
    pub async fn close(&self) -> CameraResult<()> {
        let _operation = self.0.camera.operations.lock().await;
        if self.0.session.info().role == Role::Device {
            self.0.camera.manual_only.store(true, Ordering::Release);
        }
        self.stop().await
    }

    /// Allows or denies the exact request that is awaiting consent on the host.
    pub fn answer(&self, request_id: u64, allow: bool) -> CameraResult<()> {
        if self.0.session.info().role != Role::Device {
            return Err(Failure::Unavailable);
        }
        let mut active = self.0.camera.active.lock().expect("camera state poisoned");
        let state = self.state();
        if state.id != request_id || state.phase != CameraPhase::AwaitingConsent {
            return Err(Failure::Unavailable);
        }
        let stream = active.as_mut().ok_or(Failure::Unavailable)?;
        if *stream.stop.borrow() {
            return Err(Failure::Revoked);
        }
        stream
            .answer
            .take()
            .ok_or(Failure::Unavailable)?
            .send(allow)
            .map_err(|_| Failure::Unavailable)
    }

    /// Immediately revokes a running or pending host request.
    pub fn revoke(&self) {
        if self.0.session.info().role == Role::Device {
            self.cancel();
        }
    }

    async fn stop(&self) -> CameraResult<()> {
        if let Some(mut finished) = self.cancel() {
            timeout(
                IO_TIMEOUT + IO_TIMEOUT,
                finished.wait_for(|finished| *finished),
            )
            .await
            .map_err(|_| Failure::Timeout)?
            .map_err(|_| Failure::Unavailable)?;
            if self.0.session.info().role == Role::Controller
                && self.state().error == Some(Failure::Timeout)
            {
                return Err(Failure::Timeout);
            }
        }
        Ok(())
    }

    fn cancel(&self) -> Option<watch::Receiver<bool>> {
        let ctx = &self.0;
        let active = ctx.camera.active.lock().expect("camera state poisoned");
        let stream = active.as_ref()?;
        if ctx.session.info().role == Role::Device {
            // A local stop must not be undone by a peer immediately opening again.
            ctx.camera.manual_only.store(true, Ordering::Release);
        }
        stream.stop.send_replace(true);
        ctx.session.set_camera_grant(false);
        ctx.camera.frames.send_replace(None);
        Some(stream.finished.clone())
    }

    fn start(&self, device_id: u32) -> CameraResult<()> {
        let ctx = &self.0;
        viewer(ctx)?;
        let (running, mut stop) =
            Running::reserve(ctx.clone(), device_id, None, CameraPhase::Requesting)?;
        ctx.spawn(async move {
            let result = tokio::select! {
                biased;
                _ = stopped(&mut stop) => Ok(()),
                streams = timeout(IO_TIMEOUT, running.ctx.session.open_channel(ChannelKind::Camera)) => {
                    match streams {
                        Ok(Ok((send, mut receive))) => run_viewer(&running, &send, &mut receive, &mut stop).await,
                        Ok(Err(_)) => Err(Failure::Unavailable),
                        Err(_) => Err(Failure::Timeout),
                    }
                },
            };
            running.complete(result.err());
            Ok(())
        }).map_err(|_| Failure::Unavailable)
    }
}

fn viewer(ctx: &Context) -> CameraResult<()> {
    if ctx.session.info().role != Role::Controller || ctx.session.end() != SessionEnd::Open {
        return Err(Failure::Unavailable);
    }
    Ok(())
}

struct Running {
    ctx: Arc<Context>,
    id: u64,
    device_id: u32,
    finished: watch::Sender<bool>,
    error: Option<Failure>,
}

impl Running {
    fn reserve(
        ctx: Arc<Context>,
        device_id: u32,
        answer: Option<oneshot::Sender<bool>>,
        phase: CameraPhase,
    ) -> CameraResult<(Self, watch::Receiver<bool>)> {
        let camera = &ctx.camera;
        let mut active = camera.active.lock().expect("camera state poisoned");
        if active.is_some() {
            return Err(Failure::Busy);
        }
        if ctx.session.is_closing() {
            return Err(Failure::Unavailable);
        }
        let id = camera.next.fetch_add(1, Ordering::Relaxed);
        let (stop, stopped) = watch::channel(false);
        let (done, finished) = watch::channel(false);
        let prompt = (ctx.session.info().role == Role::Device)
            .then(|| Prompt::new(ctx.options.camera_prompts.clone()));
        *active = Some(Active {
            answer,
            stop,
            finished,
            prompt,
        });
        camera.state.send_replace(CameraState {
            id,
            device_id,
            phase,
            error: None,
        });
        drop(active);
        Ok((
            Self {
                ctx,
                id,
                device_id,
                finished: done,
                error: Some(Failure::Unavailable),
            },
            stopped,
        ))
    }

    fn set_phase(&self, phase: CameraPhase) -> CameraResult<()> {
        let camera = &self.ctx.camera;
        let mut active = camera.active.lock().expect("camera state poisoned");
        let stream = active.as_mut().ok_or(Failure::Revoked)?;
        if *stream.stop.borrow() || self.ctx.session.is_closing() {
            return Err(Failure::Revoked);
        }
        if phase == CameraPhase::Viewing {
            drop(stream.prompt.take());
        }
        self.ctx
            .session
            .set_camera_grant(phase == CameraPhase::Viewing);
        camera.state.send_replace(CameraState {
            id: self.id,
            device_id: self.device_id,
            phase,
            error: None,
        });
        Ok(())
    }

    fn show(&self, frame: super::super::PresentedFrame) {
        let camera = &self.ctx.camera;
        let active = camera.active.lock().expect("camera state poisoned");
        if active.as_ref().is_some_and(|stream| !*stream.stop.borrow()) {
            camera.frames.send_replace(Some(Arc::new(frame)));
        }
    }

    fn complete(mut self, error: Option<Failure>) {
        self.error = error;
    }

    fn clear_grant(&self) {
        self.ctx.session.set_camera_grant(false);
    }
}
impl Drop for Running {
    fn drop(&mut self) {
        let camera = &self.ctx.camera;
        let mut active = camera.active.lock().expect("camera state poisoned");
        self.clear_grant();
        camera.frames.send_replace(None);
        camera.state.send_replace(CameraState {
            id: self.id,
            device_id: self.device_id,
            phase: CameraPhase::Idle,
            error: self.error,
        });
        *active = None;
        self.finished.send_replace(true);
    }
}

async fn stopped(stop: &mut watch::Receiver<bool>) {
    let _ = stop.wait_for(|stopped| *stopped).await;
}

async fn request(send: &MessageSender, action: Action) -> CameraResult<()> {
    send.send_wait(message(Payload::CameraRequest(wire::CameraRequest {
        action: Some(action),
    })))
    .await
    .map_err(|_| Failure::Unavailable)
}

async fn read_reply(receive: &mut MessageReceiver) -> CameraResult<wire::CameraReply> {
    match receive
        .recv()
        .await
        .map_err(|_| Failure::Unavailable)?
        .payload
    {
        Some(Payload::CameraReply(reply)) => Ok(reply),
        _ => Err(Failure::Failed),
    }
}

async fn reply(
    send: &MessageSender,
    phase: WirePhase,
    error: Option<Failure>,
    devices: Vec<wire::CameraDevice>,
) -> CameraResult<()> {
    timeout(
        IO_TIMEOUT,
        send.send_wait(message(Payload::CameraReply(wire::CameraReply {
            phase: phase as i32,
            failure: error.map_or(0, |error| encode_failure(error) as i32),
            devices,
        }))),
    )
    .await
    .map_err(|_| Failure::Timeout)?
    .map_err(|_| Failure::Unavailable)
}

async fn status(send: &MessageSender, phase: WirePhase) -> CameraResult<()> {
    reply(send, phase, None, Vec::new()).await
}

async fn run_viewer(
    running: &Running,
    send: &MessageSender,
    receive: &mut MessageReceiver,
    stop: &mut watch::Receiver<bool>,
) -> CameraResult<()> {
    let result = tokio::select! {
        biased;
        _ = stopped(stop) => {
            // Await the peer's close after device release before a switch reopens.
            timeout(IO_TIMEOUT, async {
                request(send, Action::Close(true)).await?;
                loop {
                    match receive.recv().await {
                        Ok(msg) if matches!(&msg.payload, Some(Payload::CameraReply(reply)) if reply.phase == WirePhase::Closed as i32) => return Ok(()),
                        Err(Error::Closed | Error::EmptyChannel) => return Ok(()),
                        Err(_) => return Err(Failure::Unavailable),
                        _ => {}
                    }
                }
            }).await.unwrap_or(Err(Failure::Timeout))
        },
        result = receive_video(running, send, receive) => result,
    };
    let _ = timeout(IO_TIMEOUT, send.finish()).await;
    result
}

async fn receive_video(
    running: &Running,
    send: &MessageSender,
    receive: &mut MessageReceiver,
) -> CameraResult<()> {
    timeout(IO_TIMEOUT, request(send, Action::Open(running.device_id)))
        .await
        .map_err(|_| Failure::Timeout)??;
    let mut phase = CameraPhase::Requesting;
    let mut decoder = None;
    let mut size = None;
    loop {
        let payload = timeout(DEVICE_TIMEOUT + IO_TIMEOUT, receive.recv())
            .await
            .map_err(|_| Failure::Timeout)?
            .map_err(|_| Failure::Unavailable)?
            .payload
            .ok_or(Failure::Unavailable)?;
        match payload {
            Payload::CameraReply(reply) if reply.devices.is_empty() => {
                let error = decode_failure(reply.failure)?;
                phase = match (phase, WirePhase::try_from(reply.phase), error) {
                    (_, Ok(WirePhase::Closed), error) => return error.map_or(Ok(()), Err),
                    (CameraPhase::Requesting, Ok(WirePhase::AwaitingConsent), None) => {
                        CameraPhase::AwaitingConsent
                    }
                    (
                        CameraPhase::Requesting | CameraPhase::AwaitingConsent,
                        Ok(WirePhase::Starting),
                        None,
                    ) => CameraPhase::Starting,
                    (CameraPhase::Starting, Ok(WirePhase::Viewing), None) => CameraPhase::Viewing,
                    _ => return Err(Failure::Failed),
                };
                running.set_phase(phase)?;
                if phase == CameraPhase::Viewing {
                    decoder = Some(
                        kd_codec::create_decoder(CodecKind::Vp8).map_err(|_| Failure::Failed)?,
                    );
                }
            }
            Payload::CameraFrame(frame) if phase == CameraPhase::Viewing => {
                let keyframe = validate_packet(&frame, running.device_id, &mut size)?;
                let start = Instant::now();
                let packet = EncodedPacket {
                    data: frame.data,
                    pts: i64::try_from(frame.pts_us).map_err(|_| Failure::Failed)?,
                    keyframe,
                };
                if let Some(pixels) = decoder
                    .as_mut()
                    .ok_or(Failure::Failed)?
                    .decode(&packet)
                    .map_err(|_| Failure::Failed)?
                {
                    if (pixels.width, pixels.height) != (frame.width, frame.height) {
                        return Err(Failure::Failed);
                    }
                    running.show(super::super::PresentedFrame {
                        display_id: frame.display_id,
                        path_generation: 0,
                        pixels,
                        decode_time: start.elapsed(),
                        decoded_at: std::time::Instant::now(),
                        encoded_bytes: packet.data.len(),
                        layout_generation: 0,
                    });
                }
            }
            _ => return Err(Failure::Failed),
        }
    }
}

fn validate_packet(
    frame: &wire::VideoFrame,
    device_id: u32,
    size: &mut Option<(u32, u32)>,
) -> CameraResult<bool> {
    let dimensions = (frame.width, frame.height);
    if frame.display_id != u64::from(device_id)
        || frame.codec != wire::Codec::Vp8 as i32
        || !valid_size(frame.width, frame.height)
        || frame.data.len() > MAX_PACKET
    {
        return Err(Failure::Failed);
    }
    let key = frame.data.first().ok_or(Failure::Failed)? & 1 == 0;
    if key != frame.keyframe || size.is_some_and(|size| size != dimensions) {
        return Err(Failure::Failed);
    }
    if key {
        // Validate the coded size before the decoder allocates buffers.
        let header = frame.data.get(3..10).ok_or(Failure::Failed)?;
        let width = u16::from_le_bytes([header[3], header[4]]) & 0x3fff;
        let height = u16::from_le_bytes([header[5], header[6]]) & 0x3fff;
        if header[..3] != [0x9d, 0x01, 0x2a] || (u32::from(width), u32::from(height)) != dimensions
        {
            return Err(Failure::Failed);
        }
        *size = Some(dimensions);
    } else if size.is_none() {
        return Err(Failure::Failed);
    }
    Ok(key)
}

fn valid_size(width: u32, height: u32) -> bool {
    (1..=MAX_WIDTH).contains(&width) && (1..=MAX_HEIGHT).contains(&height)
}

pub(super) async fn serve(
    ctx: Arc<Context>,
    send: MessageSender,
    mut receive: MessageReceiver,
) -> Result<()> {
    if ctx.session.info().role != Role::Device {
        return Err(Error::PermissionDenied);
    }
    let Some(Payload::CameraRequest(wire::CameraRequest {
        action: Some(action),
    })) = timeout(IO_TIMEOUT, receive.recv())
        .await
        .map_err(|_| Error::Timeout)??
        .payload
    else {
        return Err(Error::Protocol("expected a camera request"));
    };
    let outcome = match action {
        Action::List(true) => serve_list(&ctx).await,
        Action::Open(device_id) => serve_open(ctx, &send, &mut receive, device_id)
            .await
            .map(|()| Vec::new()),
        Action::Close(true) => Ok(Vec::new()),
        _ => return Err(Error::Protocol("unexpected camera request")),
    };
    let listed = matches!(action, Action::List(true)) && outcome.is_ok();
    let (devices, error) = match outcome {
        Ok(devices) => (devices, None),
        Err(error) => (Vec::new(), Some(error)),
    };
    let _ = reply(
        &send,
        if listed {
            WirePhase::Listed
        } else {
            WirePhase::Closed
        },
        error,
        devices,
    )
    .await;
    let _ = timeout(IO_TIMEOUT, send.finish()).await;
    Ok(())
}

fn policy(ctx: &Context) -> CameraResult<watch::Receiver<CameraPolicy>> {
    let policy = ctx
        .options
        .camera_policy
        .clone()
        .ok_or(Failure::PolicyDisabled)?;
    if !policy.borrow().allowed {
        return Err(Failure::PolicyDisabled);
    }
    Ok(policy)
}

async fn resources(ctx: &Context) -> CameraResult<(Arc<dyn CameraBackend>, Option<FeatureLease>)> {
    if let Some(availability) = &ctx.options.availability {
        let lease = availability
            .acquire()
            .await
            .map_err(|_| Failure::Unavailable)?;
        let camera = lease.camera.clone().ok_or(Failure::Unavailable)?;
        return Ok((camera, Some(lease)));
    }
    Ok((
        ctx.options.camera.clone().ok_or(Failure::Unavailable)?,
        None,
    ))
}

async fn serve_list(ctx: &Context) -> CameraResult<Vec<wire::CameraDevice>> {
    let mut policy = policy(ctx)?;
    tokio::select! {
        biased;
        _ = policy.wait_for(|policy| !policy.allowed) => Err(Failure::PolicyDisabled),
        devices = timeout(IO_TIMEOUT, async {
            let (backend, mut lease) = resources(ctx).await?;
            let devices = backend.list().await?;
            if lease.as_mut().is_some_and(|lease| !*lease.available.borrow()) {
                return Err(Failure::Unavailable);
            }
            Ok(devices.into_iter().take(MAX_DEVICES).map(|device| wire::CameraDevice {
                id: device.id, name: device.name,
                resolutions: device.resolutions.into_iter().take(MAX_RESOLUTIONS).map(|size| wire::CameraResolution {
                    width: size.width, height: size.height,
                }).collect(),
            }).collect())
        }) => devices.map_err(|_| Failure::Timeout)?,
    }
}

async fn serve_open(
    ctx: Arc<Context>,
    send: &MessageSender,
    receive: &mut MessageReceiver,
    device_id: u32,
) -> CameraResult<()> {
    let mut policy = policy(&ctx)?;
    let automatic = policy.borrow().unattended && !ctx.camera.manual_only.load(Ordering::Acquire);
    let (answer, decision) = oneshot::channel();
    let phase = if automatic {
        CameraPhase::Starting
    } else {
        CameraPhase::AwaitingConsent
    };
    let (running, mut stop) =
        Running::reserve(ctx, device_id, (!automatic).then_some(answer), phase)?;
    if automatic && running.ctx.camera.manual_only.load(Ordering::Acquire) {
        running.complete(Some(Failure::Revoked));
        return Err(Failure::Revoked);
    }
    let mut capture = None;
    let result = tokio::select! {
        biased;
        _ = stopped(&mut stop) => Err(Failure::Revoked),
        allowed = async { policy.wait_for(|policy| !policy.allowed || automatic && !policy.unattended)
            .await.is_ok_and(|policy| policy.allowed) } => {
            Err(if allowed { Failure::Revoked } else { Failure::PolicyDisabled })
        },
        request = receive.recv() => match request {
            Ok(msg) if matches!(msg.payload, Some(Payload::CameraRequest(wire::CameraRequest { action: Some(Action::Close(true)) }))) => Ok(()),
            Err(Error::Closed) => Ok(()),
            Err(_) => Err(Failure::Unavailable),
            _ => Err(Failure::Failed),
        },
        result = async {
            if !automatic {
                status(send, WirePhase::AwaitingConsent).await?;
                if !timeout(CONSENT_TIMEOUT, decision).await.map_err(|_| Failure::Timeout)?
                    .map_err(|_| Failure::Unavailable)?
                {
                    return Err(Failure::Denied);
                }
            }
            running.set_phase(CameraPhase::Starting)?;
            status(send, WirePhase::Starting).await?;
            let (backend, mut lease) = timeout(IO_TIMEOUT, resources(&running.ctx))
                .await.map_err(|_| Failure::Timeout)??;
            let stream = send_video(&running, send, backend, &mut capture);
            if let Some(lease) = &mut lease {
                tokio::select! {
                    biased;
                    _ = lease.available.wait_for(|available| !*available) => Err(Failure::Unavailable),
                    result = stream => result,
                }
            } else {
                stream.await
            }
        } => result,
    };
    running.clear_grant();
    if let Some(mut capture) = capture {
        let _ = timeout(IO_TIMEOUT, capture.stop()).await;
    }
    running.complete(result.err());
    result
}

async fn send_video(
    running: &Running,
    send: &MessageSender,
    backend: Arc<dyn CameraBackend>,
    capture: &mut Option<Box<dyn CameraStream>>,
) -> CameraResult<()> {
    let first = timeout(DEVICE_TIMEOUT, async {
        let stream = capture.insert(backend.open(running.device_id).await?);
        stream.frame().await
    })
    .await
    .map_err(|_| Failure::Timeout)??;
    let (width, height) = (first.width, first.height);
    if !valid_size(width, height) {
        return Err(Failure::Failed);
    }
    let (mut encoder, ()) = SessionCodec::start(
        "start camera encoder",
        codec_timeout(CodecKind::Vp8),
        move || {
            let encoder = kd_codec::create_encoder(
                CodecKind::Vp8,
                EncoderConfig {
                    width,
                    height,
                    framerate: MAX_FPS,
                    bitrate_kbps: 1200,
                    keyframe_interval: 60,
                    threads: 2,
                    ..Default::default()
                },
            )?;
            Ok((encoder, ()))
        },
    )
    .await
    .map_err(|_| Failure::Failed)?;
    let stream = capture.as_mut().ok_or(Failure::Failed)?;
    running.set_phase(CameraPhase::Viewing)?;
    status(send, WirePhase::Viewing).await?;
    let start = first.timestamp;
    let mut frame = first;
    let mut pts = -1;
    loop {
        if (frame.width, frame.height) != (width, height) {
            return Err(Failure::Failed);
        }
        let timestamp = frame.timestamp.saturating_duration_since(start).as_micros() as i64;
        pts = timestamp.max(pts + 1);
        let packets = encoder
            .call("encode camera frame", move |encoder| -> Result<_> {
                let raw = super::super::capture_frame(&frame, pts)?;
                Ok(encoder.encode(&raw, pts == 0)?)
            })
            .await
            .map_err(|_| Failure::Failed)?
            .map_err(|_| Failure::Failed)?;
        for packet in packets {
            if !running
                .ctx
                .session
                .permissions()
                .contains(&Permission::Camera)
            {
                return Err(Failure::Revoked);
            }
            if packet.data.len() > MAX_PACKET {
                return Err(Failure::Failed);
            }
            let frame = wire::VideoFrame {
                display_id: u64::from(running.device_id),
                codec: wire::Codec::Vp8 as i32,
                keyframe: packet.keyframe,
                pts_us: packet.pts as u64,
                width,
                height,
                data: packet.data,
                workspace_input_id: 0,
                timing: None,
                layout_generation: 0,
            };
            timeout(
                IO_TIMEOUT,
                send.send_wait(message(Payload::CameraFrame(frame))),
            )
            .await
            .map_err(|_| Failure::Timeout)?
            .map_err(|_| Failure::Unavailable)?;
        }
        frame = timeout(FRAME_TIMEOUT, stream.frame())
            .await
            .map_err(|_| Failure::Timeout)??;
    }
}

const FAILURES: [(wire::CameraFailure, Failure); 9] = [
    (wire::CameraFailure::PolicyDisabled, Failure::PolicyDisabled),
    (wire::CameraFailure::Denied, Failure::Denied),
    (
        wire::CameraFailure::PermissionDenied,
        Failure::PermissionDenied,
    ),
    (wire::CameraFailure::Busy, Failure::Busy),
    (wire::CameraFailure::NotFound, Failure::NotFound),
    (wire::CameraFailure::Unavailable, Failure::Unavailable),
    (wire::CameraFailure::Timeout, Failure::Timeout),
    (wire::CameraFailure::Failed, Failure::Failed),
    (wire::CameraFailure::Revoked, Failure::Revoked),
];

fn encode_failure(error: Failure) -> wire::CameraFailure {
    FAILURES
        .iter()
        .find_map(|(wire, value)| (*value == error).then_some(*wire))
        .unwrap_or(wire::CameraFailure::Failed)
}

fn decode_failure(error: i32) -> CameraResult<Option<Failure>> {
    if error == wire::CameraFailure::None as i32 {
        return Ok(None);
    }
    FAILURES
        .iter()
        .find_map(|(wire, value)| (*wire as i32 == error).then_some(Some(*value)))
        .ok_or(Failure::Failed)
}
