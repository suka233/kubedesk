use anyhow::{Context, Result, bail, ensure};
use base64::{Engine, prelude::BASE64_STANDARD};
use clap::Args;
use kd_sdk::{AgentClient, AgentStatus, RemoteSession};
use serde_json::{Value, json};
use std::{collections::HashMap, path::PathBuf};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt};

#[derive(Args)]
pub struct Access {
    #[arg(long, env = "KD_SERVER")]
    server: String,
    #[arg(long, env = "KD_AGENT_TOKEN", hide_env_values = true)]
    agent_token: String,
    #[arg(long, env = "KD_AGENT_PASSWORD", hide_env_values = true)]
    password: Option<String>,
    #[arg(long)]
    json: bool,
}
#[derive(Args)]
pub struct Target {
    id: String,
    #[command(flatten)]
    access: Access,
}
#[derive(Args)]
pub struct Exec {
    #[command(flatten)]
    target: Target,
    #[arg(long, default_value_t = 30000)]
    timeout_ms: u64,
    #[arg(long, default_value = "user")]
    identity: String,
    #[arg(long)]
    cwd: Option<String>,
    #[arg(last = true, required = true)]
    argv: Vec<String>,
}
#[derive(Args)]
pub struct Screenshot {
    #[command(flatten)]
    target: Target,
    #[arg(short = 'o', long)]
    output: PathBuf,
    #[arg(long)]
    display_id: Option<u64>,
}
#[derive(Args)]
pub struct Tree {
    #[command(flatten)]
    target: Target,
    #[arg(long)]
    window: Option<String>,
}
#[derive(Args)]
pub struct Click {
    #[command(flatten)]
    target: Target,
    #[arg(long)]
    window: Option<String>,
    #[arg(long)]
    name: String,
    #[arg(long)]
    role: Option<String>,
}
#[derive(Args)]
pub struct TypeText {
    #[command(flatten)]
    target: Target,
    text: String,
}
fn client(config: crate::ClientConfig, access: &Access) -> Result<AgentClient> {
    let desk = super::builder(config, Some(access.server.clone())).build()?;
    Ok(AgentClient::new(
        desk,
        &access.server,
        access.agent_token.clone(),
    )?)
}
fn output(value: &Value, json: bool) -> Result<()> {
    if json {
        println!("{value}");
    } else {
        println!("{}", serde_json::to_string_pretty(value)?);
    }
    Ok(())
}
pub async fn devices(config: crate::ClientConfig, access: Access) -> Result<()> {
    output(&client(config, &access)?.list_devices().await?, access.json)
}
async fn call(session: &RemoteSession, method: &str, params: Value) -> Result<Value> {
    let reply = session.agent_call(method, params).await?;
    ensure!(
        reply.status == AgentStatus::Ok,
        "{}: {}",
        reply.status.as_str_name(),
        reply.error
    );
    Ok(reply.result)
}
async fn once(
    config: crate::ClientConfig,
    target: Target,
    method: &str,
    params: Value,
) -> Result<Value> {
    tracing::debug!(method, "connecting agent command");
    let mut session = client(config, &target.access)?
        .connect(&target.id, target.access.password.clone())
        .await?;
    tracing::debug!(method, "agent command connected");
    let result = call(&session, method, params).await;
    tracing::debug!(method, success = result.is_ok(), "agent command replied");
    let closed = session.close().await;
    tracing::debug!(method, success = closed.is_ok(), "agent command closed");
    let value = result?;
    closed?;
    Ok(value)
}
pub async fn exec(config: crate::ClientConfig, args: Exec) -> Result<()> {
    let json = args.target.access.json;
    let value = once(config,args.target,"exec",json!({"argv":args.argv,"timeout_ms":args.timeout_ms,"identity":args.identity,"cwd":args.cwd})).await?;
    output(&value, json)?;
    ensure!(value["timed_out"] != true, "command timed out");
    ensure!(value["exit_code"] == 0, "remote command failed");
    Ok(())
}
pub async fn windows(config: crate::ClientConfig, target: Target) -> Result<()> {
    let json = target.access.json;
    output(
        &once(config, target, "list_windows", json!({})).await?,
        json,
    )
}
pub async fn tree(config: crate::ClientConfig, args: Tree) -> Result<()> {
    let json = args.target.access.json;
    output(
        &once(
            config,
            args.target,
            "ui_tree",
            json!({"window":args.window}),
        )
        .await?,
        json,
    )
}
pub async fn type_text(config: crate::ClientConfig, args: TypeText) -> Result<()> {
    let json = args.target.access.json;
    output(
        &once(config, args.target, "type_text", json!({"text":args.text})).await?,
        json,
    )
}
pub async fn click(config: crate::ClientConfig, args: Click) -> Result<()> {
    let mut session = client(config, &args.target.access)?
        .connect(&args.target.id, args.target.access.password.clone())
        .await?;
    let result = async {
        let nodes = call(
            &session,
            "ui_find",
            json!({"name":args.name,"role":args.role,"window":args.window}),
        )
        .await?;
        let nodes = nodes.as_array().context("invalid control response")?;
        ensure!(
            nodes.len() == 1,
            "expected exactly one matching control; found {}",
            nodes.len()
        );
        call(
            &session,
            "ui_action",
            json!({"element_id":nodes[0]["id"],"action":"invoke"}),
        )
        .await
    }
    .await;
    let closed = session.close().await;
    let value = result?;
    closed?;
    output(&value, args.target.access.json)
}
pub async fn screenshot(config: crate::ClientConfig, args: Screenshot) -> Result<()> {
    let mut value = once(
        config,
        args.target,
        "screenshot",
        json!({"display_id":args.display_id}),
    )
    .await?;
    let png = value["patches"][0]["png_base64"]
        .as_str()
        .context("full screenshot missing PNG")?;
    std::fs::write(&args.output, BASE64_STANDARD.decode(png)?)?;
    value["patches"][0]
        .as_object_mut()
        .context("invalid screenshot patch")?
        .remove("png_base64");
    value["output"] = args.output.to_string_lossy().as_ref().into();
    output(&value, true)
}

struct Runtime {
    client: AgentClient,
    password: Option<String>,
    sessions: HashMap<String, RemoteSession>,
    forwards: HashMap<String, (String, kd_sdk::PortForward)>,
    next_forward: u64,
}
fn string<'a>(params: &'a Value, name: &str) -> Result<&'a str> {
    params
        .get(name)
        .and_then(Value::as_str)
        .with_context(|| format!("{name} is required"))
}
impl Runtime {
    async fn tool(&mut self, name: &str, params: Value) -> Result<Value> {
        match name {
            "list_devices" => return Ok(self.client.list_devices().await?),
            "connect" => {
                ensure!(self.sessions.len() < 16, "session limit reached");
                let session = self
                    .client
                    .connect(string(&params, "device_id")?, self.password.clone())
                    .await?;
                let id = session.session_id().to_owned();
                self.sessions.insert(id.clone(), session);
                return Ok(json!({"session_id":id}));
            }
            "port_forward_close" => {
                let id = string(&params, "forward_id")?;
                let (_, forward) = self.forwards.remove(id).context("unknown forward_id")?;
                forward.close();
                return Ok(json!({"closed":true}));
            }
            _ => {}
        }
        let id = string(&params, "session_id")?.to_owned();
        if name == "disconnect" {
            let mut session = self.sessions.remove(&id).context("unknown session_id")?;
            self.forwards.retain(|_, (session, _)| session != &id);
            session.close().await?;
            return Ok(json!({"disconnected":true}));
        }
        let session = self.sessions.get(&id).context("unknown session_id")?;
        match name {
            "list_dir" | "upload" | "download" => transfer(session, name, &params).await,
            "port_forward_open" => {
                ensure!(self.forwards.len() < 32, "forward limit reached");
                let local = params
                    .get("local_port")
                    .and_then(Value::as_u64)
                    .unwrap_or(0);
                let remote = params
                    .get("remote_port")
                    .and_then(Value::as_u64)
                    .context("remote_port is required")?;
                let forward = session
                    .open_port_forward(
                        u16::try_from(local)?,
                        string(&params, "remote_host")?,
                        u16::try_from(remote)?,
                    )
                    .await?;
                let forward_id = format!("forward-{}", self.next_forward);
                self.next_forward += 1;
                let address = forward.local_addr().to_string();
                self.forwards.insert(forward_id.clone(), (id, forward));
                Ok(json!({"forward_id":forward_id,"local_addr":address}))
            }
            _ => {
                let mut params = params;
                params
                    .as_object_mut()
                    .context("arguments must be an object")?
                    .remove("session_id");
                call(session, name, params).await
            }
        }
    }
    async fn close(&mut self) {
        self.forwards.clear();
        for (_, mut session) in self.sessions.drain() {
            let _ = session.close().await;
        }
    }
}
async fn transfer(session: &RemoteSession, name: &str, params: &Value) -> Result<Value> {
    let (root, source, target) = match name {
        "upload" => {
            let source = std::fs::canonicalize(string(params, "local_path")?)?;
            (
                source
                    .parent()
                    .context("local_path requires a parent directory")?
                    .to_path_buf(),
                source
                    .file_name()
                    .context("local_path requires a filename")?
                    .to_string_lossy()
                    .into_owned(),
                string(params, "remote_dir")?.to_owned(),
            )
        }
        "download" => (
            std::fs::canonicalize(string(params, "local_dir")?)?,
            string(params, "remote_path")?.to_owned(),
            String::new(),
        ),
        _ => (std::env::current_dir()?, String::new(), String::new()),
    };
    let files = session.files(root).await?;
    if name == "list_dir" {
        let entries = files
            .list_remote(params.get("path").and_then(Value::as_str).unwrap_or(""))
            .await?;
        return Ok(
            json!({"entries":entries.iter().map(|e| json!({"name":e.name,"path":e.relative_path,"size":e.size,"kind":e.kind})).collect::<Vec<_>>()}),
        );
    }
    let job = if name == "upload" {
        files.upload(vec![source], target, kd_sdk::ConflictPolicy::Overwrite)?
    } else {
        files.download(vec![source], target, kd_sdk::ConflictPolicy::Overwrite)?
    };
    let mut changes = files.jobs();
    tokio::time::timeout(std::time::Duration::from_secs(300), async {
        loop {
            if let Some(current) = changes.borrow_and_update().iter().find(|j| j.id == job.id) {
                match current.state {
                    kd_sdk::TransferState::Done => {
                        return Ok(json!({"completed":true,"bytes":current.done_bytes}));
                    }
                    kd_sdk::TransferState::Failed | kd_sdk::TransferState::Cancelled => {
                        bail!("{}", current.error.as_deref().unwrap_or("transfer failed"))
                    }
                    _ => {}
                }
            }
            changes.changed().await?;
        }
    })
    .await?
}

fn tools() -> Vec<Value> {
    let s = json!({"type":"string"});
    let n = json!({"type":"integer","minimum":0});
    let mut specs: Vec<(&str, &str, Value, Vec<&str>)> = vec![
        (
            "list_devices",
            "List devices visible to this agent token",
            json!({}),
            vec![],
        ),
        (
            "connect",
            "Open an encrypted agent session",
            json!({"device_id":s}),
            vec!["device_id"],
        ),
        ("disconnect", "Close an agent session", json!({}), vec![]),
        (
            "exec",
            "Execute an exact argv as the logged-in user",
            json!({"argv":{"type":"array","items":s,"minItems":1},"cwd":s,"timeout_ms":{"type":"integer","minimum":1,"maximum":300000},"identity":{"enum":["user","system","administrator"]}}),
            vec!["argv"],
        ),
        (
            "upload",
            "Upload a local file into a remote directory",
            json!({"local_path":s,"remote_dir":s}),
            vec!["local_path", "remote_dir"],
        ),
        (
            "download",
            "Download a remote file into a local directory",
            json!({"remote_path":s,"local_dir":s}),
            vec!["remote_path", "local_dir"],
        ),
        (
            "list_dir",
            "Browse a remote directory",
            json!({"path":s}),
            vec![],
        ),
        (
            "port_forward_open",
            "Open a loopback TCP forward",
            json!({"local_port":n,"remote_host":s,"remote_port":{"type":"integer","minimum":1,"maximum":65535}}),
            vec!["remote_host", "remote_port"],
        ),
        (
            "port_forward_close",
            "Close a TCP forward",
            json!({"forward_id":s}),
            vec!["forward_id"],
        ),
        (
            "screenshot",
            "Capture PNG patches with display geometry; since requests a delta",
            json!({"display_id":n,"since":n}),
            vec![],
        ),
        (
            "list_windows",
            "List window titles, processes, bounds and foreground state",
            json!({}),
            vec![],
        ),
        (
            "ui_tree",
            "Read a bounded accessibility tree",
            json!({"window":s,"window_id":n,"max_depth":{"type":"integer","minimum":0,"maximum":32},"max_nodes":{"type":"integer","minimum":1,"maximum":5000}}),
            vec![],
        ),
        (
            "ui_find",
            "Find retained controls by exact name, role or automation ID",
            json!({"window":s,"window_id":n,"name":s,"role":s,"automation_id":s,"max_depth":{"type":"integer","minimum":0,"maximum":32},"max_nodes":{"type":"integer","minimum":1,"maximum":5000}}),
            vec![],
        ),
        (
            "ui_action",
            "Act on a retained control without moving the mouse",
            json!({"element_id":{"type":"object","properties":{"generation":n,"index":n},"required":["generation","index"],"additionalProperties":false},"action":{"enum":["invoke","set_value","focus","expand","collapse","toggle"]},"value":s}),
            vec!["element_id", "action"],
        ),
        (
            "mouse",
            "Move, click or scroll; pauses when a person takes control",
            json!({"action":{"enum":["move","click","wheel"]},"display_id":n,"x":{"type":"number"},"y":{"type":"number"},"button":{"enum":["left","right","middle"]},"dx":{"type":"number"},"dy":{"type":"number"}}),
            vec!["action"],
        ),
        (
            "keyboard",
            "Press one HID usage with optional modifier usages",
            json!({"usage_code":n,"modifiers":{"type":"array","items":n}}),
            vec!["usage_code"],
        ),
        (
            "type_text",
            "Type committed Unicode text",
            json!({"text":s}),
            vec!["text"],
        ),
        (
            "agent.status",
            "Read the latched human handoff state",
            json!({}),
            vec![],
        ),
        (
            "agent.resume",
            "Request a hand-back confirmed locally by a person",
            json!({}),
            vec![],
        ),
    ];
    specs.iter_mut().map(|(name,description,properties,required)| {
        if !matches!(*name,"list_devices"|"connect"|"port_forward_close") {properties["session_id"]=s.clone();required.push("session_id");}
        json!({"name":name,"description":description,"inputSchema":{"type":"object","properties":properties,"required":required,"additionalProperties":false}})
    }).collect()
}
fn rpc_error(id: Value, code: i32, message: &str) -> Value {
    json!({"jsonrpc":"2.0","id":id,"error":{"code":code,"message":message}})
}

fn valid_arguments(value: &Value, schema: &Value) -> bool {
    if schema
        .get("enum")
        .and_then(Value::as_array)
        .is_some_and(|values| !values.contains(value))
    {
        return false;
    }
    match schema["type"].as_str() {
        Some("object") => {
            let Some(object) = value.as_object() else {
                return false;
            };
            if schema["required"].as_array().is_some_and(|keys| {
                keys.iter()
                    .any(|k| k.as_str().is_none_or(|key| !object.contains_key(key)))
            }) {
                return false;
            }
            for (key, value) in object {
                if let Some(property) = schema["properties"].get(key) {
                    if !valid_arguments(value, property) {
                        return false;
                    }
                } else if schema["additionalProperties"] == false {
                    return false;
                }
            }
        }
        Some("string") => {
            if !value.is_string() {
                return false;
            }
        }
        Some("integer") => {
            if value.as_u64().is_none() && value.as_i64().is_none() {
                return false;
            }
        }
        Some("number") => {
            if !value.is_number() {
                return false;
            }
        }
        Some("array") => {
            let Some(values) = value.as_array() else {
                return false;
            };
            if schema["minItems"]
                .as_u64()
                .is_some_and(|min| (values.len() as u64) < min)
                || values.iter().any(|v| !valid_arguments(v, &schema["items"]))
            {
                return false;
            }
        }
        _ => {}
    }
    if let Some(number) = value.as_f64()
        && (schema["minimum"].as_f64().is_some_and(|min| number < min)
            || schema["maximum"].as_f64().is_some_and(|max| number > max))
    {
        return false;
    }
    true
}
fn tool_result(name: &str, value: Value) -> Value {
    if name != "screenshot" {
        return json!({"content":[{"type":"text","text":value.to_string()}],"structuredContent":{"result":value},"isError":false});
    }
    let mut value = value;
    let mut content = Vec::new();
    if let Some(patches) = value["patches"].as_array_mut() {
        for patch in patches {
            if let Some(png) = patch.as_object_mut().and_then(|p| p.remove("png_base64")) {
                content.push(json!({"type":"image","data":png,"mimeType":"image/png"}));
            }
        }
    }
    content.push(json!({"type":"text","text":value.to_string()}));
    json!({"content":content,"structuredContent":{"result":value},"isError":false})
}

pub async fn mcp(config: crate::ClientConfig, access: Access) -> Result<()> {
    let mut runtime = Runtime {
        client: client(config, &access)?,
        password: access.password,
        sessions: HashMap::new(),
        forwards: HashMap::new(),
        next_forward: 1,
    };
    let mut input = tokio::io::BufReader::new(tokio::io::stdin());
    let mut output = tokio::io::stdout();
    let mut initialized = false;
    loop {
        let mut line = Vec::new();
        let count = (&mut input)
            .take(65_538)
            .read_until(b'\n', &mut line)
            .await?;
        if count == 0 {
            break;
        }
        if line.len() > 65_536 {
            runtime.close().await;
            bail!("MCP request exceeds size limit");
        }
        let response = match serde_json::from_slice::<Value>(&line) {
            Err(_) => Some(rpc_error(Value::Null, -32700, "Parse error")),
            Ok(request) => {
                let id = request.get("id").cloned();
                let method = request.get("method").and_then(Value::as_str).unwrap_or("");
                if request["jsonrpc"] != "2.0"
                    || method.is_empty()
                    || id
                        .as_ref()
                        .is_some_and(|id| !id.is_string() && !id.is_number() && !id.is_null())
                {
                    Some(rpc_error(
                        id.unwrap_or(Value::Null),
                        -32600,
                        "Invalid Request",
                    ))
                } else if id.is_none() {
                    None
                } else {
                    let id = id.expect("request id checked");
                    match method {
                        "initialize" => {
                            initialized = true;
                            Some(
                                json!({"jsonrpc":"2.0","id":id,"result":{"protocolVersion":"2025-11-25","capabilities":{"tools":{}},"serverInfo":{"name":"kubedesk-mcp","version":env!("CARGO_PKG_VERSION")}}}),
                            )
                        }
                        _ if !initialized => Some(rpc_error(id, -32002, "Server not initialized")),
                        "ping" => Some(json!({"jsonrpc":"2.0","id":id,"result":{}})),
                        "tools/list" => {
                            Some(json!({"jsonrpc":"2.0","id":id,"result":{"tools":tools()}}))
                        }
                        "tools/call" => {
                            let params = &request["params"];
                            let name = params["name"].as_str().unwrap_or("");
                            let arguments = params.get("arguments").cloned().unwrap_or(json!({}));
                            if !tools().iter().any(|t| {
                                t["name"] == name && valid_arguments(&arguments, &t["inputSchema"])
                            }) {
                                Some(rpc_error(id, -32602, "Unknown tool or invalid arguments"))
                            } else {
                                let result = runtime.tool(name, arguments).await;
                                let result = match result {
                                    Ok(value) => tool_result(name, value),
                                    Err(error) => {
                                        json!({"content":[{"type":"text","text":error.to_string()}],"isError":true})
                                    }
                                };
                                Some(json!({"jsonrpc":"2.0","id":id,"result":result}))
                            }
                        }
                        _ => Some(rpc_error(id, -32601, "Method not found")),
                    }
                }
            }
        };
        if let Some(response) = response {
            output.write_all(response.to_string().as_bytes()).await?;
            output.write_all(b"\n").await?;
            output.flush().await?;
        }
    }
    runtime.close().await;
    Ok(())
}
