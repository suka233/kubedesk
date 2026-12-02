use serde::{Deserialize, Serialize};
use std::{process::Stdio, time::Duration};
use tokio::io::AsyncReadExt;

/// Bounded noninteractive command execution. No shell expansion is implicit.
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(default, deny_unknown_fields)]
pub struct ExecOptions {
    /// Executable and its exact arguments, without a command shell.
    pub argv: Vec<String>,
    /// Optional working directory on the controlled device.
    pub cwd: Option<String>,
    /// Deadline in milliseconds, in 1..=300000.
    pub timeout_ms: u64,
    /// user by default; privileged identities always require local approval.
    pub identity: String,
}
impl Default for ExecOptions {
    fn default() -> Self {
        Self {
            argv: Vec::new(),
            cwd: None,
            timeout_ms: 30_000,
            identity: "user".into(),
        }
    }
}
impl ExecOptions {
    /// Checks arguments at the remote trust boundary before starting a process.
    pub fn validate(&self) -> crate::Result<()> {
        if self.argv.is_empty()
            || self.argv.len() > 1024
            || self.argv[0].is_empty()
            || self.argv.iter().any(|s| s.contains('\0'))
            || self.argv.iter().map(String::len).sum::<usize>() > 48 * 1024
            || self
                .cwd
                .as_ref()
                .is_some_and(|v| v.contains('\0') || v.len() > 4096)
            || !(1..=300_000).contains(&self.timeout_ms)
            || !matches!(self.identity.as_str(), "user" | "system" | "administrator")
        {
            return Err(crate::Error::Configuration(
                "invalid exec arguments, identity or timeout".into(),
            ));
        }
        Ok(())
    }
}
/// Captured UTF-8 output with explicit replacement of invalid sequences.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ExecResult {
    /// Standard output, capped at 512 KiB.
    pub stdout: String,
    /// Standard error, capped at 512 KiB.
    pub stderr: String,
    /// Native exit code, or None when terminated by signal/deadline.
    pub exit_code: Option<i32>,
    /// Whether the deadline terminated the process tree.
    pub timed_out: bool,
    /// Whether either output stream exceeded its retention cap.
    pub truncated: bool,
    /// Identity mode actually selected for process creation.
    pub identity: String,
}

#[derive(Default)]
struct Output {
    bytes: Vec<u8>,
    truncated: bool,
}
async fn collect(
    reader: &mut (impl tokio::io::AsyncRead + Unpin),
    output: &mut Output,
) -> std::io::Result<()> {
    let mut chunk = [0; 8192];
    loop {
        let size = reader.read(&mut chunk).await?;
        if size == 0 {
            return Ok(());
        }
        let retain = size.min((512 * 1024usize).saturating_sub(output.bytes.len()));
        output.bytes.extend_from_slice(&chunk[..retain]);
        output.truncated |= retain != size;
    }
}

/// Runs as the current user. Service hosts must supply their login-user executor.
pub async fn execute(options: ExecOptions) -> crate::Result<ExecResult> {
    options.validate()?;
    if options.identity != "user" {
        return Err(crate::Error::Configuration(
            "privileged execution requires the service executor".into(),
        ));
    }
    let mut command = tokio::process::Command::new(&options.argv[0]);
    command
        .args(&options.argv[1..])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true);
    if let Some(cwd) = &options.cwd {
        command.current_dir(cwd);
    }
    #[cfg(unix)]
    command.process_group(0);
    let mut child = command.spawn()?;
    let mut stdout = child.stdout.take().expect("piped output");
    let mut stderr = child.stderr.take().expect("piped error output");
    #[cfg(unix)]
    struct Group(Option<u32>);
    #[cfg(unix)]
    impl Drop for Group {
        fn drop(&mut self) {
            use nix::{
                sys::signal::{Signal, killpg},
                unistd::Pid,
            };
            if let Some(pid) = self.0 {
                let _ = killpg(Pid::from_raw(pid as i32), Signal::SIGKILL);
            }
        }
    }
    #[cfg(unix)]
    let mut group = Group(child.id());
    let mut out = Output::default();
    let mut err = Output::default();
    let output = {
        let work = async {
            tokio::try_join!(
                child.wait(),
                collect(&mut stdout, &mut out),
                collect(&mut stderr, &mut err)
            )
        };
        tokio::pin!(work);
        tokio::select! {
            result=&mut work=>Some(result?.0),
            _=tokio::time::sleep(Duration::from_millis(options.timeout_ms))=>None,
        }
    };
    #[cfg(unix)]
    {
        if output.is_some() {
            group.0 = None;
        }
        drop(group);
    }
    if output.is_none() {
        let _ = child.kill().await;
    }
    Ok(ExecResult {
        stdout: String::from_utf8_lossy(&out.bytes).into_owned(),
        stderr: String::from_utf8_lossy(&err.bytes).into_owned(),
        exit_code: output.as_ref().and_then(std::process::ExitStatus::code),
        timed_out: output.is_none(),
        truncated: out.truncated || err.truncated,
        identity: "user".into(),
    })
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    #[tokio::test]
    async fn separate_streams_exit_deadline_and_invalid_arguments() {
        let result = execute(ExecOptions {
            argv: vec![
                "/bin/sh".into(),
                "-c".into(),
                "printf hello; printf problem >&2; exit 7".into(),
            ],
            ..Default::default()
        })
        .await
        .unwrap();
        assert_eq!(
            (
                result.stdout.as_str(),
                result.stderr.as_str(),
                result.exit_code
            ),
            ("hello", "problem", Some(7))
        );
        let result = execute(ExecOptions {
            argv: vec![
                "/bin/sh".into(),
                "-c".into(),
                "printf partial; sleep 20".into(),
            ],
            timeout_ms: 30,
            ..Default::default()
        })
        .await
        .unwrap();
        assert!(result.timed_out);
        // The deadline also includes OS scheduling before the child's first write.
        assert!("partial".starts_with(&result.stdout));
        assert_eq!(result.exit_code, None);
        assert!(execute(ExecOptions::default()).await.is_err());
        assert!(
            execute(ExecOptions {
                argv: vec!["/bin/true".into()],
                identity: "system".into(),
                ..Default::default()
            })
            .await
            .is_err()
        );
    }
}
