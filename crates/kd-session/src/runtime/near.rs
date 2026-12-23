//! Forwards one authenticated near session between the service and its desktop owner.

use std::future::{Future, pending};

use kd_proto::v1::{CastRequest, CloseReason, Hello, SessionMessage, session_message::Payload};
use tokio::task::JoinSet;

use super::{MessageReceiver, MessageSender, SecureSession, SessionEnd, message};
use crate::{Error, Result, core::ChannelKind};

/// The feature channels a service can hand to its interactive desktop.
#[derive(Clone, Copy)]
pub enum NearChannels {
    /// Reuses casting, including the extended-display role.
    Cast,
    /// Carries group control, clipboard and explicitly offered files.
    Kvm,
}

impl NearChannels {
    fn allows(self, kind: ChannelKind) -> bool {
        match self {
            Self::Cast => matches!(
                kind,
                ChannelKind::Input | ChannelKind::Video | ChannelKind::Cursor | ChannelKind::Audio
            ),
            Self::Kvm => matches!(kind, ChannelKind::Clipboard | ChannelKind::File),
        }
    }
}

/// Relays control and feature streams after the service has authenticated the carrier.
/// The desktop runs feature authentication and owns its interactive state.
/// A service stop closes both carriers before releasing forwarded streams.
#[doc(hidden)]
pub async fn forward_near_session(
    network: &SecureSession,
    desktop: &SecureSession,
    start: Option<(Hello, Option<CastRequest>)>,
    channels: NearChannels,
    ready: tokio::sync::oneshot::Sender<()>,
    stop: impl Future<Output = CloseReason>,
) -> Result<()> {
    let mut network_close = network.peer_close();
    let mut desktop_close = desktop.peer_close();
    let mut workers = JoinSet::new();
    let stop = async {
        let reason = stop.await;
        if reason == CloseReason::EndedByPolicy && matches!(channels, NearChannels::Cast) {
            reason
        } else {
            super::health::compatible_close(reason, false)
        }
    };
    let (result, stopped) = tokio::select! {
        biased;
        _ = network_close.wait_for(Option::is_some) => (Ok(()), None),
        _ = desktop_close.wait_for(Option::is_some) => (Ok(()), None),
        reason = stop => (Ok(()), Some(reason)),
        result = forward(network, desktop, start, channels, ready, &mut workers) => (result, None),
    };
    // Stream and datagram operations can fail as soon as the originating link
    // closes. Its authenticated reason is available independently of the control queue.
    let network_close = network_close.borrow().as_ref().map(|close| close.reason());
    let desktop_close = desktop_close.borrow().as_ref().map(|close| close.reason());
    let peer_reason = network_close.or(desktop_close);
    let reason = peer_reason.or(stopped).or(match &result {
        // Closing the other carrier without a Close message preserves the network loss.
        Err(
            Error::Closed
            | Error::Disconnected
            | Error::EmptyChannel
            | Error::Io(_)
            | Error::Transport(_),
        ) if matches!(channels, NearChannels::Cast) => None,
        Err(Error::PermissionDenied) => Some(CloseReason::PermissionDenied),
        Err(Error::Protocol(_) | Error::Crypto(_) | Error::Frame(_)) => {
            Some(CloseReason::ProtocolError)
        }
        _ => Some(CloseReason::InternalError),
    });
    tokio::join!(
        finish(network, reason.filter(|_| network_close.is_none())),
        finish(desktop, reason.filter(|_| desktop_close.is_none())),
    );
    workers.shutdown().await;
    if peer_reason.is_some() {
        Ok(())
    } else {
        result
    }
}

async fn forward(
    network: &SecureSession,
    desktop: &SecureSession,
    start: Option<(Hello, Option<CastRequest>)>,
    channels: NearChannels,
    ready: tokio::sync::oneshot::Sender<()>,
    workers: &mut JoinSet<()>,
) -> Result<()> {
    let incoming = start.is_some();
    if let Some((hello, request)) = start {
        let sender = desktop.control_sender();
        sender.send(message(Payload::Hello(hello))).await?;
        if let Some(request) = request {
            desktop.take_near_hello().await?;
            sender.send(message(Payload::CastRequest(request))).await?;
        }
    }
    if matches!(channels, NearChannels::Cast) {
        loop {
            let (destination, envelope) = tokio::select! {
                envelope = network.recv_control_envelope() => (desktop, envelope?),
                envelope = desktop.recv_control_envelope() => (network, envelope?),
            };
            if matches!(envelope.payload, Some(Payload::Close(_))) {
                return Ok(());
            }
            let accepted = incoming == std::ptr::eq(destination, network)
                && matches!(&envelope.payload, Some(Payload::CastResult(result)) if result.status() == kd_proto::v1::CastStatus::Accepted);
            destination.control_sender().send_wait(envelope).await?;
            if accepted {
                network.authenticate_near_carrier();
                // The loopback hop stays responsive while the selected network path recovers.
                tokio::join!(network.start_keepalive(), desktop.start_keepalive());
                break;
            }
        }
    }
    let _ = ready.send(());
    tokio::select! {
        result = control(network, desktop) => result,
        result = control(desktop, network) => result,
        result = streams(network, desktop, channels, workers) => result,
        result = datagrams(network, desktop), if matches!(channels, NearChannels::Cast) => result,
        result = datagrams(desktop, network), if matches!(channels, NearChannels::Cast) => result,
    }
}

async fn finish(session: &SecureSession, close: Option<CloseReason>) {
    // The originating link already acknowledges its own Close.
    if let Some(reason) = close {
        let _ = session.exchange_close(reason).await;
    }
    session.shutdown().await;
}

async fn control(source: &SecureSession, destination: &SecureSession) -> Result<()> {
    let send = destination.control_sender();
    loop {
        let envelope = source.recv_control_envelope().await?;
        match envelope.payload {
            Some(Payload::Close(_)) => return Ok(()),
            _ => send.send_wait(envelope).await?,
        }
    }
}

async fn streams(
    network: &SecureSession,
    desktop: &SecureSession,
    channels: NearChannels,
    workers: &mut JoinSet<()>,
) -> Result<()> {
    loop {
        let (channel, destination) = tokio::select! {
            channel = network.accept_channel(), if workers.len() < 32 => (channel?, desktop),
            channel = desktop.accept_channel(), if workers.len() < 32 => (channel?, network),
            _ = workers.join_next(), if !workers.is_empty() => continue,
        };
        let (kind, send, mut receive) = channel;
        if !channels.allows(kind) {
            return Err(Error::PermissionDenied);
        }
        let (peer_send, mut peer_receive) = destination.open_channel(kind).await?;
        let mut network_end = network.ended();
        let mut desktop_end = desktop.ended();
        workers.spawn(async move {
            let transfer = async {
                tokio::join!(
                    stream(&mut receive, &peer_send),
                    stream(&mut peer_receive, &send)
                );
            };
            tokio::select! {
                biased;
                _ = network_end.wait_for(|end| *end != SessionEnd::Open) => {}
                _ = desktop_end.wait_for(|end| *end != SessionEnd::Open) => {}
                _ = transfer => {}
            }
            if *network_end.borrow() == SessionEnd::Open
                && *desktop_end.borrow() == SessionEnd::Open
            {
                return;
            }
            // A media FIN or reset can make the surviving peer fail before
            // it reads the Close. Keep both stream halves through the exchange.
            pending::<()>().await;
        });
    }
}

async fn stream(receive: &mut MessageReceiver, send: &MessageSender) {
    receive.allow_orderly_finish();
    while let Ok(envelope) = receive.recv().await {
        if send.send(envelope).await.is_err() {
            return;
        }
    }
    if !receive.session_ending() {
        let _ = send.finish().await;
    }
}

async fn datagrams(source: &SecureSession, destination: &SecureSession) -> Result<()> {
    loop {
        let envelope = match source.recv_datagram().await {
            Ok(envelope) => envelope,
            Err(Error::Crypto(_) | Error::Frame(_) | Error::Protocol(_)) => continue,
            Err(error) => return Err(error),
        };
        if !input_datagram(&envelope) {
            return Err(Error::PermissionDenied);
        }
        match destination.send_datagram(&envelope).await {
            Ok(()) | Err(Error::Transport(kd_transport::Error::DatagramTooLarge { .. })) => {}
            Err(error) => return Err(error),
        }
    }
}

fn input_datagram(envelope: &SessionMessage) -> bool {
    use Payload::*;
    matches!(
        &envelope.payload,
        Some(MouseMove(_) | RelativeMouseMove(_) | CursorPosition(_) | VideoFeedback(_))
    )
}
