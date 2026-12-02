#[cfg(target_os = "linux")]
use anyhow::Context;
use anyhow::{Result, bail};

#[cfg(target_os = "linux")]
pub async fn run() -> Result<()> {
    use nix::{
        sys::signal::{Signal, killpg},
        unistd::Pid,
    };
    use std::process::Stdio;
    use tokio::{
        io::{AsyncBufReadExt, BufReader},
        process::Command,
    };
    let mut display = Command::new("Xvfb")
        .args([
            "-displayfd",
            "1",
            "-screen",
            "0",
            "1280x800x24",
            "-nolisten",
            "tcp",
        ])
        .stdout(Stdio::piped())
        .kill_on_drop(true)
        .spawn()
        .context("start Xvfb")?;
    let mut ready = BufReader::new(display.stdout.take().context("Xvfb display pipe")?).lines();
    let number = tokio::time::timeout(std::time::Duration::from_secs(10), ready.next_line())
        .await??
        .context("Xvfb exited before allocating a display")?;
    let number: u32 = number.parse().context("invalid Xvfb display number")?;
    let name = format!(":{number}");
    let mut manager = Command::new("openbox")
        .arg("--sm-disable")
        .env("DISPLAY", &name)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::inherit())
        .kill_on_drop(true)
        .spawn()
        .context("start window manager")?;
    let arguments = std::env::args_os()
        .skip(1)
        .filter(|a| a != "--isolated")
        .collect::<Vec<_>>();
    struct Group(Pid);
    impl Drop for Group {
        fn drop(&mut self) {
            let _ = killpg(self.0, Signal::SIGKILL);
        }
    }
    let mut host = Command::new("dbus-run-session")
        .process_group(0)
        .arg("--")
        .arg(std::env::current_exe()?)
        .args(arguments)
        .env("DISPLAY", &name)
        .env_remove("DBUS_SESSION_BUS_ADDRESS")
        .kill_on_drop(true)
        .spawn()
        .context("start isolated host")?;
    let group = Group(Pid::from_raw(
        host.id().context("isolated host process ID")? as i32,
    ));
    eprintln!("Isolated agent display {name}");
    eprintln!("Isolated agent process group {}", group.0);
    let result = tokio::select! {
        status=host.wait()=>{let status=status?;if status.success(){Ok(())}else{bail!("isolated host exited with {status}")}},
        _=tokio::signal::ctrl_c()=>Ok(()),
        status=display.wait()=>{bail!("Xvfb exited: {:?}",status?)},
        status=manager.wait()=>{bail!("window manager exited: {:?}",status?)},
    };
    // Signal the session bus and host together, allowing the host to release
    // its own command groups before terminating remaining desktop processes.
    let _ = killpg(group.0, Signal::SIGINT);
    let _ = tokio::time::timeout(std::time::Duration::from_secs(3), host.wait()).await;
    drop(group);
    let _ = manager.kill().await;
    let _ = display.kill().await;
    result
}

#[cfg(not(target_os = "linux"))]
pub async fn run() -> Result<()> {
    bail!(
        "independent desktop sessions are supported on Linux; Windows Server session interface is not implemented"
    )
}
