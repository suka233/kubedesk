use std::{cell::RefCell, collections::HashMap, path::PathBuf, rc::Rc};

use base64::{Engine, prelude::BASE64_STANDARD};
use kd_sdk::{FeatureHandle, FileTransfer};
use serde::Deserialize;
use serde_json::{Value, json};
use tokio::sync::{OnceCell, mpsc, oneshot};

use crate::{
    api::{BridgeError, ClipboardContentInfo, NativeEvent},
    runtime::emit,
};

type Reply = oneshot::Sender<Result<(), BridgeError>>;
type TerminalSender = mpsc::Sender<(Request, Reply)>;

#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
struct Request {
    kind: String,
    path: String,
    paths: Vec<String>,
    target: String,
    policy: String,
    job: u64,
    apply_all: bool,
    enabled: bool,
    shell: String,
    rows: u32,
    columns: u32,
    port: u16,
    host: String,
    remote_port: u16,
    handle: String,
    data: String,
}

pub(crate) struct Features {
    id: String,
    handle: FeatureHandle,
    app_drag: crate::app_view_input::Drag,
    collaboration: Option<kd_sdk::SessionCollaboration>,
    windows: Option<kd_sdk::WindowsSessionControl>,
    root: PathBuf,
    files: OnceCell<FileTransfer>,
    tasks: RefCell<Vec<tokio::task::AbortHandle>>,
    terminals: RefCell<HashMap<String, TerminalSender>>,
    forwards: RefCell<HashMap<String, kd_sdk::PortForward>>,
    next: std::cell::Cell<u64>,
}
impl Drop for Features {
    fn drop(&mut self) {
        for task in self.tasks.get_mut().drain(..) {
            task.abort();
        }
        if let Some(files) = self.files.get() {
            let _ = files.shutdown();
        }
    }
}
pub(crate) fn failure(error: kd_sdk::FeatureError) -> BridgeError {
    kd_sdk::Error::from(error).into()
}

pub(crate) fn clipboard_state(state: kd_sdk::ClipboardState) -> Value {
    json!({"enabled":state.enabled,"revision":state.revision})
}
fn policy(value: &str) -> Result<kd_sdk::ConflictPolicy, BridgeError> {
    use kd_sdk::ConflictPolicy::*;
    match value {
        "ask" => Ok(Ask),
        "overwrite" => Ok(Overwrite),
        "skip" => Ok(Skip),
        "rename" => Ok(Rename),
        _ => Err(BridgeError::new(
            "invalid_argument",
            "Invalid conflict policy",
        )),
    }
}
pub(crate) fn job(job: kd_sdk::TransferJob) -> Value {
    json!({"id":job.id.to_string(), "direction":if job.direction == kd_sdk::Direction::Upload { "upload" } else { "download" }, "sources":job.sources,"target":job.target,"total":job.total_bytes,"done":job.done_bytes,"speed":job.bytes_per_second,"state":format!("{:?}",job.state).to_ascii_lowercase(),"error":job.error,"conflict":job.conflict.map(|(_, path)|path)})
}
impl Features {
    pub(crate) fn new(id: String, session: &kd_sdk::RemoteSession, root: PathBuf) -> Rc<Self> {
        let features = Rc::new(Self {
            id,
            handle: session.features(),
            app_drag: Default::default(),
            collaboration: session.collaboration(),
            windows: session.windows_session_control(),
            root,
            files: OnceCell::new(),
            tasks: RefCell::default(),
            terminals: RefCell::default(),
            forwards: RefCell::default(),
            next: std::cell::Cell::new(0),
        });
        if let Some(api) = &features.collaboration {
            let task = crate::collaboration::present(features.id.clone(), api.clone());
            features.tasks.borrow_mut().push(task);
        } else {
            crate::collaboration::unavailable(&features.id);
        }
        for task in [
            crate::collaboration::present_chat(features.id.clone(), features.handle.group_chat()),
            crate::collaboration::present_ink(
                features.id.clone(),
                features.handle.annotation_reader(),
            ),
        ]
        .into_iter()
        .flatten()
        {
            features.tasks.borrow_mut().push(task);
        }
        if let Some(mut states) = features.handle.annotation_status() {
            let session_id = features.id.clone();
            let task = tokio::task::spawn_local(async move {
                loop {
                    let status = *states.borrow_and_update();
                    emit(NativeEvent {
                        kind: "session_annotation".into(),
                        session_id: session_id.clone(),
                        text: json!(status).to_string(),
                        ..Default::default()
                    });
                    if states.changed().await.is_err() {
                        break;
                    }
                }
            });
            features.tasks.borrow_mut().push(task.abort_handle());
        }
        if let Some(camera) = features.handle.camera() {
            let task = crate::camera::present(features.id.clone(), camera);
            features.tasks.borrow_mut().push(task);
        }
        let id = features.id.clone();
        let voice = features.handle.voice();
        crate::voice::emit(&id, false, voice.as_ref().map(|voice| voice.state()));
        if let Some(voice) = voice {
            let mut states = voice.changes();
            let task = tokio::task::spawn_local(async move {
                loop {
                    crate::voice::emit(&id, false, Some(*states.borrow_and_update()));
                    if states.changed().await.is_err() {
                        break;
                    }
                }
            });
            features.tasks.borrow_mut().push(task.abort_handle());
        }
        features
    }
    pub(crate) fn handle(&self) -> FeatureHandle {
        self.handle.clone()
    }
    async fn files(&self) -> Result<&FileTransfer, BridgeError> {
        self.files
            .get_or_try_init(|| async {
                let files = self
                    .handle
                    .files(self.root.clone())
                    .await
                    .map_err(failure)?;
                let mut changes = files.jobs();
                let id = self.id.clone();
                let task = tokio::task::spawn_local(async move {
                    while changes.changed().await.is_ok() {
                        let jobs: Vec<_> = changes
                            .borrow_and_update()
                            .iter()
                            .cloned()
                            .map(job)
                            .collect();
                        emit(NativeEvent {
                            kind: "jobs".into(),
                            session_id: id.clone(),
                            text: json!(jobs).to_string(),
                            ..Default::default()
                        });
                    }
                });
                self.tasks.borrow_mut().push(task.abort_handle());
                Ok(files)
            })
            .await
    }
    pub(crate) async fn call(&self, payload: &str) -> Result<String, BridgeError> {
        let json: Value = serde_json::from_str(payload)
            .map_err(|error| BridgeError::new("invalid_argument", error.to_string()))?;
        if let Some(kind) = json["kind"]
            .as_str()
            .and_then(|kind| kind.strip_prefix("app_files_"))
        {
            return self.app_drag.call(&self.handle, kind, &json).await;
        }
        if json["kind"] == "take_over_app_view" {
            let app_id = json["app_id"]
                .as_u64()
                .ok_or_else(|| BridgeError::new("invalid_argument", "Invalid application ID"))?;
            let size = crate::display_controls::Viewport::deserialize(&json["size"])
                .map_err(|error| BridgeError::new("invalid_argument", error.to_string()))?;
            let seamless = json
                .get("seamless")
                .map(bool::deserialize)
                .transpose()
                .map_err(|error| BridgeError::new("invalid_argument", error.to_string()))?
                .unwrap_or(false);
            let selection = json
                .get("window_selection")
                .map(crate::display_controls::WindowSelection::deserialize)
                .transpose()
                .map_err(|error| BridgeError::new("invalid_argument", error.to_string()))?;
            let display = self
                .handle
                .take_over_app_view_selected(
                    app_id,
                    size.into(),
                    seamless,
                    selection.map(Into::into),
                )
                .await
                .map_err(failure)?;
            return Ok(json!(display).to_string());
        }
        if json["kind"] == "group_chat_send" {
            let (Some(generation), Some(data)) =
                (json["generation"].as_u64(), json["data"].as_str())
            else {
                return Err(BridgeError::new(
                    "invalid_argument",
                    "Invalid group chat message",
                ));
            };
            let text = BASE64_STANDARD
                .decode(data)
                .ok()
                .and_then(|bytes| String::from_utf8(bytes).ok())
                .ok_or_else(|| BridgeError::new("invalid_argument", "Invalid group chat text"))?;
            self.handle
                .group_chat()
                .ok_or_else(|| BridgeError::unsupported("group chat"))?
                .send_at(generation, text)
                .await
                .map_err(|error| match error {
                    kd_sdk::FeatureError::Protocol(message) => {
                        BridgeError::new("invalid_argument", message)
                    }
                    error => failure(error),
                })?;
            return Ok("null".into());
        }
        if let Some(kind) = json.get("kind").and_then(Value::as_str)
            && kind.starts_with("windows_session_")
        {
            return crate::windows_sessions::call(self.windows.as_ref(), kind, &json).await;
        }
        if json
            .get("kind")
            .and_then(Value::as_str)
            .is_some_and(|kind| kind.starts_with("workspace_"))
        {
            return crate::workspace::call(&self.handle, json).await;
        }
        if json
            .get("kind")
            .and_then(Value::as_str)
            .is_some_and(|kind| kind.starts_with("annotation_"))
        {
            return crate::annotation::call(&self.handle, json).await;
        }
        if json
            .get("kind")
            .and_then(Value::as_str)
            .is_some_and(|kind| kind.starts_with("collaboration_"))
        {
            return crate::collaboration::call(self.collaboration.as_ref(), &self.handle, json)
                .await;
        }
        let r: Request = serde_json::from_value(json)
            .map_err(|error| BridgeError::new("invalid_argument", error.to_string()))?;
        let value = match r.kind.as_str() {
            "elevation_state" => {
                let (phase, portable) = match self.handle.elevation_mode() {
                    kd_sdk::ElevationMode::Portable => ("available", true),
                    kd_sdk::ElevationMode::Administrator => ("administrator", true),
                    kd_sdk::ElevationMode::Unavailable => ("unavailable", false),
                };
                serde_json::json!({"phase": phase, "portable": portable})
            }
            "clipboard" => {
                self.handle
                    .set_clipboard_enabled(r.enabled)
                    .await
                    .map_err(failure)?;
                clipboard_state(*self.handle.clipboard_state().borrow())
            }
            "clipboard_sync" => {
                self.handle.sync_clipboard_from_peer().map_err(failure)?;
                Value::Null
            }
            "terminal_open" => {
                let terminal = self
                    .handle
                    .open_terminal(&r.shell, r.rows, r.columns)
                    .await
                    .map_err(failure)?;
                let key = format!("terminal-{}", self.next.get());
                self.next.set(self.next.get() + 1);
                let (sender, commands) = mpsc::channel(16);
                self.terminals.borrow_mut().insert(key.clone(), sender);
                let id = self.id.clone();
                let terminal_id = key.clone();
                let task =
                    tokio::task::spawn_local(terminal_loop(terminal, commands, id, terminal_id));
                self.tasks.borrow_mut().push(task.abort_handle());
                json!(key)
            }
            "terminal_write" | "terminal_resize" | "terminal_close" => {
                let sender = self
                    .terminals
                    .borrow()
                    .get(&r.handle)
                    .cloned()
                    .ok_or_else(|| BridgeError::new("closed", "Terminal closed"))?;
                if r.kind == "terminal_close" {
                    self.terminals.borrow_mut().remove(&r.handle);
                }
                let (reply, received) = oneshot::channel();
                sender
                    .send((r, reply))
                    .await
                    .map_err(|_| BridgeError::new("closed", "Terminal closed"))?;
                received
                    .await
                    .map_err(|_| BridgeError::new("closed", "Terminal closed"))??;
                Value::Null
            }
            "forward_open" => {
                let forward = self
                    .handle
                    .open_port_forward(r.port, r.host, r.remote_port)
                    .await
                    .map_err(failure)?;
                let key = format!("forward-{}", self.next.get());
                self.next.set(self.next.get() + 1);
                let address = forward.local_addr().to_string();
                let mut connections = forward.connections();
                let (id, handle) = (self.id.clone(), key.clone());
                let task = tokio::task::spawn_local(async move {
                    while connections.changed().await.is_ok() {
                        let connections = *connections.borrow_and_update();
                        emit(NativeEvent {
                            kind: "forward".into(),
                            session_id: id.clone(),
                            text: json!({"handle":handle,"connections":connections}).to_string(),
                            ..Default::default()
                        });
                    }
                });
                self.tasks.borrow_mut().push(task.abort_handle());
                self.forwards.borrow_mut().insert(key.clone(), forward);
                json!({"id":key,"address":address})
            }
            "forward_probe" => {
                use kd_sdk::{FeatureError, TunnelStatus};

                let follows_login = self.windows.as_ref().is_some_and(|windows| {
                    crate::windows_sessions::active_epoch(&windows.subscribe().borrow()) != 0
                });
                match self.handle.probe_port(r.host, r.remote_port).await {
                    Ok(TunnelStatus::Success) if !follows_login => "open",
                    Ok(TunnelStatus::Success) | Err(FeatureError::Unavailable) => "loginBound",
                    Ok(TunnelStatus::Refused) => "refused",
                    Ok(TunnelStatus::PermissionDenied) | Err(FeatureError::PermissionDenied) => {
                        "denied"
                    }
                    Ok(_) => "unreachable",
                    Err(error) => return Err(failure(error)),
                }
                .into()
            }
            "forward_close" => {
                self.forwards.borrow_mut().remove(&r.handle);
                Value::Null
            }
            _ => {
                let files = self.files().await?;
                match r.kind.as_str() {
                    "list_remote" | "list_local" => {
                        let entries = if r.kind == "list_remote" {
                            files.list_remote(&r.path).await
                        } else {
                            files.list_local(&r.path).await
                        }
                        .map_err(failure)?;
                        json!(entries.into_iter().map(|entry| json!({"name":entry.name,"directory":entry.kind == kd_sdk::FileKind::Directory as i32,"size":entry.size,"modified":entry.modified_unix_ms})).collect::<Vec<_>>())
                    }
                    "remote_home" => json!(files.remote_home().await.map_err(failure)?),
                    "local_home" => json!(files.local_home()),
                    "upload" => job(files
                        .upload(r.paths, r.target, policy(&r.policy)?)
                        .map_err(failure)?),
                    "download" => job(files
                        .download(r.paths, r.target, policy(&r.policy)?)
                        .map_err(failure)?),
                    "pause" => {
                        files.pause(r.job).map_err(failure)?;
                        Value::Null
                    }
                    "resume" => {
                        files.resume(r.job).map_err(failure)?;
                        Value::Null
                    }
                    "cancel" => {
                        files.cancel(r.job).map_err(failure)?;
                        Value::Null
                    }
                    "conflict" => {
                        files
                            .resolve_conflict(r.job, policy(&r.policy)?, r.apply_all)
                            .map_err(failure)?;
                        Value::Null
                    }
                    "mkdir" => {
                        files.mkdir_remote(&r.path).await.map_err(failure)?;
                        Value::Null
                    }
                    "remove" => {
                        files.remove_remote(&r.path, true).await.map_err(failure)?;
                        Value::Null
                    }
                    "rename" => {
                        files
                            .rename_remote(&r.path, &r.target)
                            .await
                            .map_err(failure)?;
                        Value::Null
                    }
                    _ => {
                        return Err(BridgeError::new(
                            "invalid_argument",
                            "Unknown feature operation",
                        ));
                    }
                }
            }
        };
        Ok(value.to_string())
    }

    pub(crate) async fn send_clipboard(
        &self,
        content: ClipboardContentInfo,
    ) -> Result<(), BridgeError> {
        use kd_sdk::{ClipboardContent, FeatureError};
        let content = match (content.text, content.png) {
            (Some(text), None) => ClipboardContent::Text(text),
            (None, Some(png)) => ClipboardContent::Image(png),
            _ => return Err(BridgeError::new("invalid_argument", "Expected text or PNG")),
        };
        self.handle
            .send_clipboard(content)
            .await
            .map_err(|error| match error {
                FeatureError::Protocol(_) | FeatureError::Clipboard(_) => {
                    BridgeError::new("invalid_argument", error.to_string())
                }
                other => failure(other),
            })
    }

    pub(crate) async fn screenshot(
        &self,
        clipboard: bool,
    ) -> Result<crate::api::WorkspaceScreenshotInfo, BridgeError> {
        crate::workspace::screenshot(&self.handle, clipboard).await
    }
}
async fn terminal_loop(
    mut terminal: kd_sdk::Terminal,
    mut commands: mpsc::Receiver<(Request, Reply)>,
    id: String,
    handle: String,
) {
    loop {
        tokio::select! {
            command = commands.recv() => {
                let Some((r, reply)) = command else { break; };
                let result = match r.kind.as_str() {
                    "terminal_write" => match BASE64_STANDARD.decode(r.data) {
                        Ok(bytes) if bytes.len() <= 65536 => terminal.write(&bytes).await.map_err(failure),
                        _ => Err(BridgeError::new("invalid_argument", "Invalid terminal data")),
                    },
                    "terminal_resize" => terminal.resize(r.rows,r.columns).await.map_err(failure),
                    _ => terminal.close().await.map_err(failure),
                };
                let _ = reply.send(result);
                if r.kind == "terminal_close" { break; }
            }
            result = terminal.read() => {
                let (payload, done) = match result {
                    Ok(kd_sdk::TerminalEvent::Data(bytes)) => (json!({"handle":handle,"data":BASE64_STANDARD.encode(bytes)}),false),
                    Ok(kd_sdk::TerminalEvent::Exit(code)) => (json!({"handle":handle,"exit":code}),true),
                    Err(error) => (json!({"handle":handle,"error":error.to_string(),"exit":-1}),true),
                };
                emit(NativeEvent { kind: "terminal".into(), session_id:id.clone(), text:payload.to_string(), ..Default::default() });
                if done { break; }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[derive(Default)]
    struct FakeClipboard {
        state: std::sync::Mutex<(u64, Vec<kd_sdk::ClipboardContent>)>,
        events: std::sync::Mutex<Vec<std::sync::mpsc::Sender<kd_sdk::ClipboardEvent>>>,
    }
    impl kd_sdk::Clipboard for FakeClipboard {
        fn read(&self) -> Result<kd_sdk::ClipboardSnapshot, kd_sdk::ClipboardError> {
            let state = self.state.lock().unwrap();
            Ok(kd_sdk::ClipboardSnapshot {
                sequence: state.0,
                contents: state.1.clone(),
                file_provider: None,
            })
        }
        fn write_text(&self, text: &str) -> Result<(), kd_sdk::ClipboardError> {
            let sequence = {
                let mut state = self.state.lock().unwrap();
                state.0 += 1;
                state.1 = vec![kd_sdk::ClipboardContent::Text(text.into())];
                state.0
            };
            self.events
                .lock()
                .unwrap()
                .retain(|event| event.send(kd_sdk::ClipboardEvent { sequence }).is_ok());
            Ok(())
        }
        fn write_html(&self, _: &str, alt: &str) -> Result<(), kd_sdk::ClipboardError> {
            self.write_text(alt)
        }
        fn write_image(&self, _: &[u8]) -> Result<(), kd_sdk::ClipboardError> {
            unreachable!()
        }
        fn write_files_deferred(
            &self,
            _: Vec<kd_sdk::FileDescriptor>,
            _: std::sync::Arc<dyn kd_sdk::FileContentProvider>,
        ) -> Result<(), kd_sdk::ClipboardError> {
            unreachable!()
        }
        fn watch(&self) -> Result<kd_sdk::ClipboardEvents, kd_sdk::ClipboardError> {
            let (sender, receiver) = std::sync::mpsc::channel();
            self.events.lock().unwrap().push(sender);
            Ok(receiver)
        }
    }
    #[test]
    fn file_adapter_uses_real_encrypted_queue_and_directory_operations() {
        kd_sdk::run(async {
            let host_dir=tempfile::tempdir().unwrap();
            let viewer_dir=tempfile::tempdir().unwrap();
            let remote_root=host_dir.path().join("files"); std::fs::create_dir(&remote_root).unwrap();
            std::fs::write(viewer_dir.path().join("example.txt"),b"bridge encrypted file round trip").unwrap();
            std::fs::create_dir(viewer_dir.path().join("received")).unwrap();
            use kd_sdk::Clipboard;
            let host_clip=std::sync::Arc::new(FakeClipboard::default());
            let viewer_clip=std::sync::Arc::new(FakeClipboard::default());
            let host_node=kd_sdk::KubeDesk::builder().data_dir(host_dir.path().join("state")).server("").listen("127.0.0.1:0".parse().unwrap()).build().unwrap();
            let mut host=host_node.host(kd_sdk::HostOptions { approval:kd_sdk::Approval::Auto,pattern:true,clipboard:Some(host_clip.clone()),policy:kd_sdk::HostPolicy {file_root:Some(remote_root.clone()),..Default::default()},..Default::default() }).await.unwrap();
            let viewer=kd_sdk::KubeDesk::builder().data_dir(viewer_dir.path().join("state")).server("").build().unwrap();
            let mut session=viewer.connect_direct(host_node.local_addr().unwrap(),None,kd_sdk::ConnectOptions {clipboard:Some(viewer_clip.clone()),permissions:vec![kd_sdk::Permission::FileRead,kd_sdk::Permission::FileWrite,kd_sdk::Permission::ClipboardRead,kd_sdk::Permission::ClipboardWrite,kd_sdk::Permission::Chat],..Default::default()}).await.unwrap();
            let adapter=Features::new(session.session_id().into(),&session,viewer_dir.path().into());
            let wait=|files:FileTransfer,id:u64| async move {
                let mut changes=files.jobs();
                tokio::time::timeout(std::time::Duration::from_secs(15),async {
                    loop {
                        let finished=files.current_jobs().into_iter().find(|job|job.id==id && matches!(job.state,kd_sdk::TransferState::Done|kd_sdk::TransferState::Failed));
                        if let Some(job)=finished { assert_eq!(job.state,kd_sdk::TransferState::Done,"{job:?}"); break; }
                        changes.changed().await.unwrap();
                    }
                }).await.unwrap();
            };
            let result=adapter.call(r#"{"kind":"upload","paths":["example.txt"],"target":"","policy":"overwrite"}"#).await.unwrap();
            let id=serde_json::from_str::<Value>(&result).unwrap()["id"].as_str().unwrap().parse().unwrap();
            wait(adapter.files().await.unwrap().clone(),id).await;
            assert_eq!(std::fs::read(remote_root.join("example.txt")).unwrap(),b"bridge encrypted file round trip");
            let entries:Value=serde_json::from_str(&adapter.call(r#"{"kind":"list_remote","path":""}"#).await.unwrap()).unwrap();
            assert_eq!(entries[0]["name"],"example.txt");
            let result=adapter.call(r#"{"kind":"download","paths":["example.txt"],"target":"received","policy":"overwrite"}"#).await.unwrap();
            let id=serde_json::from_str::<Value>(&result).unwrap()["id"].as_str().unwrap().parse().unwrap();
            wait(adapter.files().await.unwrap().clone(),id).await;
            assert_eq!(std::fs::read(viewer_dir.path().join("received/example.txt")).unwrap(),b"bridge encrypted file round trip");
            adapter.call(r#"{"kind":"mkdir","path":"new"}"#).await.unwrap();
            adapter.call(r#"{"kind":"rename","path":"new","target":"renamed"}"#).await.unwrap();
            adapter.call(r#"{"kind":"remove","path":"renamed"}"#).await.unwrap();
            assert!(!remote_root.join("renamed").exists());
            adapter.call(r#"{"kind":"clipboard","enabled":true}"#).await.unwrap();
            tokio::time::timeout(std::time::Duration::from_secs(5),async {
                while host_clip.events.lock().unwrap().is_empty() || viewer_clip.events.lock().unwrap().is_empty() { tokio::task::yield_now().await; }
            }).await.unwrap();
            let mut host_clipboard = host.features(session.session_id()).unwrap().clipboard_state();
            tokio::time::timeout(std::time::Duration::from_secs(5), host_clipboard.wait_for(|state| state.enabled))
                .await.unwrap().unwrap();
            host_clip.write_text("host test text").unwrap();
            tokio::time::timeout(std::time::Duration::from_secs(5),async {
                loop { if viewer_clip.read().unwrap().contents.iter().any(|content|matches!(content,kd_sdk::ClipboardContent::Text(text) if text=="host test text")) {break;} tokio::time::sleep(std::time::Duration::from_millis(20)).await; }
            }).await.unwrap();
            viewer_clip.write_text("viewer test text").unwrap();
            tokio::time::timeout(std::time::Duration::from_secs(5),async {
                loop { if host_clip.read().unwrap().contents.iter().any(|content|matches!(content,kd_sdk::ClipboardContent::Text(text) if text=="viewer test text")) {break;} tokio::time::sleep(std::time::Duration::from_millis(20)).await; }
            }).await.unwrap();
            adapter.call(r#"{"kind":"clipboard","enabled":false}"#).await.unwrap();
            drop(adapter); session.close().await.unwrap(); host.stop().await.unwrap();
        }).unwrap();
    }
}
