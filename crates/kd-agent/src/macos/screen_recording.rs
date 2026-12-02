use std::{
    env,
    io::{self, Read, Write},
    os::{
        fd::{AsFd, OwnedFd},
        unix::{net::UnixStream as StdUnixStream, process::CommandExt},
    },
    process::{ExitStatus, Stdio},
    time::{Duration, Instant},
};

use anyhow::{Context, ensure};
use tokio::{io::AsyncReadExt, net::UnixStream, process::Command, time::timeout};

pub(super) const PROBE_ARG: &str = "--probe-screen-recording";
pub(super) const HANDOFF_ARG: &str = "--resume-after-screen-recording-grant";
const PROBE_INTERVAL: Duration = Duration::from_secs(2);
const PROBE_TIMEOUT: Duration = Duration::from_secs(1);
const READY_TIMEOUT: Duration = Duration::from_secs(2);
const READY: u8 = 1;

#[derive(Default)]
pub(super) struct Probe {
    last_started: Option<Instant>,
}

impl Probe {
    pub(super) async fn needs_restart(
        &mut self,
        screen_recording_granted: bool,
        now: Instant,
        probe: impl Future<Output = io::Result<ExitStatus>>,
    ) -> bool {
        if screen_recording_granted
            || self
                .last_started
                .is_some_and(|last| now.duration_since(last) < PROBE_INTERVAL)
        {
            return false;
        }
        self.last_started = Some(now);
        matches!(timeout(PROBE_TIMEOUT, probe).await, Ok(Ok(status)) if status.success())
    }
}

pub(super) async fn probe() -> io::Result<ExitStatus> {
    Command::new(env::current_exe()?)
        .arg(PROBE_ARG)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .kill_on_drop(true)
        .status()
        .await
}

pub(super) async fn prepare_replacement() -> anyhow::Result<UnixStream> {
    let (handoff, child_handoff) = StdUnixStream::pair()?;
    handoff.set_nonblocking(true)?;
    let mut handoff = UnixStream::from_std(handoff)?;
    let mut args = env::args_os().skip(1).peekable();
    args.next_if(|arg| arg == HANDOFF_ARG);
    let mut command = Command::new(env::current_exe()?);
    // launchd may clean up the old instance's process group on exit.
    command.as_std_mut().process_group(0);
    let mut child = command
        .arg(HANDOFF_ARG)
        .args(args)
        .stdin(Stdio::from(OwnedFd::from(child_handoff)))
        .spawn()?;
    drop(command);
    let ready = timeout(READY_TIMEOUT, handoff.read_u8()).await;
    if !matches!(ready, Ok(Ok(READY))) {
        let _ = child.kill().await;
        return Err(anyhow::anyhow!(
            "replacement did not become ready: {ready:?}"
        ));
    }
    tracing::info!(
        pid = child.id(),
        "restarting agent to apply screen recording access"
    );
    Ok(handoff)
}

pub(super) fn wait_for_handoff() -> anyhow::Result<()> {
    let mut handoff = StdUnixStream::from(io::stdin().as_fd().try_clone_to_owned()?);
    // Confirm this process can see the grant before asking the old one to stop.
    ensure!(
        kd_sdk::permissions::screen_recording_granted(),
        "screen recording permission is unavailable in the replacement process"
    );
    handoff.write_all(&[READY])?;
    let mut byte = [0];
    let count = handoff.read(&mut byte).context("wait for the old agent")?;
    ensure!(count == 0, "invalid agent handoff");
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{future, os::unix::process::ExitStatusExt};

    #[tokio::test]
    async fn denied_in_both_processes_keeps_the_agent_running() {
        let mut probe = Probe::default();
        let denied = ExitStatus::from_raw(1 << 8);
        assert!(
            !probe
                .needs_restart(false, Instant::now(), future::ready(Ok(denied)))
                .await
        );
    }

    #[tokio::test]
    async fn fresh_grant_restarts_an_agent_with_stale_permissions() {
        let mut probe = Probe::default();
        let granted = ExitStatus::from_raw(0);
        assert!(
            probe
                .needs_restart(false, Instant::now(), future::ready(Ok(granted)))
                .await
        );
    }

    #[tokio::test]
    async fn skips_the_probe_if_the_current_agent_already_has_access() {
        let mut probe = Probe::default();
        assert!(
            !probe
                .needs_restart(true, Instant::now(), async { panic!("must not probe") })
                .await
        );
    }

    #[tokio::test]
    async fn probes_are_at_least_two_seconds_apart() {
        let mut probe = Probe::default();
        let start = Instant::now();
        let denied = ExitStatus::from_raw(1 << 8);
        let granted = ExitStatus::from_raw(0);
        assert!(
            !probe
                .needs_restart(false, start, future::ready(Ok(denied)))
                .await
        );
        assert!(
            !probe
                .needs_restart(false, start + Duration::from_millis(1999), async {
                    panic!("must throttle the probe");
                })
                .await
        );
        assert!(
            probe
                .needs_restart(
                    false,
                    start + Duration::from_secs(2),
                    future::ready(Ok(granted))
                )
                .await
        );
    }

    #[tokio::test]
    async fn failed_probe_keeps_the_agent_running() {
        let mut probe = Probe::default();
        let start = Instant::now();
        let error = io::Error::from(io::ErrorKind::NotFound);
        let crash = ExitStatus::from_raw(9);
        assert!(
            !probe
                .needs_restart(false, start, future::ready(Err(error)))
                .await
        );
        assert!(
            !probe
                .needs_restart(false, start + PROBE_INTERVAL, future::ready(Ok(crash)))
                .await
        );
    }

    #[tokio::test]
    async fn timed_out_probe_keeps_the_agent_running() {
        let mut probe = Probe::default();
        assert!(
            !probe
                .needs_restart(false, Instant::now(), future::pending())
                .await
        );
    }
}
