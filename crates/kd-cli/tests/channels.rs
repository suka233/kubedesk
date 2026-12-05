use anyhow::Context;
use axum::{
    Router,
    body::{Body, to_bytes},
    extract::ConnectInfo,
    http::Request,
};
use serde_json::{Value, json};
use std::{path::Path, process::Stdio, time::Duration};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    process::{Child, Command},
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
    assert!(response.status().is_success());
    serde_json::from_slice(
        &to_bytes(response.into_body(), 2 * 1024 * 1024)
            .await
            .unwrap(),
    )
    .unwrap()
}
async fn host(binary: &str, root: &Path, address: &str, id: &str, permissions: &str) -> Child {
    use std::io::{Read, Seek};

    let mut stderr = tempfile::tempfile().unwrap();
    let mut child = Command::new(binary)
        .arg("--data-dir")
        .arg(root.join(id))
        .args([
            "serve",
            "--server",
            address,
            "--id",
            id,
            "--password",
            "example password",
            "--approve",
            "auto",
            "--pattern",
            "--permissions",
            permissions,
            "--file-root",
        ])
        .arg(root.join("remote"))
        .stdout(Stdio::piped())
        .stderr(stderr.try_clone().unwrap())
        .kill_on_drop(true)
        .spawn()
        .unwrap();
    let mut output = BufReader::new(child.stdout.take().unwrap()).lines();
    let startup = tokio::time::timeout(Duration::from_secs(20), async {
        while let Some(line) = output.next_line().await? {
            if line.starts_with("Hosting ID=") {
                return Ok(());
            }
        }
        anyhow::bail!("exited with {}", child.wait().await?);
    })
    .await
    .context("timed out waiting for Hosting ID=")
    .and_then(|result| result);
    if let Err(error) = startup {
        let _ = child.kill().await;
        stderr.rewind().unwrap();
        let mut captured = Vec::new();
        stderr.read_to_end(&mut captured).unwrap();
        panic!(
            "host {id} startup failed: {error:#}\nstderr:\n{}",
            String::from_utf8_lossy(&captured)
        );
    }
    // Keep draining lifecycle output so the child never blocks on a full pipe.
    tokio::spawn(async move { while output.next_line().await.ok().flatten().is_some() {} });
    child
}
async fn run(binary: &str, root: &Path, address: &str, args: &[&str]) -> std::process::Output {
    tokio::time::timeout(
        Duration::from_secs(25),
        Command::new(binary)
            .arg("--data-dir")
            .arg(root.join("client"))
            .args(args)
            .args(["--server", address, "--password", "example password"])
            .output(),
    )
    .await
    .unwrap()
    .unwrap()
}
/// Terminal output as plain lines. Control sequences become line breaks, since
/// newer Windows consoles move the cursor to the next line instead of printing
/// CR LF after a command's output.
fn terminal_lines(output: &str) -> String {
    let mut text = String::new();
    let mut chars = output.chars();
    while let Some(c) = chars.next() {
        match c {
            '\u{1b}' => {
                match chars.next() {
                    // CSI: parameters end with a byte in @..=~.
                    Some('[') => {
                        for c in chars.by_ref() {
                            if ('@'..='~').contains(&c) {
                                break;
                            }
                        }
                    }
                    // OSC: ends with BEL or ESC \.
                    Some(']') => {
                        while let Some(c) = chars.next() {
                            if c == '\u{7}' {
                                break;
                            }
                            if c == '\u{1b}' {
                                chars.next();
                                break;
                            }
                        }
                    }
                    _ => {}
                }
                text.push('\n');
            }
            '\r' => text.push('\n'),
            c => text.push(c),
        }
    }
    text
}

fn succeeded(output: &std::process::Output) -> String {
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout.clone()).unwrap()
}

#[tokio::test]
#[should_panic(expected = "unexpected argument '--invalid-permission'")]
async fn failed_host_startup_reports_stderr() {
    let root = tempfile::tempdir().unwrap();
    host(
        env!("CARGO_BIN_EXE_kubedesk"),
        root.path(),
        "http://127.0.0.1:0",
        "device-startup-failure",
        "--invalid-permission",
    )
    .await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn file_chat_terminal_forward_commands_and_clip_permission_error() {
    let root = tempfile::tempdir().unwrap();
    std::fs::create_dir(root.path().join("remote")).unwrap();
    std::fs::create_dir(root.path().join("out")).unwrap();
    let config = kd_server::Config {
        data_dir: root.path().join("server"),
        http_listen: "127.0.0.1:0".parse().unwrap(),
        quic_listen: Some("127.0.0.1:0".parse().unwrap()),
        public_url: "http://127.0.0.1:0".into(),
        ..Default::default()
    };
    kd_server::create_admin(&config, "admin".into(), "admin-test-password".into())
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
        Some(json!({"username":"admin","password":"admin-test-password"})),
    )
    .await;
    let token = login["access_token"].as_str().unwrap();
    let mut policy = api(&router, "GET", "/policies/global", token, None).await;
    policy["permissions"]["terminal"] = json!(true);
    policy["permissions"]["tunnel"] = json!(true);
    api(&router, "PUT", "/policies/global", token, Some(policy)).await;
    let binary = env!("CARGO_BIN_EXE_kubedesk");
    let mut server_host = host(
        binary,
        root.path(),
        &address,
        "device-channels",
        "clipboard,file,chat,terminal,tunnel",
    )
    .await;
    let content = b"file channel CLI example\n";
    let source = root.path().join("example.txt");
    std::fs::write(&source, content).unwrap();
    let put = succeeded(
        &run(
            binary,
            root.path(),
            &address,
            &[
                "files",
                "put",
                "device-channels",
                source.to_str().unwrap(),
                "",
                "--policy",
                "overwrite",
            ],
        )
        .await,
    );
    println!("files put: {}", put.trim());
    assert_eq!(
        std::fs::read(root.path().join("remote/example.txt")).unwrap(),
        content
    );
    let listing = succeeded(
        &run(
            binary,
            root.path(),
            &address,
            &["files", "ls", "device-channels"],
        )
        .await,
    );
    println!("files ls:\n{}", listing.trim());
    assert!(listing.contains("example.txt"));
    let get = succeeded(
        &run(
            binary,
            root.path(),
            &address,
            &[
                "files",
                "get",
                "device-channels",
                "example.txt",
                root.path().join("out").to_str().unwrap(),
                "--policy",
                "overwrite",
            ],
        )
        .await,
    );
    println!("files get: {}", get.trim());
    assert_eq!(
        std::fs::read(root.path().join("out/example.txt")).unwrap(),
        content
    );
    let chat = succeeded(
        &run(
            binary,
            root.path(),
            &address,
            &["chat", "device-channels", "--message", "hello chat"],
        )
        .await,
    );
    println!("chat: {}", chat.trim());
    assert_eq!(chat.trim(), "hello chat");
    let shell = if cfg!(windows) { "cmd.exe" } else { "/bin/sh" };
    let output = run(
        binary,
        root.path(),
        &address,
        &[
            "term",
            "device-channels",
            "--shell",
            shell,
            "--command",
            "echo hello",
        ],
    )
    .await;
    let term = succeeded(&output);
    println!("term:\n{}", term.trim());
    let lines = terminal_lines(&term);
    assert!(
        lines.lines().any(|line| line.trim() == "hello"),
        "{lines:?}"
    );
    assert!(String::from_utf8_lossy(&output.stderr).contains("Terminal exited: 0"));
    let output = run(
        binary,
        root.path(),
        &address,
        &[
            "term",
            "device-channels",
            "--shell",
            shell,
            "--command",
            if cfg!(windows) {
                "cmd.exe /d /c exit 7"
            } else {
                "sh -c 'exit 7'"
            },
        ],
    )
    .await;
    assert_eq!(output.status.code(), Some(7));
    assert!(String::from_utf8_lossy(&output.stderr).contains("Terminal exited: 7"));
    #[cfg(unix)]
    {
        let pair = portable_pty::native_pty_system()
            .openpty(portable_pty::PtySize {
                rows: 24,
                cols: 80,
                pixel_width: 0,
                pixel_height: 0,
            })
            .unwrap();
        let mut command = portable_pty::CommandBuilder::new(binary);
        command.arg("--data-dir");
        command.arg(root.path().join("interactive"));
        command.args([
            "term",
            "device-channels",
            "--shell",
            "/bin/sh",
            "--server",
            &address,
            "--password",
            "example password",
        ]);
        let mut child = pair.slave.spawn_command(command).unwrap();
        drop(pair.slave);
        let mut killer = child.clone_killer();
        let mut reader = pair.master.try_clone_reader().unwrap();
        let mut writer = pair.master.take_writer().unwrap();
        let interactive = tokio::task::spawn_blocking(move || {
            use std::io::{Read, Write};
            let _master = pair.master;
            writer.write_all(b"echo hello\r").unwrap();
            writer.flush().unwrap();
            let mut output = Vec::new();
            let mut chunk = [0; 4096];
            loop {
                let n = reader.read(&mut chunk).unwrap();
                assert!(n > 0);
                output.extend_from_slice(&chunk[..n]);
                if output.windows(7).any(|w| w == b"\nhello\r") {
                    break;
                }
            }
            writer.write_all(&[0x1d]).unwrap();
            writer.flush().unwrap();
            // Drain PTY output while the child restores its terminal and closes.
            // Waiting first can block the child's final writes or descriptor close.
            loop {
                match reader.read(&mut chunk) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => output.extend_from_slice(&chunk[..n]),
                }
            }
            assert_eq!(child.wait().unwrap().exit_code(), 0);
            String::from_utf8_lossy(&output).into_owned()
        });
        match tokio::time::timeout(Duration::from_secs(15), interactive).await {
            Ok(result) => {
                let output = result.unwrap();
                assert!(output.contains("hello"));
                println!("term interactive: PTY raw input and Ctrl-] disconnect verified");
            }
            Err(error) => {
                let _ = killer.kill();
                panic!("interactive terminal timed out: {error}");
            }
        }
    }
    let echo = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let remote_port = echo.local_addr().unwrap().port();
    let echo_task = tokio::spawn(async move {
        let (stream, _) = echo.accept().await.unwrap();
        let (mut r, mut w) = stream.into_split();
        tokio::io::copy(&mut r, &mut w).await.unwrap();
    });
    let mut forward = Command::new(binary)
        .arg("--data-dir")
        .arg(root.path().join("forward"))
        .args([
            "forward",
            "device-channels",
            "-L",
            &format!("0:localhost:{remote_port}"),
            "--server",
            &address,
            "--password",
            "example password",
            "--duration",
            "10",
        ])
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .kill_on_drop(true)
        .spawn()
        .unwrap();
    tokio::time::timeout(Duration::from_secs(25), async {
        let mut output = BufReader::new(forward.stdout.take().unwrap()).lines();
        let line = output.next_line().await.unwrap().expect("forward listener");
        println!("forward: {line}");
        let address = line.split_whitespace().nth(1).unwrap();
        let mut stream = tokio::net::TcpStream::connect(address).await.unwrap();
        stream.write_all(b"forward bytes").await.unwrap();
        stream.shutdown().await.unwrap();
        let mut echoed = Vec::new();
        stream.read_to_end(&mut echoed).await.unwrap();
        assert_eq!(echoed, b"forward bytes");
        echo_task.await.unwrap();
        assert!(forward.wait().await.unwrap().success());
    })
    .await
    .expect("forward did not echo and exit before the deadline");
    let address = format!("http://{}", server.http_addr);
    let mut limited_host = host(binary, root.path(), &address, "device-no-clip", "chat").await;
    let clip = run(
        binary,
        root.path(),
        &address,
        &["clip", "device-no-clip", "--duration", "1"],
    )
    .await;
    assert!(!clip.status.success());
    let error = String::from_utf8_lossy(&clip.stderr);
    assert!(error.contains("operation is not permitted"), "{error}");
    println!(
        "clip (no permission): {}",
        error.lines().find(|line| line.contains("Error:")).unwrap()
    );
    limited_host.kill().await.unwrap();
    server_host.kill().await.unwrap();
    server.shutdown().await.unwrap();
}

#[test]
fn terminal_lines_handles_cursor_moves_from_newer_windows_consoles() {
    let output = "\u{1b}[?9001h\u{1b}[m\u{1b}]0;C:\\Windows\\system32\\cmd.exe\u{7}\u{1b}[?25l\
                  Microsoft Windows\r\n\u{1b}[4;1HC:\\>echo hello\r\nhello\u{1b}[7;1HC:\\>exit\r\n";
    let lines = terminal_lines(output);
    assert!(
        lines.lines().any(|line| line.trim() == "hello"),
        "{lines:?}"
    );
    assert!(!lines.lines().any(|line| line.contains('\u{1b}')));
}
