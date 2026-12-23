use super::Context;
use crate::{
    Error, Result, Role,
    core::ChannelKind,
    runtime::{MessageReceiver, MessageSender, message},
};
use kd_proto::v1::{self as wire, Permission, TunnelStatus, session_message::Payload};
use std::{
    net::{Ipv4Addr, SocketAddr},
    sync::Arc,
    time::Duration,
};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    sync::watch,
};

/// A loopback listener and its accepted encrypted TCP streams. Drop stops all of them.
pub struct PortForward {
    address: SocketAddr,
    stopped: watch::Sender<bool>,
    connections: watch::Receiver<usize>,
}
impl PortForward {
    /// Actual local address, including an allocated ephemeral port when zero was requested.
    pub fn local_addr(&self) -> SocketAddr {
        self.address
    }
    /// Number of local programs connected right now, and its changes.
    pub fn connections(&self) -> watch::Receiver<usize> {
        self.connections.clone()
    }
    /// Stops the listener and all connections belonging to it.
    pub fn close(&self) {
        self.stopped.send_replace(true);
    }
}
impl Drop for PortForward {
    fn drop(&mut self) {
        self.close();
    }
}
/// Checks that this controller may forward to the destination.
fn check(ctx: &Context, host: &str, port: u16) -> Result<()> {
    if !cfg!(feature = "tunnel") {
        return Err(Error::Unsupported("tunnel"));
    }
    if ctx.session.info().role != Role::Controller {
        return Err(Error::PermissionDenied);
    }
    ctx.require(Permission::Tunnel)?;
    ctx.negotiated(ChannelKind::Tunnel)?;
    if host.is_empty() || host.len() > 253 || port == 0 {
        return Err(Error::Protocol("invalid tunnel destination"));
    }
    Ok(())
}
/// Opens one stream and waits until the host has dialed the destination.
async fn dial(
    ctx: &Context,
    host: String,
    port: u16,
) -> Result<(TunnelStatus, MessageSender, MessageReceiver)> {
    ctx.require(Permission::Tunnel)?;
    let (sender, mut receiver) = ctx.session.open_channel(ChannelKind::Tunnel).await?;
    sender
        .send_wait(message(Payload::TunnelOpen(wire::TunnelOpen {
            host,
            port: port.into(),
        })))
        .await?;
    // Agent approval can wait up to 45 seconds before dialing.
    let timeout = if ctx.session.permissions().contains(&Permission::Agent) {
        60
    } else {
        10
    };
    let response = tokio::time::timeout(Duration::from_secs(timeout), receiver.recv())
        .await
        .map_err(|_| Error::Timeout)??;
    let Some(Payload::TunnelResult(result)) = response.payload else {
        return Err(Error::Protocol("tunnel requires a result"));
    };
    Ok((result.status(), sender, receiver))
}
pub(super) async fn probe(ctx: Arc<Context>, host: String, port: u16) -> Result<TunnelStatus> {
    check(&ctx, &host, port)?;
    let (status, sender, _) = dial(&ctx, host, port).await?;
    sender.finish().await?;
    Ok(status)
}
pub(super) async fn listen(
    ctx: Arc<Context>,
    local_port: u16,
    host: String,
    port: u16,
) -> Result<PortForward> {
    check(&ctx, &host, port)?;
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, local_port)).await?;
    let address = listener.local_addr()?;
    let (stopped, mut stop) = watch::channel(false);
    let (count, connected) = watch::channel(0);
    let context = ctx.clone();
    ctx.spawn(async move {
        let run = async {
            let mut connections = tokio::task::JoinSet::new();
            loop {
                tokio::select! {
                    incoming = listener.accept(), if connections.len() < 32 => {
                        let (stream, _) = incoming?; let ctx = context.clone(); let host = host.clone();
                        connections.spawn(async move {
                            match dial(&ctx, host, port).await? {
                                (TunnelStatus::Success, sender, mut receiver) => pump(stream, sender, &mut receiver).await,
                                (TunnelStatus::PermissionDenied, ..) => Err(Error::PermissionDenied),
                                _ => Err(Error::Protocol("tunnel connection refused")),
                            }
                        });
                    }
                    Some(completed) = connections.join_next(), if !connections.is_empty() => {
                        if let Ok(Err(error)) = completed { let _ = context.events.send(super::FeatureEvent::Error(error.to_string())); }
                    },
                }
                count.send_if_modified(|count| std::mem::replace(count, connections.len()) != connections.len());
            }
            #[allow(unreachable_code)] Ok::<_, Error>(())
        };
        tokio::select! { result = run => result, _ = stop.changed() => Ok(()), _ = context.denied(Permission::Tunnel) => Err(Error::PermissionDenied) }
    })?;
    Ok(PortForward {
        address,
        stopped,
        connections: connected,
    })
}
pub(super) async fn serve(
    ctx: Arc<Context>,
    sender: MessageSender,
    receiver: &mut MessageReceiver,
) -> Result<()> {
    let first = tokio::time::timeout(Duration::from_secs(10), receiver.recv())
        .await
        .map_err(|_| Error::Timeout)??;
    let Some(Payload::TunnelOpen(open)) = first.payload else {
        return Err(Error::Protocol("tunnel requires open"));
    };
    #[cfg(feature = "agent")]
    let audit_id = super::agent::authorize(
        &ctx,
        "port_forward_open",
        serde_json::json!({"host":open.host,"port":open.port}),
    )
    .await;
    let connect = async {
        #[cfg(feature = "agent")]
        if audit_id.is_err() {
            return Err(Error::PermissionDenied);
        }
        ctx.require(Permission::Tunnel)?;
        if ctx.session.info().role != Role::Device
            || open.port == 0
            || open.port > u16::MAX as u32
            || open.host.is_empty()
            || open.host.len() > 253
        {
            return Err(Error::PermissionDenied);
        }
        // Resolve once, validate every returned address, then connect to that exact IP.
        let addresses: Vec<_> = tokio::net::lookup_host((open.host.as_str(), open.port as u16))
            .await?
            .collect();
        if addresses.is_empty()
            || (ctx.options.tunnel_localhost_only
                && addresses.iter().any(|address| !address.ip().is_loopback()))
        {
            return Err(Error::PermissionDenied);
        }
        let mut last = std::io::Error::new(std::io::ErrorKind::NotFound, "no tunnel address");
        for address in addresses {
            match TcpStream::connect(address).await {
                Ok(stream) => return Ok(stream),
                Err(error) => last = error,
            }
        }
        Err(Error::Io(last))
    };
    let connected = tokio::select! { result = tokio::time::timeout(Duration::from_secs(8), connect) => result.map_err(|_| Error::Timeout).and_then(|v| v), _ = ctx.denied(Permission::Tunnel) => Err(Error::PermissionDenied) };
    let status = match &connected {
        Ok(_) => TunnelStatus::Success,
        Err(Error::PermissionDenied) => TunnelStatus::PermissionDenied,
        Err(Error::Io(error)) if error.kind() == std::io::ErrorKind::ConnectionRefused => {
            TunnelStatus::Refused
        }
        _ => TunnelStatus::Unreachable,
    };
    #[cfg(feature = "agent")]
    if let Ok(id) = audit_id {
        super::agent::completed(&ctx, id, "port_forward_open", connected.is_ok()).await?;
    }
    sender
        .send_wait(message(Payload::TunnelResult(wire::TunnelResult {
            status: status as i32,
        })))
        .await?;
    let stream = match connected {
        Ok(stream) => stream,
        Err(_) => {
            sender.finish().await?;
            let _ = tokio::time::timeout(Duration::from_secs(2), async {
                while receiver.recv().await.is_ok() {}
            })
            .await;
            return Ok(());
        }
    };
    let result = tokio::select! { result = pump(stream, sender, receiver) => result, _ = ctx.denied(Permission::Tunnel) => Err(Error::PermissionDenied) };
    #[cfg(feature = "agent")]
    let close = super::agent::authorize(&ctx, "port_forward_close", serde_json::json!({})).await?;
    #[cfg(feature = "agent")]
    super::agent::completed(&ctx, close, "port_forward_close", result.is_ok()).await?;
    result
}
async fn pump(
    stream: TcpStream,
    sender: MessageSender,
    receiver: &mut MessageReceiver,
) -> Result<()> {
    let (mut read, mut write) = stream.into_split();
    let sending = async {
        let mut bytes = vec![0; 65536];
        loop {
            let n = read.read(&mut bytes).await?;
            if n == 0 {
                return sender.finish().await;
            }
            sender.send_raw(bytes[..n].to_vec()).await?;
        }
    };
    let receiving = async {
        while let Some(bytes) = receiver.recv_raw().await? {
            write.write_all(&bytes).await?;
        }
        write.shutdown().await?;
        Ok::<_, Error>(())
    };
    tokio::try_join!(sending, receiving)?;
    Ok(())
}
