#[cfg(any(
    feature = "files",
    feature = "clipboard",
    feature = "terminal",
    feature = "tunnel"
))]
use super::error::params;
use super::{RpcError, client::Client, error::Result};
#[cfg(feature = "terminal")]
use crate::TerminalEvent;
#[cfg(feature = "files")]
use crate::{ConflictPolicy, FileTransfer, TransferJob};
#[cfg(any(
    feature = "files",
    feature = "clipboard",
    feature = "terminal",
    feature = "tunnel"
))]
use serde::Deserialize;
use serde_json::Value;
#[cfg(any(
    feature = "files",
    feature = "clipboard",
    feature = "terminal",
    feature = "tunnel"
))]
use serde_json::json;
use std::rc::Rc;
#[cfg(feature = "terminal")]
use tokio::sync::{mpsc, oneshot};

#[cfg(feature = "clipboard")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Clipboard {
    session_id: String,
    enabled: bool,
}
#[cfg(feature = "files")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FilesOpen {
    session_id: String,
    local_root: std::path::PathBuf,
}
#[cfg(feature = "files")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FilePath {
    session_id: String,
    #[serde(default)]
    path: String,
}
#[cfg(feature = "files")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Remove {
    session_id: String,
    path: String,
    #[serde(default)]
    recursive: bool,
}
#[cfg(feature = "files")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Rename {
    session_id: String,
    from: String,
    to: String,
}
#[cfg(feature = "files")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Transfer {
    session_id: String,
    paths: Vec<String>,
    #[serde(default)]
    target: String,
    #[serde(default)]
    policy: Policy,
}
#[cfg(feature = "files")]
#[derive(Clone, Copy, Default, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Policy {
    #[default]
    Ask,
    Overwrite,
    Skip,
    Rename,
}
#[cfg(feature = "files")]
impl From<Policy> for ConflictPolicy {
    fn from(value: Policy) -> Self {
        match value {
            Policy::Ask => Self::Ask,
            Policy::Overwrite => Self::Overwrite,
            Policy::Skip => Self::Skip,
            Policy::Rename => Self::Rename,
        }
    }
}
#[cfg(feature = "files")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Job {
    session_id: String,
    task_id: u64,
}
#[cfg(feature = "files")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Conflict {
    session_id: String,
    task_id: u64,
    policy: Policy,
    #[serde(default)]
    apply_to_all: bool,
}
#[cfg(feature = "terminal")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TerminalOpen {
    session_id: String,
    #[serde(default)]
    shell: String,
    rows: u32,
    columns: u32,
}
#[cfg(feature = "terminal")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TerminalId {
    session_id: String,
    terminal_id: String,
}
#[cfg(feature = "terminal")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TerminalWrite {
    session_id: String,
    terminal_id: String,
    data: Vec<u8>,
}
#[cfg(feature = "terminal")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TerminalResize {
    session_id: String,
    terminal_id: String,
    rows: u32,
    columns: u32,
}
#[cfg(feature = "tunnel")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ForwardOpen {
    session_id: String,
    #[serde(default)]
    local_port: u16,
    remote_host: String,
    remote_port: u16,
}
#[cfg(feature = "tunnel")]
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ForwardClose {
    session_id: String,
    forward_id: String,
}

#[cfg(feature = "terminal")]
pub(super) enum TerminalCommand {
    Write(Vec<u8>, oneshot::Sender<crate::Result<()>>),
    Resize(u32, u32, oneshot::Sender<crate::Result<()>>),
    Close(oneshot::Sender<crate::Result<()>>),
}
#[cfg(feature = "files")]
fn job_value(job: &TransferJob) -> Value {
    json!({"task_id":job.id,"direction":format!("{:?}",job.direction).to_ascii_lowercase(),"sources":job.sources,"target":job.target,"total_bytes":job.total_bytes,"done_bytes":job.done_bytes,"bytes_per_second":job.bytes_per_second,"state":format!("{:?}",job.state).to_ascii_lowercase(),"conflict":job.conflict.as_ref().map(|(id,path)|json!({"conflict_id":id,"path":path})),"error":job.error})
}
impl Client {
    #[cfg(feature = "files")]
    fn files(&self, id: &str) -> Result<FileTransfer> {
        self.entry(id)?
            .files
            .borrow()
            .clone()
            .ok_or_else(|| RpcError::protocol(-32000, "open the session file queue first"))
    }
    #[cfg(feature = "terminal")]
    async fn terminal_command(
        &self,
        session_id: &str,
        terminal_id: &str,
        command: TerminalCommand,
        reply: oneshot::Receiver<crate::Result<()>>,
    ) -> Result<Value> {
        let sender = self
            .entry(session_id)?
            .terminals
            .borrow()
            .get(terminal_id)
            .cloned()
            .ok_or_else(|| RpcError::app("not_found", "terminal does not exist"))?;
        sender
            .send(command)
            .await
            .map_err(|_| RpcError::app("not_found", "terminal closed"))?;
        reply
            .await
            .map_err(|_| RpcError::app("network", "terminal command interrupted"))??;
        Ok(json!({}))
    }
    pub async fn feature_call(self: &Rc<Self>, method: &str, _value: Value) -> Result<Value> {
        if !super::known_method(method) {
            return Err(RpcError::protocol(-32601, "method not found"));
        }
        let feature = if method.starts_with("session.files.") {
            Some((cfg!(feature = "files"), "files"))
        } else if method.starts_with("session.terminal.") {
            Some((cfg!(feature = "terminal"), "terminal"))
        } else if method.starts_with("session.forward.") {
            Some((cfg!(feature = "tunnel"), "tunnel"))
        } else if method == "session.clipboard.set_enabled" {
            Some((cfg!(feature = "clipboard"), "clipboard"))
        } else {
            None
        };
        if let Some((false, name)) = feature {
            return Err(crate::Error::Unsupported(name).into());
        }
        match method {
            #[cfg(feature = "clipboard")]
            "session.clipboard.set_enabled" => {
                let args: Clipboard = params(_value)?;
                self.entry(&args.session_id)?
                    .features
                    .set_clipboard_enabled(args.enabled)
                    .await
                    .map_err(crate::Error::from)?;
                Ok(json!({}))
            }
            #[cfg(feature = "files")]
            "session.files.open" => {
                let args: FilesOpen = params(_value)?;
                let entry = self.entry(&args.session_id)?;
                if entry.files.borrow().is_some() {
                    return Err(RpcError::protocol(-32000, "file queue is already open"));
                }
                let files = entry
                    .features
                    .files(args.local_root)
                    .await
                    .map_err(crate::Error::from)?;
                let mut jobs = files.jobs();
                *entry.files.borrow_mut() = Some(files);
                let output = self.output.clone();
                let id = entry.id.clone();
                let mut done = entry.done.subscribe();
                self.spawn(async move {loop {tokio::select! {_=done.changed()=>break,change=jobs.changed()=>{if change.is_err(){break;}let values:Vec<_>=jobs.borrow_and_update().iter().map(job_value).collect();output.event("session.files.jobs",json!({"session_id":id,"jobs":values})).await;}}}});
                Ok(json!({}))
            }
            #[cfg(feature = "files")]
            "session.files.list" | "session.files.list_local" | "session.files.mkdir" => {
                let args: FilePath = params(_value)?;
                let files = self.files(&args.session_id)?;
                if method == "session.files.mkdir" {
                    files
                        .mkdir_remote(&args.path)
                        .await
                        .map_err(crate::Error::from)?;
                    return Ok(json!({}));
                }
                let entries = if method == "session.files.list" {
                    files.list_remote(&args.path).await
                } else {
                    files.list_local(&args.path).await
                }
                .map_err(crate::Error::from)?;
                Ok(json!(entries.into_iter().map(|e|json!({"name":e.name,"relative_path":e.relative_path,"kind":e.kind,"size":e.size,"modified_unix_ms":e.modified_unix_ms})).collect::<Vec<_>>()))
            }
            #[cfg(feature = "files")]
            "session.files.remove" => {
                let args: Remove = params(_value)?;
                self.files(&args.session_id)?
                    .remove_remote(&args.path, args.recursive)
                    .await
                    .map_err(crate::Error::from)?;
                Ok(json!({}))
            }
            #[cfg(feature = "files")]
            "session.files.rename" => {
                let args: Rename = params(_value)?;
                self.files(&args.session_id)?
                    .rename_remote(&args.from, &args.to)
                    .await
                    .map_err(crate::Error::from)?;
                Ok(json!({}))
            }
            #[cfg(feature = "files")]
            "session.files.upload" | "session.files.download" => {
                let args: Transfer = params(_value)?;
                let files = self.files(&args.session_id)?;
                let job = if method == "session.files.upload" {
                    files.upload(args.paths, args.target, args.policy.into())
                } else {
                    files.download(args.paths, args.target, args.policy.into())
                }
                .map_err(crate::Error::from)?;
                Ok(job_value(&job))
            }
            #[cfg(feature = "files")]
            "session.files.jobs" => {
                let args: super::types::SessionId = params(_value)?;
                Ok(json!(
                    self.files(&args.session_id)?
                        .current_jobs()
                        .iter()
                        .map(job_value)
                        .collect::<Vec<_>>()
                ))
            }
            #[cfg(feature = "files")]
            "session.files.pause" | "session.files.resume" | "session.files.cancel" => {
                let args: Job = params(_value)?;
                let files = self.files(&args.session_id)?;
                match method {
                    "session.files.pause" => files.pause(args.task_id),
                    "session.files.resume" => files.resume(args.task_id),
                    _ => files.cancel(args.task_id),
                }
                .map_err(crate::Error::from)?;
                Ok(json!({}))
            }
            #[cfg(feature = "files")]
            "session.files.resolve_conflict" => {
                let args: Conflict = params(_value)?;
                self.files(&args.session_id)?
                    .resolve_conflict(args.task_id, args.policy.into(), args.apply_to_all)
                    .map_err(crate::Error::from)?;
                Ok(json!({}))
            }
            #[cfg(feature = "terminal")]
            "session.terminal.open" => {
                let args: TerminalOpen = params(_value)?;
                let entry = self.entry(&args.session_id)?;
                if entry.terminals.borrow().len() >= 16 {
                    return Err(RpcError::app("rate_limited", "terminal limit reached"));
                }
                let mut terminal = entry
                    .features
                    .open_terminal(&args.shell, args.rows, args.columns)
                    .await
                    .map_err(crate::Error::from)?;
                let id = self.resource_id("t");
                let (commands, mut incoming) = mpsc::channel(16);
                entry.terminals.borrow_mut().insert(id.clone(), commands);
                let output = self.output.clone();
                let terminal_id = id.clone();
                let weak = Rc::downgrade(&entry);
                let session_id = entry.id.clone();
                let mut done = entry.done.subscribe();
                self.spawn(async move {
                    let mut exit=None;
                    loop {tokio::select! {
                        _=done.changed()=>break,
                        command=incoming.recv()=>match command {
                            Some(TerminalCommand::Write(data,reply))=>{let _=reply.send(terminal.write(&data).await.map_err(crate::Error::from));},
                            Some(TerminalCommand::Resize(rows,columns,reply))=>{let _=reply.send(terminal.resize(rows,columns).await.map_err(crate::Error::from));},
                            Some(TerminalCommand::Close(reply))=>{let _=reply.send(terminal.close().await.map_err(crate::Error::from));break;},
                            None=>break,
                        },
                        event=terminal.read()=>match event {
                            Ok(TerminalEvent::Data(data))=>output.event("session.terminal.data",json!({"session_id":session_id,"terminal_id":terminal_id,"data":data})).await,
                            Ok(TerminalEvent::Exit(code))=>{exit=Some(code);break;},
                            Err(error)=>{output.event("session.error",json!({"session_id":session_id,"message":error.to_string()})).await;break;},
                        }
                    }}
                    if let Some(entry)=weak.upgrade() {entry.terminals.borrow_mut().remove(&terminal_id);}
                    output.event("session.terminal.ended",json!({"session_id":session_id,"terminal_id":terminal_id,"exit_code":exit})).await;
                });
                Ok(json!({"terminal_id":id}))
            }
            #[cfg(feature = "terminal")]
            "session.terminal.write" => {
                let args: TerminalWrite = params(_value)?;
                if args.data.len() > 65536 {
                    return Err(RpcError::protocol(
                        -32602,
                        "terminal data exceeds 65536 bytes",
                    ));
                }
                let (send, recv) = oneshot::channel();
                self.terminal_command(
                    &args.session_id,
                    &args.terminal_id,
                    TerminalCommand::Write(args.data, send),
                    recv,
                )
                .await
            }
            #[cfg(feature = "terminal")]
            "session.terminal.resize" => {
                let args: TerminalResize = params(_value)?;
                let (send, recv) = oneshot::channel();
                self.terminal_command(
                    &args.session_id,
                    &args.terminal_id,
                    TerminalCommand::Resize(args.rows, args.columns, send),
                    recv,
                )
                .await
            }
            #[cfg(feature = "terminal")]
            "session.terminal.close" => {
                let args: TerminalId = params(_value)?;
                let (send, recv) = oneshot::channel();
                self.terminal_command(
                    &args.session_id,
                    &args.terminal_id,
                    TerminalCommand::Close(send),
                    recv,
                )
                .await
            }
            #[cfg(feature = "tunnel")]
            "session.forward.open" => {
                let args: ForwardOpen = params(_value)?;
                let entry = self.entry(&args.session_id)?;
                if entry.forwards.borrow().len() >= 16 {
                    return Err(RpcError::app("rate_limited", "forward limit reached"));
                }
                let forward = entry
                    .features
                    .open_port_forward(args.local_port, args.remote_host, args.remote_port)
                    .await
                    .map_err(crate::Error::from)?;
                let address = forward.local_addr();
                let id = self.resource_id("f");
                entry.forwards.borrow_mut().insert(id.clone(), forward);
                self.output.event("session.forward.started",json!({"session_id":entry.id,"forward_id":id,"local_addr":address.to_string()})).await;
                Ok(json!({"forward_id":id,"local_addr":address.to_string()}))
            }
            #[cfg(feature = "tunnel")]
            "session.forward.close" => {
                let args: ForwardClose = params(_value)?;
                self.entry(&args.session_id)?
                    .forwards
                    .borrow_mut()
                    .remove(&args.forward_id)
                    .ok_or_else(|| RpcError::app("not_found", "forward does not exist"))?
                    .close();
                self.output
                    .event(
                        "session.forward.ended",
                        json!({"session_id":args.session_id,"forward_id":args.forward_id}),
                    )
                    .await;
                Ok(json!({}))
            }
            _ => Err(RpcError::protocol(-32601, "method not found")),
        }
    }
}
