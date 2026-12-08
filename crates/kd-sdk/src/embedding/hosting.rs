use super::{
    RpcError,
    client::{Client, Session, validate_password},
    error::Result,
    types::{self, HostStart, Respond},
};
use crate::{HostEvent, HostOptions, HostPolicy};
use serde_json::{Value, json};
use std::{rc::Rc, time::UNIX_EPOCH};
use tokio::sync::watch;

struct Changing<'a>(&'a std::cell::Cell<bool>);
impl Drop for Changing<'_> {
    fn drop(&mut self) {
        self.0.set(false);
    }
}
impl Client {
    pub async fn start_host(self: &Rc<Self>, options: HostStart) -> Result<Value> {
        if self.changing_host.replace(true) {
            return Err(RpcError::protocol(-32000, "host lifecycle is changing"));
        }
        let _changing = Changing(&self.changing_host);
        if self.host.borrow().is_some() {
            return Err(RpcError::protocol(-32000, "host is already running"));
        }
        validate_password(options.password.as_deref())?;
        let permissions = types::permissions(options.permissions, false)?;
        let mut host = self
            .device
            .host(HostOptions {
                password: options.password,
                one_time: options.one_time_password,
                approval: match options.approval {
                    types::Approval::Auto => crate::Approval::Auto,
                    types::Approval::Host => crate::Approval::Prompt,
                    types::Approval::Deny => crate::Approval::Deny,
                },
                pattern: self.pattern,
                clipboard: self.clipboard.clone(),
                policy: HostPolicy {
                    permissions,
                    file_root: options.file_root,
                    tunnel_localhost_only: options.tunnel_localhost_only,
                    echo_chat: false,
                    recording_required: false,
                    idle_disconnect_minutes: 0,
                },
                ..Default::default()
            })
            .await?;
        let password = if options.one_time_password {
            match host.next_event().await? {
                HostEvent::OneTimePassword(password) => Some(password),
                _ => return Err(RpcError::app("network", "initial password event missing")),
            }
        } else {
            None
        };
        let mut events = host.subscribe();
        *self.host.borrow_mut() = Some(Rc::new(host));
        let weak = Rc::downgrade(self);
        self.spawn(async move {
            loop {
                let event=events.recv().await;
                let Some(client)=weak.upgrade() else { break; };
                match event {
                    Ok(HostEvent::ConnectionRequest(request))=>{
                        client.output.event("approval.request",json!({"request_id":format!("a{}",request.request_id),"controller_name":request.peer.name,"controller_id":request.peer.id,"fingerprint":request.peer.fingerprint,"sas":request.peer.sas,"permissions":types::permission_names(&request.requested_permissions),"online_participants":request.online_participants.iter().map(kd_core::collaboration::participant).collect::<Vec<_>>(),"expires_at":request.expires_at.duration_since(UNIX_EPOCH).unwrap_or_default().as_millis() as u64})).await;
                    },
                    Ok(HostEvent::SessionStarted { session_id,peer,path,.. })=>{
                        let features=client.host.borrow().as_ref().and_then(|host| host.features(&session_id));
                        if let Some(features)=features {
                            let mut feature_events=features.subscribe();
                            let mut grants=features.permission_changes();
                            let entry=Rc::new(Session {
                                id:session_id.clone(),peer,hosted:true,path:path.as_str().into(),remote:None,initial_permissions:features.permissions(),features,done:watch::channel(false).0,
                                #[cfg(feature="assist")]
                                reconnect:None,
                                #[cfg(feature="files")]
                                files:std::cell::RefCell::new(None),
                                #[cfg(feature="terminal")]
                                terminals:std::cell::RefCell::new(std::collections::HashMap::new()),
                                #[cfg(feature="tunnel")]
                                forwards:std::cell::RefCell::new(std::collections::HashMap::new()),
                            });
                            client.sessions.borrow_mut().insert(session_id.clone(),entry.clone());
                            client.output.event("session.started",entry.value()).await;
                            let weak=Rc::downgrade(&client); let mut done=entry.done.subscribe();
                            client.spawn(async move { loop { tokio::select! { _=done.changed()=>break,changed=grants.changed()=>{if changed.is_err(){break;}let values=grants.borrow_and_update().clone();if let Some(client)=weak.upgrade(){client.permissions_changed(&session_id,values).await;}},event=feature_events.recv()=>{ let Some(client)=weak.upgrade() else {break;}; if !matches!(event,Ok(crate::FeatureEvent::Chat(_))) {client.feature_event(&session_id,event).await;} } } } });
                        }
                    },
                    Ok(HostEvent::SessionEnded {session_id,reason,..})=>client.ended(&session_id,reason).await,
                    Ok(HostEvent::Chat {session_id,text})=>client.output.event("session.chat",json!({"session_id":session_id,"text":text})).await,
                    #[cfg(feature = "audio")]
                    Ok(HostEvent::Voice { .. }) => {},
                    #[cfg(feature = "screen")]
                    Ok(HostEvent::Camera { .. }) => {},
                    Ok(HostEvent::Activity { .. } | HostEvent::SessionTraffic { .. } | HostEvent::SecurityChanged(_) | HostEvent::Rejected(_) | HostEvent::ControlSwitch(_) | HostEvent::ConnectionRequestClosed { .. })=>{},
                    Ok(HostEvent::Annotation { session_id, status })=>client.output.event("host.annotation",json!({"session_id":session_id,"status":status})).await,
                    Ok(HostEvent::WorkspaceAdjusted { session_id, window })=>client.output.event("host.workspace",json!({"session_id":session_id,"window":window})).await,
                    Ok(HostEvent::VirtualDisplay { session_id, display })=>client.output.event("host.virtual_display",json!({"session_id":session_id,"display":display.map(|item| json!({"id":item.id,"width":item.width,"height":item.height}))})).await,
                    Ok(HostEvent::MatchWindow { session_id, display })=>client.output.event("host.match_window",json!({"session_id":session_id,"display":display.map(|item| json!({"id":item.id,"width":item.width,"height":item.height,"hi_dpi":item.hi_dpi}))})).await,
                    Ok(HostEvent::AppView { session_id, display })=>client.output.event("host.app_view",json!({"session_id":session_id,"display":display})).await,
                    Ok(HostEvent::OneTimePassword(password))=>client.output.event("host.password",json!({"one_time_password":password})).await,
                    Ok(HostEvent::Offline)=>client.output.event("server.status",json!({"status":"offline"})).await,
                    Ok(HostEvent::Online)=>client.output.event("server.status",json!({"status":"online"})).await,
                    Ok(HostEvent::Error(error))=>client.log("warn",&error).await,
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(count))=>{ client.log("error",&format!("missed {count} host events")).await; if let Some(host)=client.host.borrow().as_ref() { host.disconnect_all(); } },
                    Err(tokio::sync::broadcast::error::RecvError::Closed)=>break,
                }
            }
        });
        Ok(password.map_or_else(
            || json!({}),
            |password| json!({"one_time_password":password}),
        ))
    }
    pub async fn stop_host(&self) -> Result<()> {
        if self.changing_host.get() {
            return Err(RpcError::protocol(-32000, "host lifecycle is changing"));
        }
        let host = self.host.borrow().clone();
        let Some(host) = host else {
            return Ok(());
        };
        if self.changing_host.replace(true) {
            return Err(RpcError::protocol(-32000, "host lifecycle is changing"));
        }
        let _changing = Changing(&self.changing_host);
        host.shutdown().await?;
        let entries: Vec<_> = self
            .sessions
            .borrow()
            .values()
            .filter(|entry| entry.hosted)
            .cloned()
            .collect();
        for entry in entries {
            entry.wait().await?;
        }
        self.host.borrow_mut().take();
        Ok(())
    }
    pub fn respond(&self, args: Respond) -> Result<Value> {
        let host = self
            .host
            .borrow()
            .clone()
            .ok_or_else(|| RpcError::app("not_found", "approval request expired"))?;
        let id = args
            .request_id
            .strip_prefix('a')
            .and_then(|value| value.parse::<u64>().ok())
            .ok_or_else(|| RpcError::app("not_found", "approval request expired"))?;
        let allowed = host
            .approval_permissions(id)
            .ok_or_else(|| RpcError::app("not_found", "approval request expired"))?;
        let grants = args
            .permissions
            .map(|values| types::permissions(values, false))
            .transpose()?
            .unwrap_or(allowed.clone());
        if grants.iter().any(|grant| !allowed.contains(grant)) {
            return Err(RpcError::protocol(
                -32602,
                "approval cannot add permissions that were not requested and allowed",
            ));
        }
        if !host.approve_permissions(id, args.approve.then_some(grants)) {
            return Err(RpcError::app("not_found", "approval request expired"));
        }
        Ok(json!({}))
    }
}
