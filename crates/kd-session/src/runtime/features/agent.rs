use super::*;
use serde_json::Value;
use tokio::sync::oneshot;

/// One authenticated request delivered to the host's bounded agent dispatcher.
pub struct AgentCall {
    /// Remote call or evidence from a trusted host feature service.
    pub origin: AgentCallOrigin,
    /// Session-local request identifier.
    pub request_id: u64,
    /// Public method name.
    pub method: String,
    /// Validated JSON object supplied by the controller.
    pub params: Value,
    /// Exactly one terminal response; dropping it cancels the request.
    pub reply: oneshot::Sender<AgentReply>,
}

/// Provenance of a request in the host dispatcher.
pub enum AgentCallOrigin {
    /// A request from the encrypted Agent channel.
    Control,
    /// A local file or tunnel service asks permission before doing work.
    Authorize,
    /// The local service reports actual completion or failure.
    Completed(bool),
}

pub(super) async fn authorize(ctx: &Context, method: &str, params: Value) -> Result<u64> {
    if ctx.session.info().role != Role::Device
        || !ctx
            .session
            .ready()
            .expect("authenticated feature")
            .permissions
            .contains(&Permission::Agent)
    {
        return Ok(0);
    }
    ctx.require(Permission::Agent)?;
    let id = ctx.next_offer.fetch_add(1, Ordering::Relaxed);
    evidence(ctx, id, method, params, AgentCallOrigin::Authorize).await?;
    Ok(id)
}
pub(super) async fn completed(ctx: &Context, id: u64, method: &str, success: bool) -> Result<()> {
    if id == 0 {
        return Ok(());
    }
    evidence(
        ctx,
        id,
        method,
        serde_json::json!({}),
        AgentCallOrigin::Completed(success),
    )
    .await
}
async fn evidence(
    ctx: &Context,
    id: u64,
    method: &str,
    params: Value,
    origin: AgentCallOrigin,
) -> Result<()> {
    let dispatcher = ctx.options.agent.as_ref().ok_or(Error::PermissionDenied)?;
    let (reply, received) = oneshot::channel();
    dispatcher
        .send(AgentCall {
            origin,
            request_id: id,
            method: method.into(),
            params,
            reply,
        })
        .await
        .map_err(|_| Error::Closed)?;
    let response = received.await.map_err(|_| Error::Closed)?;
    if response.status != wire::AgentStatus::Ok {
        return Err(Error::PermissionDenied);
    }
    Ok(())
}

/// A structured success, denial, pause, or platform failure.
#[derive(Clone, Debug)]
pub struct AgentReply {
    /// Machine-readable operation outcome.
    pub status: wire::AgentStatus,
    /// Method-specific result object.
    pub result: Value,
    /// A diagnostic without credentials.
    pub error: String,
}
impl AgentReply {
    /// Creates a successful method result.
    pub fn ok(result: Value) -> Self {
        Self {
            status: wire::AgentStatus::Ok,
            result,
            error: String::new(),
        }
    }
    /// Creates an explicit non-success outcome.
    pub fn error(status: wire::AgentStatus, error: impl Into<String>) -> Self {
        Self {
            status,
            result: Value::Null,
            error: error.into(),
        }
    }
}

pub(super) async fn call(ctx: Arc<Context>, method: &str, params: Value) -> Result<AgentReply> {
    ctx.require(Permission::Agent)?;
    ctx.negotiated(ChannelKind::Agent)?;
    let params_json =
        serde_json::to_string(&params).map_err(|_| Error::Protocol("invalid agent parameters"))?;
    if method.is_empty()
        || method.len() > 64
        || !params.is_object()
        || params_json.len() > 64 * 1024
    {
        return Err(Error::Protocol("invalid agent request"));
    }
    let request_id = ctx.next_offer.fetch_add(1, Ordering::Relaxed);
    let (sender, mut receiver) = ctx.session.open_channel(ChannelKind::Agent).await?;
    sender
        .send_wait(message(Payload::Agent(wire::Agent {
            request_id,
            method: method.into(),
            params_json,
            ..Default::default()
        })))
        .await?;
    let incoming = tokio::time::timeout(std::time::Duration::from_secs(360), receiver.recv())
        .await
        .map_err(|_| Error::Timeout)??;
    let Some(Payload::Agent(response)) = incoming.payload else {
        return Err(Error::Protocol("expected agent response"));
    };
    if response.request_id != request_id
        || !response.method.is_empty()
        || !response.params_json.is_empty()
    {
        return Err(Error::Protocol("mismatched agent response"));
    }
    let status = wire::AgentStatus::try_from(response.status)
        .map_err(|_| Error::Protocol("invalid agent status"))?;
    if status == wire::AgentStatus::Unspecified {
        return Err(Error::Protocol("missing agent status"));
    }
    let result = serde_json::from_str(&response.result_json)
        .map_err(|_| Error::Protocol("invalid agent result"))?;
    sender.finish().await?;
    Ok(AgentReply {
        status,
        result,
        error: response.error,
    })
}

pub(super) async fn serve(
    ctx: Arc<Context>,
    sender: MessageSender,
    mut receiver: super::super::MessageReceiver,
) -> Result<()> {
    if ctx.session.info().role != Role::Device {
        return Err(Error::PermissionDenied);
    }
    let incoming = tokio::time::timeout(std::time::Duration::from_secs(10), receiver.recv())
        .await
        .map_err(|_| Error::Timeout)??;
    let Some(Payload::Agent(request)) = incoming.payload else {
        return Err(Error::Protocol("expected agent request"));
    };
    if request.request_id == 0
        || request.method.is_empty()
        || request.method.len() > 64
        || request.params_json.len() > 64 * 1024
        || request.status != 0
        || !request.result_json.is_empty()
        || !request.error.is_empty()
    {
        return Err(Error::Protocol("invalid agent request"));
    }
    let params: Value = serde_json::from_str(&request.params_json)
        .map_err(|_| Error::Protocol("invalid agent JSON"))?;
    if !params.is_object() {
        return Err(Error::Protocol("agent parameters must be an object"));
    }
    let result = if ctx.require(Permission::Agent).is_err() {
        AgentReply::error(wire::AgentStatus::Denied, "agent permission denied")
    } else if let Some(dispatcher) = &ctx.options.agent {
        let (reply, received) = oneshot::channel();
        let call = AgentCall {
            origin: AgentCallOrigin::Control,
            request_id: request.request_id,
            method: request.method,
            params,
            reply,
        };
        if dispatcher.try_send(call).is_err() {
            AgentReply::error(
                wire::AgentStatus::Failed,
                "agent dispatcher busy or stopped",
            )
        } else {
            tokio::select! {
                reply = received => reply.unwrap_or_else(|_| AgentReply::error(wire::AgentStatus::Failed, "agent dispatcher stopped")),
                _ = ctx.denied(Permission::Agent) => AgentReply::error(wire::AgentStatus::Denied, "agent permission revoked"),
                _ = receiver.recv() => return Ok(()),
            }
        }
    } else {
        AgentReply::error(wire::AgentStatus::Denied, "agent access is disabled")
    };
    let mut result_json = result.result.to_string();
    let (status, error) = if result_json.len() > kd_proto::MAX_MESSAGE_SIZE - 4096 {
        result_json = "null".into();
        (
            wire::AgentStatus::Failed,
            "agent result exceeds wire size limit".into(),
        )
    } else {
        (result.status, result.error)
    };
    sender
        .send_wait(message(Payload::Agent(wire::Agent {
            request_id: request.request_id,
            result_json,
            status: status as i32,
            error,
            ..Default::default()
        })))
        .await?;
    // Preserve the receiver until the client acknowledges completion with FIN.
    let _ = tokio::time::timeout(std::time::Duration::from_secs(5), receiver.recv()).await;
    Ok(())
}
