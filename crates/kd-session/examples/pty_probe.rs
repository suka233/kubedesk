#[cfg(windows)]
#[path = "../src/runtime/features/terminal/pty.rs"]
mod pty;

#[cfg(windows)]
fn main() {
    use std::{sync::mpsc, time::Duration};
    let (done, watchdog) = mpsc::channel();
    std::thread::spawn(move || {
        if watchdog.recv_timeout(Duration::from_secs(5)).is_err() {
            eprintln!("PTY probe timed out after 5 seconds");
            std::process::exit(1);
        }
    });
    let result = probe();
    let _ = done.send(());
    match result {
        Ok(code) => std::process::exit(code),
        Err(error) => {
            eprintln!("PTY probe failed: {error}");
            std::process::exit(1);
        }
    }
}

#[cfg(windows)]
fn probe() -> std::io::Result<i32> {
    use portable_pty::{CommandBuilder, PtySize};
    use std::{
        io::{self, Read, Write},
        sync::mpsc,
        time::{Duration, Instant},
    };

    let dimensions = PtySize::default();
    let mut command = CommandBuilder::new("cmd.exe");
    command.args(["/d", "/c", "echo hello & ver"]);
    let pty::SpawnedPty {
        mut process,
        mut reader,
        mut writer,
    } = pty::spawn(command, dimensions)?;
    let (send, receive) = mpsc::sync_channel(4);
    std::thread::spawn(move || {
        let mut bytes = [0; 8192];
        let mut forward = true;
        loop {
            match reader.read(&mut bytes) {
                Ok(0) | Err(_) => break,
                Ok(count) => {
                    if forward && send.send(bytes[..count].to_vec()).is_err() {
                        forward = false;
                    }
                }
            }
        }
    });
    let mut cursor = pty::StartupCursor::new();
    let mut output = Vec::new();
    let mut code = None;
    let mut eof = false;
    let started = Instant::now();
    while !eof || code.is_none() {
        if started.elapsed() >= Duration::from_millis(4500) {
            return Err(io::Error::new(
                io::ErrorKind::TimedOut,
                "PTY did not finish",
            ));
        }
        if code.is_none() {
            code = process.poll_exit()?;
        }
        match receive.recv_timeout(Duration::from_millis(10)) {
            Ok(bytes) => {
                io::stdout().write_all(&bytes)?;
                io::stdout().flush()?;
                output.extend_from_slice(&bytes);
                let (_, reply) = cursor.filter(&bytes);
                if reply {
                    writer.write_all(b"\x1b[1;1R")?;
                    writer.flush()?;
                    // Resize can wait for startup, so answer the cursor query first.
                    process.resize(dimensions)?;
                }
            }
            Err(mpsc::RecvTimeoutError::Disconnected) => eof = true,
            Err(mpsc::RecvTimeoutError::Timeout) => {}
        }
    }
    let _ = cursor.finish();
    if !cursor.ready() || !output.windows(5).any(|bytes| bytes == b"hello") {
        return Err(io::Error::other("missing ConPTY startup or command output"));
    }
    let code = code.expect("polled exit code");
    println!("\nPTY exit code: {code}; output bytes: {}", output.len());
    Ok(code)
}

#[cfg(not(windows))]
fn main() {
    eprintln!("This probe requires Windows with ConPTY support.");
}
