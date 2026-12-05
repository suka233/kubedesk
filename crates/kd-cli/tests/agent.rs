#![cfg(unix)]
use axum::{
    Router,
    body::{Body, to_bytes},
    extract::ConnectInfo,
    http::Request,
};
use kd_sdk::{AgentEvent, AgentPolicy, Approval, HostOptions, KubeDesk};
use serde_json::{Value, json};
use std::{path::Path, process::Stdio, time::Duration};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    process::{Child, ChildStdin, ChildStdout, Command},
    task::LocalSet,
};
use tower::ServiceExt;

async fn api(router: &Router, method: &str, path: &str, token: &str, body: Option<Value>) -> Value {
    let mut request = Request::builder()
        .method(method)
        .uri(format!("/api/v1{path}"))
        .header("Content-Type", "application/json");
    if !token.is_empty() {
        request = request.header("Authorization", format!("Bearer {token}"));
    }
    let mut request = request
        .body(body.map_or_else(Body::empty, |v| Body::from(v.to_string())))
        .unwrap();
    request.extensions_mut().insert(ConnectInfo(
        "127.0.0.1:12345".parse::<std::net::SocketAddr>().unwrap(),
    ));
    let response = router.clone().oneshot(request).await.unwrap();
    let status = response.status();
    let bytes = to_bytes(response.into_body(), 4 * 1024 * 1024)
        .await
        .unwrap();
    assert!(
        status.is_success(),
        "HTTP {status}: {}",
        String::from_utf8_lossy(&bytes)
    );
    if bytes.is_empty() {
        Value::Null
    } else {
        serde_json::from_slice(&bytes).unwrap()
    }
}
struct Mcp {
    child: Child,
    input: ChildStdin,
    output: tokio::io::Lines<BufReader<ChildStdout>>,
    next: u64,
}
impl Mcp {
    fn start(root: &Path, server: &str, token: &str) -> Self {
        let mut child = Command::new(env!("CARGO_BIN_EXE_kubedesk"))
            .arg("--data-dir")
            .arg(root.join("mcp"))
            .arg("mcp")
            .env("KD_SERVER", server)
            .env("KD_AGENT_TOKEN", token)
            .env("RUST_LOG", "error")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit())
            .kill_on_drop(true)
            .spawn()
            .unwrap();
        Self {
            input: child.stdin.take().unwrap(),
            output: BufReader::new(child.stdout.take().unwrap()).lines(),
            child,
            next: 1,
        }
    }
    async fn rpc(&mut self, method: &str, params: Value) -> Value {
        let id = self.next;
        self.next += 1;
        let request = json!({"jsonrpc":"2.0","id":id,"method":method,"params":params});
        self.input
            .write_all(format!("{request}\n").as_bytes())
            .await
            .unwrap();
        self.input.flush().await.unwrap();
        let line = tokio::time::timeout(Duration::from_secs(60), self.output.next_line())
            .await
            .unwrap()
            .unwrap()
            .expect("MCP response");
        let response: Value = serde_json::from_str(&line).unwrap();
        assert_eq!(response["id"], id);
        if std::env::var_os("KD_MCP_TRANSCRIPT").is_some() {
            use std::io::Write;
            let path = std::env::var_os("KD_MCP_TRANSCRIPT").unwrap();
            let mut file = std::fs::OpenOptions::new()
                .create(true)
                .append(true)
                .open(path)
                .unwrap();
            writeln!(file, "{request}\n{response}").unwrap();
        }
        response
    }
    async fn tool(&mut self, name: &str, args: Value) -> Value {
        eprintln!("MCP tool starting: {name}");
        let value = self
            .rpc("tools/call", json!({"name":name,"arguments":args}))
            .await;
        eprintln!(
            "MCP tool completed: {name} error={}",
            value["result"]["isError"]
        );
        value
    }
}
fn result(response: &Value) -> Value {
    assert_eq!(response["result"]["isError"], false, "{response}");
    response["result"]["structuredContent"]["result"].clone()
}
async fn cli(root: &Path, server: &str, token: &str, args: &[&str]) -> Value {
    eprintln!("CLI starting: {args:?}");
    let output = tokio::time::timeout(
        Duration::from_secs(30),
        Command::new(env!("CARGO_BIN_EXE_kubedesk"))
            .arg("--data-dir")
            .arg(root.join("cli"))
            .args(args)
            .env("KD_SERVER", server)
            .env("KD_AGENT_TOKEN", token)
            .env("RUST_LOG", "kubedesk=debug,kd_core=debug,kd_session=debug")
            .kill_on_drop(true)
            .output(),
    )
    .await
    .unwrap()
    .unwrap();
    assert!(
        output.status.success(),
        "CLI {args:?}: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    eprintln!("CLI completed: {args:?}");
    serde_json::from_slice(&output.stdout).unwrap()
}
async fn scenario(native: bool) {
    if native {
        let _ = tracing_subscriber::fmt()
            .with_writer(std::io::stderr)
            .with_env_filter("kd_core=debug,kd_session=debug,kd_a11y=debug")
            .try_init();
    }
    let root = tempfile::tempdir().unwrap();
    let remote = root.path().join("remote");
    std::fs::create_dir(&remote).unwrap();
    let config = kd_server::Config {
        data_dir: root.path().join("server"),
        http_listen: "127.0.0.1:0".parse().unwrap(),
        quic_listen: Some("127.0.0.1:0".parse().unwrap()),
        public_url: "http://127.0.0.1:0".into(),
        ..Default::default()
    };
    kd_server::create_admin(&config, "admin".into(), "agent-test-password".into())
        .await
        .unwrap();
    let server = kd_server::start(config).await.unwrap();
    let router = server.router();
    let address = format!("http://{}", server.http_addr);
    let login = api(
        &router,
        "POST",
        "/auth/login",
        "",
        Some(json!({"username":"admin","password":"agent-test-password"})),
    )
    .await;
    let admin = login["access_token"].as_str().unwrap();
    let mut policy = api(&router, "GET", "/policies/global", admin, None).await;
    policy["permissions"]["agent"] = true.into();
    policy["permissions"]["tunnel"] = true.into();
    api(&router, "PUT", "/policies/global", admin, Some(policy)).await;
    let desk = KubeDesk::builder()
        .data_dir(root.path().join("host"))
        .server(&address)
        .build()
        .unwrap();
    let mut host = desk
        .host(HostOptions {
            id: Some("device-agent".into()),
            approval: Approval::Auto,
            pattern: !native,
            agent: AgentPolicy {
                enabled: true,
                confirm: Vec::new(),
                ..Default::default()
            },
            policy: kd_sdk::HostPolicy {
                file_root: Some(remote.clone()),
                ..Default::default()
            },
            ..Default::default()
        })
        .await
        .unwrap();
    let mut events = host.agent_events();
    let other_desk = KubeDesk::builder()
        .data_dir(root.path().join("other-host"))
        .server(&address)
        .build()
        .unwrap();
    let mut other_host = other_desk
        .host(HostOptions {
            id: Some("device-other".into()),
            approval: Approval::Auto,
            pattern: true,
            agent: AgentPolicy {
                enabled: true,
                confirm: Vec::new(),
                ..Default::default()
            },
            ..Default::default()
        })
        .await
        .unwrap();
    let _other_indicator = other_host.agent_events();
    let mut wrong_credential = Mcp::start(root.path(), &address, admin);
    wrong_credential.rpc("initialize", json!({"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"credential-probe","version":"1"}})).await;
    assert_eq!(
        wrong_credential
            .tool("connect", json!({"device_id":"device-agent"}))
            .await["result"]["isError"],
        true
    );
    wrong_credential.input.shutdown().await.unwrap();
    drop(wrong_credential.input);
    assert!(wrong_credential.child.wait().await.unwrap().success());
    let token=api(&router,"POST","/agent-tokens",admin,Some(json!({"name":"Test automation","scopes":["devices:read","sessions:create"],"device_ids":["device-agent"]}))).await;
    let mut mcp = Mcp::start(root.path(), &address, token["token"].as_str().unwrap());
    let credential = token["token"].as_str().unwrap();
    assert_eq!(
        cli(root.path(), &address, credential, &["devices", "--json"]).await["items"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    assert_eq!(
        cli(
            root.path(),
            &address,
            credential,
            &[
                "exec",
                "device-agent",
                "--json",
                "--",
                "/bin/sh",
                "-c",
                "printf cli-agent"
            ]
        )
        .await["stdout"],
        "cli-agent"
    );
    assert_eq!(
        mcp.rpc("tools/list", json!({})).await["error"]["code"],
        -32002
    );
    let initialized=mcp.rpc("initialize",json!({"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"local-test","version":"1"}})).await;
    assert_eq!(initialized["result"]["serverInfo"]["name"], "kubedesk-mcp");
    let tools = mcp.rpc("tools/list", json!({})).await;
    assert!(tools["result"]["tools"].as_array().unwrap().len() >= 17);
    let devices = result(&mcp.tool("list_devices", json!({})).await);
    assert_eq!(devices["items"].as_array().unwrap().len(), 1);
    assert_eq!(devices["items"][0]["id"], "device-agent");
    assert_eq!(
        mcp.tool("connect", json!({"device_id":"device-other"}))
            .await["result"]["isError"],
        true
    );
    let connected = result(
        &mcp.tool("connect", json!({"device_id":"device-agent"}))
            .await,
    );
    let id = connected["session_id"].as_str().unwrap().to_owned();
    let exec=result(&mcp.tool("exec",json!({"session_id":id,"argv":["/bin/sh","-c","printf agent-hello; printf agent-error >&2; exit 7"]})).await);
    assert_eq!(exec["stdout"], "agent-hello");
    assert_eq!(exec["stderr"], "agent-error");
    assert_eq!(exec["exit_code"], 7);
    println!("MCP exec: {exec}");
    let timeout = result(
        &mcp.tool(
            "exec",
            json!({"session_id":id,"argv":["/bin/sh","-c","sleep 20"],"timeout_ms":50}),
        )
        .await,
    );
    assert_eq!(timeout["timed_out"], true);
    {
        let request = mcp.tool(
            "exec",
            json!({"session_id":id,"argv":["example-command"],"identity":"system"}),
        );
        tokio::pin!(request);
        let denied = loop {
            tokio::select! {
                response=&mut request=>break response,
                event=events.recv()=>if let AgentEvent::Confirmation {approval_id,method,..}=event.unwrap(){assert_eq!(method,"exec");host.confirm_agent_action(approval_id,false);}
            }
        };
        assert_eq!(denied["result"]["isError"], true);
    }
    let list = result(
        &mcp.tool("list_dir", json!({"session_id":id,"path":""}))
            .await,
    );
    assert_eq!(list["entries"], json!([]));
    let source = root.path().join("upload.txt");
    std::fs::write(&source, b"agent transfer bytes").unwrap();
    result(
        &mcp.tool(
            "upload",
            json!({"session_id":id,"local_path":source,"remote_dir":""}),
        )
        .await,
    );
    assert_eq!(
        std::fs::read(remote.join("upload.txt")).unwrap(),
        b"agent transfer bytes"
    );
    let out = root.path().join("out");
    std::fs::create_dir(&out).unwrap();
    result(
        &mcp.tool(
            "download",
            json!({"session_id":id,"remote_path":"upload.txt","local_dir":out}),
        )
        .await,
    );
    assert_eq!(
        std::fs::read(out.join("upload.txt")).unwrap(),
        b"agent transfer bytes"
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let echo_port = listener.local_addr().unwrap().port();
    let echo = tokio::spawn(async move {
        let (mut stream, _) = listener.accept().await.unwrap();
        let mut bytes = [0; 4];
        tokio::time::timeout(Duration::from_secs(10), stream.read_exact(&mut bytes))
            .await
            .unwrap()
            .unwrap();
        stream.write_all(&bytes).await.unwrap();
    });
    let forward=result(&mcp.tool("port_forward_open",json!({"session_id":id,"local_port":0,"remote_host":"127.0.0.1","remote_port":echo_port})).await);
    let mut stream = tokio::net::TcpStream::connect(forward["local_addr"].as_str().unwrap())
        .await
        .unwrap();
    stream.write_all(b"echo").await.unwrap();
    let mut bytes = [0; 4];
    tokio::time::timeout(Duration::from_secs(10), stream.read_exact(&mut bytes))
        .await
        .unwrap()
        .unwrap();
    assert_eq!(&bytes, b"echo");
    drop(stream);
    echo.await.unwrap();
    result(
        &mcp.tool(
            "port_forward_close",
            json!({"forward_id":forward["forward_id"]}),
        )
        .await,
    );
    if native {
        let query = cli(
            root.path(),
            &address,
            credential,
            &["windows", "device-agent", "--json"],
        );
        tokio::pin!(query);
        let cli_windows = loop {
            tokio::select! {
                result = &mut query => break result,
                event = host.next_event() => eprintln!("Host event during CLI windows: {event:?}"),
            }
        };
        assert!(
            cli_windows
                .as_array()
                .unwrap()
                .iter()
                .any(|w| w["title"] == "Accessibility Fixture")
        );
        assert_eq!(
            cli(
                root.path(),
                &address,
                credential,
                &[
                    "ui-tree",
                    "device-agent",
                    "--window",
                    "Accessibility Fixture",
                    "--json"
                ]
            )
            .await["window"]["title"],
            "Accessibility Fixture"
        );
        assert_eq!(
            cli(
                root.path(),
                &address,
                credential,
                &[
                    "ui-click",
                    "device-agent",
                    "--window",
                    "Accessibility Fixture",
                    "--name",
                    "Apply",
                    "--role",
                    "button",
                    "--json"
                ]
            )
            .await["performed"],
            true
        );
        let path = root.path().join("screenshot.png");
        let capture = cli(
            root.path(),
            &address,
            credential,
            &["screenshot", "device-agent", "-o", path.to_str().unwrap()],
        )
        .await;
        assert_eq!(capture["width"], 1280);
        assert!(
            std::fs::read(&path)
                .unwrap()
                .starts_with(b"\x89PNG\r\n\x1a\n")
        );
        assert_eq!(
            cli(
                root.path(),
                &address,
                credential,
                &["type", "device-agent", "hello", "--json"]
            )
            .await["typed"],
            true
        );
        let windows = result(&mcp.tool("list_windows", json!({"session_id":id})).await);
        assert!(
            windows
                .as_array()
                .unwrap()
                .iter()
                .any(|w| w["title"] == "Accessibility Fixture")
        );
        println!("MCP list_windows: {windows}");
        let tree = result(
            &mcp.tool(
                "ui_tree",
                json!({"session_id":id,"window":"Accessibility Fixture"}),
            )
            .await,
        );
        assert_eq!(tree["window"]["title"], "Accessibility Fixture");
        println!(
            "MCP ui_tree: {}",
            json!({"window":tree["window"]["title"],"root_role":tree["root"]["role"],"truncated":tree["truncated"]})
        );
        let incomplete = mcp.tool("ui_find",json!({"session_id":id,"window":"Accessibility Fixture","name":"Apply","max_depth":0})).await;
        assert_eq!(incomplete["result"]["isError"], true);
        assert!(
            incomplete["result"]["content"][0]["text"]
                .as_str()
                .unwrap()
                .contains("truncated")
        );
        let controls=result(&mcp.tool("ui_find",json!({"session_id":id,"window":"Accessibility Fixture","name":"Apply","role":"button"})).await);
        assert_eq!(controls.as_array().unwrap().len(), 1);
        let pointer_before = Command::new("xdotool")
            .args(["getmouselocation", "--shell"])
            .output()
            .await
            .unwrap();
        assert!(pointer_before.status.success());
        result(
            &mcp.tool(
                "ui_action",
                json!({"session_id":id,"element_id":controls[0]["id"],"action":"invoke"}),
            )
            .await,
        );
        let pointer_after = Command::new("xdotool")
            .args(["getmouselocation", "--shell"])
            .output()
            .await
            .unwrap();
        assert!(pointer_after.status.success());
        assert_eq!(
            pointer_before.stdout, pointer_after.stdout,
            "control actions moved the pointer"
        );
        let response = mcp.tool("screenshot", json!({"session_id":id})).await;
        let screenshot = result(&response);
        assert_eq!(screenshot["full"], true);
        assert!(
            response["result"]["content"]
                .as_array()
                .unwrap()
                .iter()
                .any(|c| c["type"] == "image"
                    && c["data"].as_str().is_some_and(|s| s.starts_with("iVBOR")))
        );
        let delta = result(
            &mcp.tool(
                "screenshot",
                json!({"session_id":id,"since":screenshot["frame_id"]}),
            )
            .await,
        );
        assert_eq!(delta["full"], false);
        println!(
            "MCP screenshot: {}",
            json!({"width":screenshot["width"],"height":screenshot["height"],"displays":screenshot["displays"],"delta_patches":delta["patches"].as_array().unwrap().len()})
        );
        result(
            &mcp.tool(
                "mouse",
                json!({"session_id":id,"action":"move","x":100,"y":100}),
            )
            .await,
        );
        result(
            &mcp.tool(
                "mouse",
                json!({"session_id":id,"action":"move","x":101,"y":101}),
            )
            .await,
        );
        assert!(
            Command::new("xdotool")
                .args(["mousemove", "400", "300"])
                .status()
                .await
                .unwrap()
                .success()
        );
        tokio::time::sleep(Duration::from_millis(80)).await;
        let paused = mcp
            .tool(
                "mouse",
                json!({"session_id":id,"action":"move","x":102,"y":102}),
            )
            .await;
        assert_eq!(paused["result"]["isError"], true);
        assert!(
            paused["result"]["content"][0]["text"]
                .as_str()
                .unwrap()
                .contains("PAUSED")
        );
        println!("MCP human handoff: {paused}");
        let request = mcp.tool("agent.resume", json!({"session_id":id}));
        tokio::pin!(request);
        let resumed = loop {
            tokio::select! {
                response=&mut request=>break response,
                event=events.recv()=>if let AgentEvent::Confirmation {approval_id,method,..}=event.unwrap(){assert_eq!(method,"agent.resume");assert!(host.confirm_agent_action(approval_id,true));}
            }
        };
        assert_eq!(result(&resumed)["resumed"], true);
    }
    let mut items = Vec::new();
    let mut cursor = None::<String>;
    loop {
        let mut path = "/audit?type=agent_action&device_id=device-agent&limit=200".to_owned();
        if let Some(cursor) = &cursor {
            path.push_str("&cursor=");
            path.push_str(cursor);
        }
        let audit = api(&router, "GET", &path, admin, None).await;
        items.extend(audit["items"].as_array().unwrap().iter().cloned());
        cursor = audit["next_cursor"].as_str().map(String::from);
        if cursor.is_none() {
            break;
        }
    }
    assert!(items.iter().any(|a| a["actor"]["reported_by"] == "device"
        && a["detail"]["method"] == "exec"
        && a["detail"]["stage"] == "ok"));
    assert!(
        items
            .iter()
            .any(|a| a["detail"]["method"] == "upload" && a["detail"]["stage"] == "ok")
    );
    let local = std::fs::read_to_string(root.path().join("host/agent-audit.jsonl")).unwrap();
    assert!(!local.contains("agent-hello"));
    // Observe effective revocation through the existing session before probing a
    // new connection. An agent token must never fall back to an ordinary viewer.
    let mut policy = api(&router, "GET", "/policies/global", admin, None).await;
    policy["permissions"]["agent"] = false.into();
    api(
        &router,
        "PUT",
        "/policies/global",
        admin,
        Some(policy.clone()),
    )
    .await;
    tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            if mcp.tool("agent.status", json!({"session_id":id})).await["result"]["isError"] == true
            {
                break;
            }
            tokio::task::yield_now().await;
        }
    })
    .await
    .unwrap();
    assert_eq!(
        mcp.tool("connect", json!({"device_id":"device-agent"}))
            .await["result"]["isError"],
        true
    );
    policy["permissions"]["agent"] = true.into();
    api(&router, "PUT", "/policies/global", admin, Some(policy)).await;
    tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            if mcp.tool("agent.status", json!({"session_id":id})).await["result"]["isError"]
                == false
            {
                break;
            }
            tokio::task::yield_now().await;
        }
    })
    .await
    .unwrap();
    api(
        &router,
        "DELETE",
        &format!("/agent-tokens/{}", token["id"].as_str().unwrap()),
        admin,
        None,
    )
    .await;
    assert_eq!(
        mcp.tool("exec", json!({"session_id":id,"argv":["/bin/true"]}))
            .await["result"]["isError"],
        true
    );
    result(&mcp.tool("disconnect", json!({"session_id":id})).await);
    mcp.input.shutdown().await.unwrap();
    drop(mcp.input);
    assert!(mcp.child.wait().await.unwrap().success());
    host.stop().await.unwrap();
    other_host.stop().await.unwrap();
    server.shutdown().await.unwrap();
}
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn mcp_exec_files_tunnel_scopes_and_device_audit() {
    LocalSet::new().run_until(scenario(false)).await;
}

#[cfg(target_os = "linux")]
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
#[ignore = "requires Xvfb, a window manager, AT-SPI and the GTK fixture"]
async fn mcp_x11_desktop_and_human_handoff() {
    LocalSet::new().run_until(scenario(true)).await;
}
