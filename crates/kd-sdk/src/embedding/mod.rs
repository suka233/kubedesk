//! JSON-RPC application service shared by process and C integrations.
//!
//! Run on a main-thread Tokio `LocalSet` for native hosting. Callbacks and wire
//! transports belong to the embedding application; this service never opens UI.

use std::{
    cell::{Cell, RefCell},
    rc::Rc,
};

use serde_json::{Value, json};
use tokio::{sync::mpsc, task::JoinSet};

mod assistance;
mod channels;
mod client;
mod error;
mod hosting;

mod types;

use client::Client;
use error::Result;
pub use error::RpcError;

#[derive(Clone)]
pub(super) struct Output(pub mpsc::Sender<Value>);
impl Output {
    pub async fn event(&self, method: &str, params: Value) {
        let _ = self
            .0
            .send(json!({"jsonrpc":"2.0", "method":method, "params":params}))
            .await;
    }
    async fn reply(&self, id: Value, result: Result<Value>) {
        let value = match result {
            Ok(value) => json!({"jsonrpc":"2.0", "id":id, "result":value}),
            Err(error) => json!({"jsonrpc":"2.0", "id":id, "error":error.value()}),
        };
        let _ = self.0.send(value).await;
    }
}

struct Request {
    id: Option<Value>,
    method: String,
    params: Value,
}
impl Request {
    fn parse(value: Value) -> Result<Self> {
        let invalid = || RpcError::protocol(-32600, "expected a JSON-RPC 2.0 request object");
        let object = value.as_object().ok_or_else(invalid)?;
        if object.get("jsonrpc").and_then(Value::as_str) != Some("2.0") {
            return Err(invalid());
        }
        let method = object
            .get("method")
            .and_then(Value::as_str)
            .ok_or_else(invalid)?
            .to_owned();
        let id = object.get("id").cloned();
        if id
            .as_ref()
            .is_some_and(|id| !id.is_null() && !id.is_number() && !id.is_string())
        {
            return Err(invalid());
        }
        let params = object.get("params").cloned().unwrap_or_else(|| json!({}));
        Ok(Self { id, method, params })
    }
}

fn known_method(method: &str) -> bool {
    matches!(
        method,
        "approval.respond"
            | "connect"
            | "guest.create"
            | "host.discovery.set"
            | "host.permissions.set"
            | "lan.discover"
            | "wake"
            | "session.audio.set"
            | "session.privacy.set"
            | "session.power"
            | "session.recording.set"
            | "session.view_only.set"
            | "host.refresh_password"
            | "host.set_password"
            | "host.start"
            | "host.stop"
            | "session.chat.send"
            | "session.clipboard.set_enabled"
            | "session.close"
            | "session.files.cancel"
            | "session.files.download"
            | "session.files.jobs"
            | "session.files.list"
            | "session.files.list_local"
            | "session.files.mkdir"
            | "session.files.open"
            | "session.files.pause"
            | "session.files.remove"
            | "session.files.rename"
            | "session.files.resolve_conflict"
            | "session.files.resume"
            | "session.files.upload"
            | "session.forward.close"
            | "session.forward.open"
            | "session.input.send"
            | "session.terminal.close"
            | "session.terminal.open"
            | "session.terminal.resize"
            | "session.terminal.write"
            | "sessions.disconnect"
            | "sessions.list"
    )
}

struct Service {
    client: RefCell<Option<Rc<Client>>>,
    initializing: Cell<bool>,
    output: Output,
    pattern: bool,
    clipboard: Option<std::sync::Arc<dyn crate::Clipboard>>,
}

struct Initializing<'a>(&'a Cell<bool>);
impl Drop for Initializing<'_> {
    fn drop(&mut self) {
        self.0.set(false);
    }
}

impl Service {
    async fn call(&self, method: &str, params: Value) -> Result<Value> {
        if !params.is_object() {
            return Err(RpcError::protocol(-32602, "params must be an object"));
        }
        if method == "initialize" {
            if self.client.borrow().is_some() || self.initializing.replace(true) {
                return Err(RpcError::protocol(
                    -32000,
                    "client is already initialized or initializing",
                ));
            }
            let _initializing = Initializing(&self.initializing);
            let (client, result) = Client::initialize(
                error::params(params)?,
                self.output.clone(),
                self.pattern,
                self.clipboard.clone(),
            )
            .await?;
            *self.client.borrow_mut() = Some(client);
            return Ok(result);
        }
        let client = self.client.borrow().clone().ok_or_else(|| {
            if known_method(method) {
                RpcError::protocol(-32000, "initialize must succeed before this method")
            } else {
                RpcError::protocol(-32601, "method not found")
            }
        })?;
        client.call(method, params).await
    }
}

/// Runs one bounded request/event stream until shutdown, transport EOF or output loss.
///
/// `pattern` substitutes synthetic capture and a no-op input injector for local
/// tests. It does not change authentication, encryption or authorization.
pub async fn serve(requests: mpsc::Receiver<Value>, output: mpsc::Sender<Value>, pattern: bool) {
    serve_with_options(
        requests,
        output,
        Options {
            pattern,
            ..Default::default()
        },
    )
    .await;
}

/// Application-owned resources for the JSON-RPC service.
#[derive(Default)]
pub struct Options {
    /// Uses synthetic capture and a no-op input injector.
    pub pattern: bool,
    /// Uses an application clipboard instead of opening the native clipboard.
    pub clipboard: Option<std::sync::Arc<dyn crate::Clipboard>>,
}

/// Runs JSON-RPC using the same public SDK APIs with caller-owned resources.
pub async fn serve_with_options(
    mut requests: mpsc::Receiver<Value>,
    output: mpsc::Sender<Value>,
    options: Options,
) {
    let service = Rc::new(Service {
        client: RefCell::new(None),
        initializing: Cell::new(false),
        output: Output(output.clone()),
        pattern: options.pattern,
        clipboard: options.clipboard,
    });
    let mut calls = JoinSet::new();
    let mut shutdown = None;
    loop {
        tokio::select! {
            _ = output.closed() => break,
            value = requests.recv() => {
                let Some(value) = value else { break; };
                let request = match Request::parse(value) {
                    Ok(request) => request,
                    Err(error) => { service.output.reply(Value::Null, Err(error)).await; continue; }
                };
                if request.method == "shutdown" {
                    if request.params.as_object().is_some_and(|params| params.is_empty()) { shutdown = Some(request); break; }
                    if let Some(id) = request.id { service.output.reply(id, Err(RpcError::protocol(-32602, "shutdown takes no parameters"))).await; }
                    continue;
                }
                if calls.len() >= 64 {
                    if let Some(id) = request.id { service.output.reply(id, Err(RpcError::app("rate_limited", "too many pending calls"))).await; }
                    continue;
                }
                let service = service.clone();
                calls.spawn_local(async move {
                    let result = service.call(&request.method, request.params).await;
                    if let Some(id) = request.id { service.output.reply(id, result).await; }
                });
            }
            Some(_) = calls.join_next(), if !calls.is_empty() => {},
        }
    }
    calls.abort_all();
    while calls.join_next().await.is_some() {}
    let client = service.client.borrow_mut().take();
    if let Some(client) = client {
        client.stop().await;
    }
    if let Some(request) = shutdown
        && let Some(id) = request.id
    {
        service.output.reply(id, Ok(json!({}))).await;
    }
}
