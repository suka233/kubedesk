use super::{
    Output, RpcError,
    error::{Result, params},
    types,
};
use crate::{FeatureHandle, HostHandle, KubeDesk, PeerInfo, RemoteSession};
use serde_json::{Value, json};
use std::{
    cell::{Cell, RefCell},
    collections::HashMap,
    future::Future,
    rc::Rc,
    time::Duration,
};
use tokio::{sync::watch, task::JoinSet};

pub(super) struct Client {
    pub device: KubeDesk,
    pub clipboard: Option<std::sync::Arc<dyn crate::Clipboard>>,
    pub output: Output,
    pub log: bool,
    pub pattern: bool,
    pub host: RefCell<Option<Rc<HostHandle>>>,
    pub changing_host: Cell<bool>,
    pub sessions: RefCell<HashMap<String, Rc<Session>>>,
    tasks: RefCell<JoinSet<()>>,
    #[cfg(any(feature = "terminal", feature = "tunnel"))]
    pub next_resource: Cell<u64>,
}

pub(super) struct Session {
    pub id: String,
    pub peer: PeerInfo,
    pub hosted: bool,
    pub path: String,
    pub remote: Option<Rc<RemoteSession>>,
    pub features: FeatureHandle,
    pub initial_permissions: Vec<crate::Permission>,
    pub done: watch::Sender<bool>,
    #[cfg(feature = "assist")]
    pub reconnect: Option<types::Connect>,
    #[cfg(feature = "files")]
    pub files: RefCell<Option<crate::FileTransfer>>,
    #[cfg(feature = "terminal")]
    pub terminals:
        RefCell<HashMap<String, tokio::sync::mpsc::Sender<super::channels::TerminalCommand>>>,
    #[cfg(feature = "tunnel")]
    pub forwards: RefCell<HashMap<String, crate::PortForward>>,
}
impl Session {
    pub fn value(&self) -> Value {
        let path = self
            .remote
            .as_ref()
            .map_or(self.path.as_str(), |remote| remote.path().as_str());
        json!({"session_id":self.id,"peer_id":self.peer.id,"peer_name":self.peer.name,"fingerprint":self.peer.fingerprint,"sas":self.peer.sas,"permissions":types::permission_names(&self.features.permissions()),"direction":if self.hosted {"incoming"} else {"outgoing"},"path":path})
    }
    pub async fn wait(&self) -> Result<()> {
        let mut done = self.done.subscribe();
        tokio::time::timeout(Duration::from_secs(7), async {
            while !*done.borrow_and_update() {
                done.changed()
                    .await
                    .map_err(|_| RpcError::app("network", "session completion stream closed"))?;
            }
            Ok(())
        })
        .await
        .map_err(|_| RpcError::app("timeout", "session close deadline expired"))?
    }
}

impl Client {
    pub async fn initialize(
        config: types::Initialize,
        output: Output,
        pattern: bool,
        clipboard: Option<std::sync::Arc<dyn crate::Clipboard>>,
    ) -> Result<(Rc<Self>, Value)> {
        // Brand metadata describes the application, not the user's computer.
        let mut builder = KubeDesk::builder().server(config.server.trim());
        if let Some(name) = config.device_name {
            if name.trim().is_empty() || name.len() > 128 || name.chars().any(char::is_control) {
                return Err(RpcError::protocol(
                    -32602,
                    "device name must contain 1 to 128 printable UTF-8 bytes",
                ));
            }
            builder = builder.device_name(name);
        }
        let _ = config.brand.map(|brand| brand.product_name);
        if let Some(directory) = config.data_dir {
            builder = builder.data_dir(directory);
        }
        let device = builder.build()?;
        let registered = device.initialize().await?;
        let result = json!({"device_id":registered.device_id,"fingerprint":device.fingerprint(),"server_fingerprint":registered.server_fingerprint,"server_first_use":registered.server_first_use});
        let client = Rc::new(Self {
            device,
            clipboard,
            output,
            log: config.log,
            pattern,
            host: RefCell::new(None),
            changing_host: Cell::new(false),
            sessions: RefCell::new(HashMap::new()),
            tasks: RefCell::new(JoinSet::new()),
            #[cfg(any(feature = "terminal", feature = "tunnel"))]
            next_resource: Cell::new(1),
        });
        client.output.event("server.status",json!({"status":if registered.server_fingerprint.is_some() {"online"} else {"offline"}})).await;
        Ok((client, result))
    }
    pub fn spawn(&self, future: impl Future<Output = ()> + 'static) {
        let mut tasks = self.tasks.borrow_mut();
        while tasks.try_join_next().is_some() {}
        tasks.spawn_local(future);
    }
    pub async fn log(&self, level: &str, message: &str) {
        if self.log {
            self.output
                .event("log", json!({"level":level,"message":message}))
                .await;
        }
    }
    #[cfg(any(feature = "terminal", feature = "tunnel"))]
    pub fn resource_id(&self, prefix: &str) -> String {
        let id = self.next_resource.get();
        self.next_resource.set(id + 1);
        format!("{prefix}{id}")
    }
    pub fn entry(&self, id: &str) -> Result<Rc<Session>> {
        self.sessions
            .borrow()
            .get(id)
            .cloned()
            .ok_or_else(|| RpcError::app("not_found", "session does not exist"))
    }
    pub async fn ended(&self, id: &str, reason: String) {
        let entry = self.sessions.borrow_mut().remove(id);
        if let Some(entry) = entry {
            #[cfg(feature = "terminal")]
            entry.terminals.borrow_mut().clear();
            #[cfg(feature = "tunnel")]
            self.close_forwards(&entry, "session_ended").await;
            #[cfg(feature = "files")]
            if let Some(files) = entry.files.borrow_mut().take() {
                let _ = files.shutdown();
            }
            self.output.event("session.ended",json!({"session_id":id,"peer_id":entry.peer.id,"reason":if reason=="Closed(Normal)" {"normal"} else {&reason}})).await;
            entry.done.send_replace(true);
        }
    }
    #[cfg(feature = "tunnel")]
    async fn close_forwards(&self, entry: &Session, reason: &str) {
        let forwards = std::mem::take(&mut *entry.forwards.borrow_mut());
        for (id, forward) in forwards {
            forward.close();
            self.output
                .event(
                    "session.forward.ended",
                    json!({"session_id":entry.id,"forward_id":id,"reason":reason}),
                )
                .await;
        }
    }
    pub async fn permissions_changed(&self, id: &str, grants: Vec<crate::Permission>) {
        #[cfg(feature = "tunnel")]
        if !grants.contains(&crate::Permission::Tunnel)
            && let Ok(entry) = self.entry(id)
        {
            self.close_forwards(&entry, "permission_revoked").await;
        }
        self.output
            .event(
                "session.permissions",
                json!({"session_id":id,"permissions":types::permission_names(&grants)}),
            )
            .await;
    }
    pub async fn close_session(&self, entry: &Session) -> Result<()> {
        if let Some(remote) = &entry.remote {
            remote.request_close().await?;
        } else {
            let host = self
                .host
                .borrow()
                .clone()
                .ok_or_else(|| RpcError::app("not_found", "host is stopped"))?;
            host.disconnect_session(&entry.id);
        }
        entry.wait().await
    }
    pub async fn call(self: &Rc<Self>, method: &str, value: Value) -> Result<Value> {
        match method {
            "host.start" => self.start_host(params(value)?).await,
            "host.stop" => {
                let _: types::Empty = params(value)?;
                self.stop_host().await?;
                Ok(json!({}))
            }
            "host.refresh_password" => {
                let _: types::Empty = params(value)?;
                let host = self
                    .host
                    .borrow()
                    .clone()
                    .ok_or_else(|| RpcError::protocol(-32000, "host is not running"))?;
                Ok(json!({"one_time_password":host.refresh_one_time_password()?}))
            }
            "host.set_password" => {
                #[derive(serde::Deserialize)]
                #[serde(deny_unknown_fields)]
                struct SetPassword {
                    password: Value,
                }
                let args: SetPassword = params(value)?;
                let password = match args.password {
                    Value::Null => None,
                    Value::String(password) => Some(password),
                    _ => {
                        return Err(RpcError::protocol(
                            -32602,
                            "password must be a string or null",
                        ));
                    }
                };
                validate_password(password.as_deref())?;
                self.device.set_password(password)?;
                Ok(json!({}))
            }
            "sessions.list" => {
                let _: types::Empty = params(value)?;
                let mut values: Vec<_> = self
                    .sessions
                    .borrow()
                    .values()
                    .filter(|entry| entry.hosted)
                    .map(|entry| entry.value())
                    .collect();
                values.sort_by(|a, b| a["session_id"].as_str().cmp(&b["session_id"].as_str()));
                Ok(json!(values))
            }
            "sessions.disconnect" | "session.close" => {
                let args: types::SessionId = params(value)?;
                let entry = self.entry(&args.session_id)?;
                self.close_session(&entry).await?;
                Ok(json!({}))
            }
            "approval.respond" => self.respond(params(value)?),
            "connect" => self.connect(params(value)?).await,
            "session.chat.send" => {
                let args: types::Chat = params(value)?;
                self.entry(&args.session_id)?
                    .features
                    .send_chat(args.text)
                    .await
                    .map_err(crate::Error::from)?;
                Ok(json!({}))
            }
            "session.input.send" => {
                let args: types::SendInput = params(value)?;
                let entry = self.entry(&args.session_id)?;
                let remote = entry.remote.as_ref().ok_or_else(|| {
                    RpcError::protocol(-32602, "input requires an outgoing session")
                })?;
                remote.send_input(args.event.event()?).await?;
                Ok(json!({}))
            }
            _ => self.assistance(method, value).await,
        }
    }
    pub(super) async fn connect(self: &Rc<Self>, args: types::Connect) -> Result<Value> {
        #[cfg(not(feature = "recording"))]
        if args.recording.is_some() {
            return Err(crate::Error::Unsupported("recording").into());
        }
        if self.sessions.borrow().len() >= 16 {
            return Err(RpcError::app("rate_limited", "session limit reached"));
        }
        let permissions = types::permissions(args.permissions.clone(), true)?;
        validate_password(args.password.as_deref())?;
        let remote = Rc::new(
            self.device
                .connect(
                    &args.peer_id,
                    crate::ConnectOptions {
                        password: args.password.clone(),
                        path: args.path.into(),
                        permissions,
                        clipboard: self.clipboard.clone(),
                        connect_code: args.connect_code.clone(),
                        recording: args.recording.clone(),
                        view_only: args.view_only,
                        ..Default::default()
                    },
                )
                .await?,
        );
        let entry = Rc::new(Session {
            id: remote.session_id().into(),
            peer: remote.peer().clone(),
            hosted: false,
            path: remote.path().as_str().into(),
            features: remote.features(),
            initial_permissions: remote.permissions(),
            done: watch::channel(false).0,
            #[cfg(feature = "assist")]
            reconnect: Some(args),
            remote: Some(remote.clone()),
            #[cfg(feature = "files")]
            files: RefCell::new(None),
            #[cfg(feature = "terminal")]
            terminals: RefCell::new(HashMap::new()),
            #[cfg(feature = "tunnel")]
            forwards: RefCell::new(HashMap::new()),
        });
        let mut events = entry.features.subscribe();
        let mut grants = entry.features.permission_changes();
        self.sessions
            .borrow_mut()
            .insert(entry.id.clone(), entry.clone());
        self.output.event("session.started", entry.value()).await;
        let weak = Rc::downgrade(self);
        let id = entry.id.clone();
        self.spawn(async move {
            loop {
                tokio::select! {
                    reason=remote.wait_closed()=>{ if let Some(client)=weak.upgrade() { client.ended(&id,reason).await; } break; },
                    changed=grants.changed()=>{ if changed.is_err() {break;} let values=grants.borrow_and_update().clone();if let Some(client)=weak.upgrade() {client.permissions_changed(&id,values).await;} },
                    event=events.recv()=>{ let Some(client)=weak.upgrade() else { break; }; client.feature_event(&id,event).await; }
                }
            }
        });
        Ok(json!({"session_id":entry.id,"sas":entry.peer.sas}))
    }
    pub async fn feature_event(
        &self,
        id: &str,
        event: std::result::Result<crate::FeatureEvent, tokio::sync::broadcast::error::RecvError>,
    ) {
        match event {
            #[cfg(feature = "audio")]
            Ok(crate::FeatureEvent::Audio { sequence }) => {
                self.output
                    .event(
                        "session.audio",
                        json!({"session_id":id,"sequence":sequence}),
                    )
                    .await;
            }
            Ok(crate::FeatureEvent::Chat(text)) => {
                self.output
                    .event("session.chat", json!({"session_id":id,"text":text}))
                    .await
            }
            Ok(crate::FeatureEvent::Clipboard {
                format, received, ..
            }) => {
                self.output
                    .event(
                        "session.clipboard",
                        json!({"session_id":id,"format":format.as_str_name(),"received":received}),
                    )
                    .await
            }
            Ok(crate::FeatureEvent::Error(error)) => {
                let event = json!({"session_id":id,"message":error});
                self.output.event("session.error", event.clone()).await;
                self.output.event("session.feature_error", event).await
            }
            Err(tokio::sync::broadcast::error::RecvError::Lagged(count)) => {
                self.output
                    .event(
                        "session.error",
                        json!({"session_id":id,"message":format!("missed {count} feature events")}),
                    )
                    .await;
                self.output
                    .event(
                        "session.events_lagged",
                        json!({"session_id":id,"count":count}),
                    )
                    .await
            }
            _ => {}
        }
    }
    pub async fn stop(&self) {
        let _ = self.stop_host().await;
        let entries: Vec<_> = self.sessions.borrow().values().cloned().collect();
        for entry in entries {
            let _ = self.close_session(&entry).await;
        }
        let mut tasks = self.tasks.replace(JoinSet::new());
        tasks.abort_all();
        while tasks.join_next().await.is_some() {}
        self.sessions.borrow_mut().clear();
        self.output
            .event("server.status", json!({"status":"stopped"}))
            .await;
    }
}
pub(super) fn validate_password(password: Option<&str>) -> Result<()> {
    if password.is_some_and(|password| password.is_empty() || password.len() > 4096) {
        return Err(RpcError::protocol(
            -32602,
            "password must contain 1 to 4096 UTF-8 bytes",
        ));
    }
    Ok(())
}
