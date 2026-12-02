use super::*;
use std::{
    sync::atomic::AtomicI32,
    time::{Duration, Instant},
};
use tokio::sync::{mpsc, oneshot};
use wire::{ElevationMode, ElevationStage, Feature, Platform};

/// Progress of one administrator mode request.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum ElevationProgress {
    Unavailable,
    WaitingApproval,
    Rejected,
    Elevating,
    Reconnecting,
    Administrator,
    Failed { reason: String },
}

impl ElevationProgress {
    /// Stable name for displays, events and automation.
    pub fn phase(&self) -> &'static str {
        match self {
            Self::Unavailable => "unavailable",
            Self::WaitingApproval => "waiting_approval",
            Self::Rejected => "rejected",
            Self::Elevating => "elevating",
            Self::Reconnecting => "reconnecting",
            Self::Administrator => "administrator",
            Self::Failed { .. } => "failed",
        }
    }
}

type Update = (ElevationProgress, oneshot::Sender<()>);

/// Portable host integration or an administrator service taking over its identity.
#[derive(Clone)]
pub enum HostElevation {
    Portable(PortableElevation),
    Administrator(Option<Arc<ElevationResume>>),
}

/// Delivers local approval requests and suspends remote desktop input during consent.
#[derive(Clone)]
pub struct PortableElevation {
    requests: mpsc::Sender<HostElevationRequest>,
    stage: Arc<AtomicI32>,
}

impl PortableElevation {
    /// Creates the host-wide request queue. Only one stream can own consent at a time.
    pub fn channel() -> (Self, mpsc::Receiver<HostElevationRequest>) {
        let (requests, receiver) = mpsc::channel(1);
        (
            Self {
                requests,
                stage: Arc::new(AtomicI32::new(ElevationStage::Unspecified as i32)),
            },
            receiver,
        )
    }

    pub(crate) fn pending(&self) -> bool {
        self.stage.load(Ordering::Acquire) != ElevationStage::Unspecified as i32
    }

    pub(super) fn preparing(&self) -> bool {
        self.stage.load(Ordering::Acquire) == ElevationStage::Elevating as i32
    }
}

struct Pause<'a>(&'a AtomicI32);

impl Drop for Pause<'_> {
    fn drop(&mut self) {
        self.0
            .store(ElevationStage::Unspecified as i32, Ordering::Release);
    }
}

/// An authenticated, input-authorized controller awaiting local consent.
pub struct HostElevationRequest {
    session: Arc<SecureSession>,
    updates: mpsc::Sender<Update>,
}

impl HostElevationRequest {
    /// The controller's authenticated identity and label.
    pub fn peer(&self) -> &super::super::SessionInfo {
        self.session.info()
    }

    /// The latest granted permissions on the requesting session.
    pub fn permissions(&self) -> Vec<Permission> {
        self.session.permissions()
    }

    /// Whether local approval can still be applied to the original request.
    pub fn is_pending(&self) -> bool {
        !self.updates.is_closed()
            && self.session.end() == SessionEnd::Open
            && !self.session.is_closing()
            && self.permissions().contains(&Permission::Input)
    }

    /// Sends an update and waits for the write or, for a terminal update, the peer's acknowledgment.
    pub async fn report(&self, progress: ElevationProgress) -> Result<()> {
        let (written, confirmed) = oneshot::channel();
        self.updates
            .send((progress, written))
            .await
            .map_err(|_| Error::Closed)?;
        confirmed.await.map_err(|_| Error::Closed)
    }
}

/// A bounded continuation of the locally approved session after service takeover.
pub struct ElevationResume {
    key: [u8; 32],
    grants: Vec<Permission>,
    deadline: Instant,
    consumed: AtomicBool,
}

impl ElevationResume {
    /// Limits the continuation to the requesting key and its pre-handoff grants.
    pub fn new(key: [u8; 32], grants: Vec<Permission>) -> Self {
        Self {
            key,
            grants,
            deadline: Instant::now() + Duration::from_secs(120),
            consumed: AtomicBool::new(false),
        }
    }

    /// Checks an authenticated public key without consuming its continuation.
    pub fn allows(&self, key: [u8; 32]) -> bool {
        self.key == key && !self.consumed.load(Ordering::Acquire) && Instant::now() < self.deadline
    }

    /// Consumes the continuation, restricting it to the permissions carried across.
    pub fn take(&self, key: [u8; 32], requested: &[Permission]) -> Option<Vec<Permission>> {
        if !self.allows(key)
            || !requested.contains(&Permission::Input)
            || self.consumed.swap(true, Ordering::AcqRel)
        {
            return None;
        }
        Some(
            requested
                .iter()
                .copied()
                .filter(|permission| self.grants.contains(permission))
                .collect(),
        )
    }
}

impl HostElevation {
    /// Adds portable or active administrator mode to the Windows host's encrypted Hello.
    pub fn advertise(&self, hello: &mut wire::Hello) {
        if hello.platform() != Platform::Windows {
            return;
        }
        hello.elevation_mode = match self {
            Self::Portable(_) => ElevationMode::Portable,
            Self::Administrator(_) => ElevationMode::Administrator,
        } as i32;
        advertise(hello);
    }
}

pub(crate) fn advertise(hello: &mut wire::Hello) {
    if let Some(capabilities) = hello.capabilities.as_mut() {
        capabilities.features.push(Feature::Elevation as i32);
    }
}

fn supported(ctx: &Context) -> bool {
    ctx.session
        .ready()
        .expect("authenticated features")
        .negotiated
        .features
        .contains(&Feature::Elevation)
}

pub(super) fn mode(ctx: &Context) -> ElevationMode {
    let ready = ctx.session.ready().expect("authenticated features");
    if ctx.session.info().role == Role::Controller
        && ready.peer_platform == Platform::Windows
        && supported(ctx)
    {
        ready.peer_elevation_mode
    } else {
        ElevationMode::Unavailable
    }
}

pub(super) async fn request(
    ctx: Arc<Context>,
    progress: impl FnMut(ElevationProgress),
) -> Result<ElevationProgress> {
    match mode(&ctx) {
        ElevationMode::Administrator => return Ok(ElevationProgress::Administrator),
        ElevationMode::Unavailable => return Ok(ElevationProgress::Unavailable),
        ElevationMode::Portable => {}
    }
    ctx.require(Permission::Input)?;
    ctx.negotiated(ChannelKind::System)?;
    let (sender, mut receiver) = ctx.session.open_channel(ChannelKind::System).await?;
    sender
        .send_wait(message(Payload::ElevationRequest(
            wire::ElevationRequest {},
        )))
        .await?;
    let result = tokio::time::timeout(Duration::from_secs(240), async {
        let mut progress = progress;
        let mut stage = ElevationStage::Unspecified;
        loop {
            let reply = receiver.recv().await?;
            let Some(Payload::ElevationResult(reply)) = reply.payload else {
                return Err(Error::Protocol("expected elevation result"));
            };
            let next = ElevationStage::try_from(reply.stage)
                .map_err(|_| Error::Protocol("unknown elevation stage"))?;
            if reply.reason.len() > 256
                || !reply
                    .reason
                    .bytes()
                    .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'_')
                || (next == ElevationStage::Failed) == reply.reason.is_empty()
            {
                return Err(Error::Protocol("invalid elevation result reason"));
            }
            match (stage, next) {
                (ElevationStage::Unspecified, ElevationStage::WaitingApproval) => {
                    progress(ElevationProgress::WaitingApproval);
                }
                (ElevationStage::WaitingApproval, ElevationStage::Elevating) => {
                    progress(ElevationProgress::Elevating);
                }
                (ElevationStage::WaitingApproval, ElevationStage::Rejected) => {
                    return Ok(ElevationProgress::Rejected);
                }
                (ElevationStage::Elevating, ElevationStage::Reconnecting) => {
                    return Ok(ElevationProgress::Reconnecting);
                }
                (_, ElevationStage::Failed) => {
                    return Ok(ElevationProgress::Failed {
                        reason: reply.reason,
                    });
                }
                _ => return Err(Error::Protocol("invalid elevation stage transition")),
            }
            stage = next;
        }
    })
    .await
    .map_err(|_| Error::Timeout)??;
    sender
        .send_wait(message(Payload::ElevationAck(wire::ElevationAck {})))
        .await?;
    let _ = sender.finish().await;
    // Retain the receive half until the host has read the acknowledgment.
    // Dropping it before the peer's FIN can reset both halves of a relay stream.
    let _ = tokio::time::timeout(Duration::from_secs(3), receiver.recv()).await;
    Ok(result)
}

async fn report(sender: &MessageSender, stage: ElevationStage, reason: String) -> Result<()> {
    tokio::time::timeout(
        Duration::from_secs(3),
        sender.send_wait(message(Payload::ElevationResult(wire::ElevationResult {
            stage: stage as i32,
            reason,
        }))),
    )
    .await
    .map_err(|_| Error::Timeout)??;
    Ok(())
}

async fn finish_reply(sender: &MessageSender, receiver: &mut MessageReceiver) -> Result<()> {
    tokio::time::timeout(Duration::from_secs(3), async {
        let reply = receiver.recv().await?;
        if !matches!(reply.payload, Some(Payload::ElevationAck(_))) {
            return Err(Error::Protocol("expected elevation acknowledgment"));
        }
        receiver.allow_orderly_finish();
        match receiver.recv().await {
            Err(Error::EmptyChannel) => sender.finish().await,
            Err(error) => Err(error),
            Ok(_) => Err(Error::Protocol("expected end of elevation stream")),
        }
    })
    .await
    .map_err(|_| Error::Timeout)?
}

pub(super) async fn serve(
    ctx: Arc<Context>,
    sender: MessageSender,
    mut receiver: super::super::MessageReceiver,
) -> Result<()> {
    let available = match &ctx.options.elevation {
        Some(HostElevation::Portable(host))
            if supported(&ctx) && ctx.require(Permission::Input).is_ok() =>
        {
            Some(host)
        }
        _ => None,
    };
    let Some(host) = available else {
        report(&sender, ElevationStage::Failed, "unavailable".into()).await?;
        return finish_reply(&sender, &mut receiver).await;
    };
    if host
        .stage
        .compare_exchange(
            ElevationStage::Unspecified as i32,
            ElevationStage::WaitingApproval as i32,
            Ordering::AcqRel,
            Ordering::Acquire,
        )
        .is_err()
    {
        report(&sender, ElevationStage::Failed, "busy".into()).await?;
        return finish_reply(&sender, &mut receiver).await;
    }
    let _pause = Pause(&host.stage);
    let (updates, mut progress) = mpsc::channel(1);
    report(&sender, ElevationStage::WaitingApproval, String::new()).await?;
    host.requests
        .try_send(HostElevationRequest {
            session: ctx.session.clone(),
            updates,
        })
        .map_err(|_| Error::Closed)?;
    loop {
        let (update, confirmed) = tokio::select! {
            biased;
            result = receiver.recv() => {
                tracing::info!(error = ?result.as_ref().err(), "administrator mode request stream ended before handoff");
                return Ok(());
            },
            _ = ctx.denied(Permission::Input) => {
                report(&sender, ElevationStage::Failed, "permission_revoked".into()).await?;
                break;
            },
            update = progress.recv() => match update {
                Some(update) => update,
                None => {
                    report(&sender, ElevationStage::Failed, "cancelled".into()).await?;
                    break;
                }
            }
        };
        let (stage, reason) = match update {
            ElevationProgress::Rejected => (ElevationStage::Rejected, String::new()),
            ElevationProgress::Elevating => (ElevationStage::Elevating, String::new()),
            ElevationProgress::Reconnecting => (ElevationStage::Reconnecting, String::new()),
            ElevationProgress::Failed { reason } => (ElevationStage::Failed, reason),
            _ => return Err(Error::Protocol("invalid host elevation update")),
        };
        if stage == ElevationStage::Elevating {
            // Stop probing the portable desktop before the app can launch UAC.
            host.stage.store(stage as i32, Ordering::Release);
            report(&sender, stage, reason).await?;
            let _ = confirmed.send(());
        } else {
            report(&sender, stage, reason).await?;
            // Acknowledge on the encrypted stream before dropping the old host.
            // A stream reset or disconnect alone is not evidence of receipt.
            finish_reply(&sender, &mut receiver).await?;
            let _ = confirmed.send(());
            return Ok(());
        }
    }
    finish_reply(&sender, &mut receiver).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn continuation_is_single_use_and_preserves_the_original_grants() {
        let resume = ElevationResume::new([42; 32], vec![Permission::View, Permission::Input]);
        assert!(
            resume
                .take([43; 32], &[Permission::View, Permission::Input])
                .is_none()
        );
        assert!(resume.take([42; 32], &[Permission::View]).is_none());
        assert_eq!(
            resume.take([42; 32], &[Permission::Input, Permission::Terminal]),
            Some(vec![Permission::Input])
        );
        assert!(resume.take([42; 32], &[Permission::Input]).is_none());
    }
}
