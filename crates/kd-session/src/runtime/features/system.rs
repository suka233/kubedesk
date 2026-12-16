use super::*;
use wire::SystemAction as A;

async fn request(
    ctx: Arc<Context>,
    action: A,
    block_input: bool,
    preview: bool,
    expected_disconnects: Option<u32>,
) -> Result<wire::SystemResult> {
    if ctx.session.info().role != Role::Controller {
        return Err(Error::PermissionDenied);
    }
    let required = permission(action)?;
    if let Some(permission) = required {
        ctx.require(permission)?;
    }
    ctx.negotiated(ChannelKind::System)?;
    if (preview || expected_disconnects.is_some())
        && !super::super::collaboration::negotiated(
            &ctx.session
                .ready()
                .expect("authenticated features")
                .negotiated,
        )
    {
        return Err(Error::Unsupported("power confirmation details"));
    }
    let (sender, mut receiver) = ctx.session.open_channel(ChannelKind::System).await?;
    sender
        .send_wait(message(Payload::SystemRequest(wire::SystemRequest {
            action: action as i32,
            block_input,
            preview,
            expected_disconnects,
        })))
        .await?;
    let response = tokio::time::timeout(std::time::Duration::from_secs(20), receiver.recv())
        .await
        .map_err(|_| Error::Timeout)??;
    let Some(Payload::SystemResult(response)) = response.payload else {
        return Err(Error::Protocol("expected system result"));
    };
    if response.error.len() > 4096 || response.mac_addresses.len() > 16 {
        return Err(Error::Protocol("system result exceeds limit"));
    }
    if !response.success {
        return Err(
            if response.error_code() == wire::SystemErrorCode::ConfirmationChanged
                || response.error == Error::ConfirmationChanged.to_string()
            {
                Error::ConfirmationChanged
            } else if response.error == Error::ControlRequired.to_string() {
                Error::ControlRequired
            } else {
                Error::Remote(response.error)
            },
        );
    }
    sender.finish().await?;
    Ok(response)
}
fn permission(action: A) -> Result<Option<Permission>> {
    Ok(match action {
        A::Information => None,
        A::Lock | A::Logout | A::Restart => Some(Permission::Restart),
        A::PrivacyOn | A::PrivacyOff => Some(Permission::Privacy),
        A::Unspecified => return Err(Error::Protocol("unspecified system action")),
    })
}
fn power_action(action: PowerAction) -> A {
    match action {
        PowerAction::Lock => A::Lock,
        PowerAction::Logout => A::Logout,
        PowerAction::Restart => A::Restart,
    }
}

pub(super) async fn power(
    ctx: Arc<Context>,
    action: PowerAction,
    expected: Option<u32>,
) -> Result<()> {
    request(ctx, power_action(action), false, false, expected).await?;
    Ok(())
}

pub(super) async fn power_impact(ctx: Arc<Context>, action: PowerAction) -> Result<u32> {
    request(ctx, power_action(action), false, true, None)
        .await?
        .affected_participants
        .ok_or(Error::Protocol("missing power confirmation details"))
}
pub(super) async fn privacy(ctx: Arc<Context>, enabled: bool, block_input: bool) -> Result<()> {
    request(
        ctx,
        if enabled { A::PrivacyOn } else { A::PrivacyOff },
        block_input,
        false,
        None,
    )
    .await?;
    Ok(())
}
pub(super) async fn macs(ctx: Arc<Context>) -> Result<Vec<[u8; 6]>> {
    request(ctx, A::Information, false, false, None)
        .await?
        .mac_addresses
        .into_iter()
        .map(|bytes| {
            kd_assist::wake::validate_mac(
                bytes
                    .try_into()
                    .map_err(|_| Error::Protocol("invalid MAC address"))?,
            )
            .map_err(Into::into)
        })
        .collect()
}
pub(super) async fn serve(
    ctx: Arc<Context>,
    sender: MessageSender,
    mut receiver: super::super::MessageReceiver,
    desktop: Option<Arc<super::WindowsFeatures>>,
    waiting_for_desktop: bool,
) -> Result<()> {
    if ctx.session.info().role != Role::Device {
        return Err(Error::PermissionDenied);
    }
    let request = match receiver.recv().await?.payload {
        Some(Payload::SystemRequest(request)) => request,
        Some(Payload::ElevationRequest(_)) => {
            return super::elevation::serve(ctx, sender, receiver).await;
        }
        _ => return Err(Error::Protocol("expected system request")),
    };
    let action =
        A::try_from(request.action).map_err(|_| Error::Protocol("unknown system action"))?;
    let permission = permission(action)?;
    let mut affected_participants = None;
    let result = async {
        if waiting_for_desktop {
            return Err(Error::Unavailable);
        }
        let backend = desktop.as_ref().map_or_else(
            || ctx.options.system.clone(),
            |desktop| desktop.system.clone(),
        );
        if let Some(permission) = permission {
            ctx.require(permission)?;
        }
        if (request.preview || request.expected_disconnects.is_some())
            && !matches!(action, A::Lock | A::Logout | A::Restart)
        {
            return Err(Error::Protocol("unexpected power confirmation details"));
        }
        match action {
            A::Information => {
                let macs = tokio::task::spawn_blocking(move || backend.macs())
                    .await
                    .map_err(|_| Error::Closed)??;
                Ok(macs.into_iter().map(Vec::from).collect())
            }
            A::PrivacyOn => {
                let guard =
                    tokio::task::spawn_blocking(move || backend.privacy(request.block_input))
                        .await
                        .map_err(|_| Error::Closed)??;
                // A revocation while native setup was running must not install the overlay.
                let mut privacy = ctx.privacy.lock().expect("privacy poisoned");
                ctx.require(Permission::Privacy)?;
                if ctx.tasks.stopped.load(std::sync::atomic::Ordering::SeqCst) {
                    return Err(Error::Closed);
                }
                if desktop
                    .as_ref()
                    .is_some_and(|desktop| !*desktop.available.borrow())
                {
                    return Err(Error::Unavailable);
                }
                if privacy.is_some() {
                    return Err(Error::Remote("privacy mode is already active".into()));
                }
                *privacy = Some(guard);
                Ok(Vec::new())
            }
            A::PrivacyOff => {
                let guard = ctx.privacy.lock().expect("privacy poisoned").take();
                tokio::task::spawn_blocking(move || drop(guard))
                    .await
                    .map_err(|_| Error::Closed)?;
                Ok(Vec::new())
            }
            A::Lock | A::Logout | A::Restart => {
                let action = match action {
                    A::Lock => PowerAction::Lock,
                    A::Logout => PowerAction::Logout,
                    _ => PowerAction::Restart,
                };
                let others = ctx
                    .collaboration
                    .as_ref()
                    .map_or(Ok(0), |peer| peer.shared_action())?;
                let disconnects = match action {
                    PowerAction::Lock => 0,
                    PowerAction::Logout => others,
                    PowerAction::Restart => ctx
                        .collaboration
                        .as_ref()
                        .map_or(others, |peer| peer.restart_impact()),
                };
                if request.preview {
                    affected_participants = Some(disconnects);
                    return Ok(Vec::new());
                }
                if request
                    .expected_disconnects
                    .is_some_and(|count| count != disconnects)
                {
                    return Err(Error::ConfirmationChanged);
                }
                tokio::task::spawn_blocking(move || backend.power(action))
                    .await
                    .map_err(|_| Error::Closed)??;
                if let Some(peer) = &ctx.collaboration {
                    peer.announce(match action {
                        PowerAction::Lock => wire::SharedAction::LockScreen,
                        PowerAction::Logout => wire::SharedAction::Logout,
                        PowerAction::Restart => wire::SharedAction::Restart,
                    });
                }
                Ok(Vec::new())
            }
            A::Unspecified => unreachable!("validated action"),
        }
    }
    .await;
    let response = match result {
        Ok(mac_addresses) => wire::SystemResult {
            success: true,
            mac_addresses,
            error: String::new(),
            affected_participants,
            error_code: wire::SystemErrorCode::Unspecified as i32,
        },
        Err(error) => wire::SystemResult {
            success: false,
            error: error.to_string().chars().take(2048).collect(),
            mac_addresses: Vec::new(),
            affected_participants: None,
            error_code: match error {
                Error::ConfirmationChanged => wire::SystemErrorCode::ConfirmationChanged,
                _ => wire::SystemErrorCode::Unspecified,
            } as i32,
        },
    };
    sender
        .send_wait(message(Payload::SystemResult(response)))
        .await?;
    // Wait for the initiator's FIN so dropping this receiver cannot reset an unread response.
    let _ = receiver.recv().await;
    Ok(())
}
