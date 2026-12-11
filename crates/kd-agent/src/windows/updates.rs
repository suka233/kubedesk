//! The service owns staging and the command used to install a signed Windows release.

use std::{
    fs::{self, File, OpenOptions},
    io::{self, Write},
    os::windows::ffi::{OsStrExt, OsStringExt},
    path::{Path, PathBuf},
    ptr,
    rc::Rc,
    sync::Arc,
    time::Duration,
};

use anyhow::{Context, Result, ensure};
use kd_core::update::{self, Artifact};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tokio::{
    io::{AsyncRead, AsyncReadExt},
    net::windows::named_pipe::NamedPipeServer,
    sync::Mutex,
    time::{sleep, timeout},
};
use windows_sys::Win32::{
    Foundation::LocalFree,
    Security::{
        Authorization::{ConvertStringSecurityDescriptorToSecurityDescriptorW, SDDL_REVISION_1},
        SECURITY_ATTRIBUTES,
    },
    Storage::FileSystem::CreateDirectoryW,
    System::{SystemInformation::GetSystemDirectoryW, Threading::CREATE_NO_WINDOW},
};

use crate::control_protocol::{self as wire, Failure};

const QUIET: Duration = Duration::from_secs(3);
const TRANSFER_TIMEOUT: Duration = Duration::from_secs(180);
const INSTALLER: &str = "setup.exe";
const WORKER: &str = "install.ps1";
const OUTCOME: &str = "outcome.json";

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct InstallRequest {
    pub channel: String,
    pub signature: Vec<u8>,
    pub force: bool,
    pub require_quiet: bool,
}

#[derive(Deserialize, Serialize)]
pub(super) struct Activity {
    pub active: usize,
    pub idle_millis: u64,
}

pub(super) struct Installer {
    directory: PathBuf,
    host: Rc<kd_core::HostHandle>,
    gate: Arc<kd_core::UpdateGate>,
    install: Arc<Mutex<()>>,
}

impl Installer {
    pub(super) fn new(
        directory: PathBuf,
        host: Rc<kd_core::HostHandle>,
        gate: Arc<kd_core::UpdateGate>,
    ) -> Self {
        Self {
            directory,
            host,
            gate,
            install: Arc::new(Mutex::new(())),
        }
    }

    pub(super) fn activity(&self) -> Activity {
        let (active, idle) = self.gate.activity();
        Activity {
            active,
            idle_millis: idle.as_millis() as u64,
        }
    }

    pub(super) async fn serve(
        &self,
        pipe: &mut NamedPipeServer,
        request: InstallRequest,
        pid: u32,
        sid: &str,
        authorized: impl Fn() -> bool,
    ) -> io::Result<()> {
        let verified = (|| {
            let key = update::embedded_public_key()?;
            update::verify_windows_installer_channel(
                request.channel.as_bytes(),
                &request.signature,
                &key,
                env!("CARGO_PKG_VERSION"),
            )
        })();
        let (version, artifact) = match verified {
            Ok(verified) => verified,
            Err(error) => return reply(pipe, Err::<u64, _>(failure(error))).await,
        };
        let lease = match self.install.clone().try_lock_owned() {
            Ok(lease) => lease,
            Err(_) => return reply(pipe, Err::<u64, _>(busy())).await,
        };
        let stage = match Stage::new(&self.directory, sid) {
            Ok(stage) => stage,
            Err(error) => return reply(pipe, Err::<u64, _>(failure(error))).await,
        };
        reply(pipe, Ok(artifact.size)).await?;
        let staged = timeout(TRANSFER_TIMEOUT, stage.receive(pipe, &artifact)).await;
        match staged {
            Ok(Ok(())) => {}
            Ok(Err(error)) => return reply(pipe, Err::<PathBuf, _>(failure(error))).await,
            Err(_) => {
                return reply(
                    pipe,
                    Err::<PathBuf, _>(failure("installer transfer timed out")),
                )
                .await;
            }
        }
        if !authorized() {
            return Err(io::ErrorKind::PermissionDenied.into());
        }
        let quiet = if request.require_quiet {
            QUIET
        } else {
            Duration::ZERO
        };
        if !self.gate.lock_for_update(request.force, quiet) {
            return reply(pipe, Err::<PathBuf, _>(busy())).await;
        }
        let admission = Admission(self.gate.clone());
        let result = self
            .start(stage, pid, &version, request.force, authorized)
            .await;
        match result {
            Ok((outcome, mut process)) => {
                tokio::task::spawn_local(async move {
                    let _lease = lease;
                    let _admission = admission;
                    if let Err(error) = process.wait().await {
                        tracing::warn!(%error, "update worker could not be monitored");
                    }
                });
                reply(pipe, Ok(outcome)).await
            }
            Err(error) => {
                drop(admission);
                reply(pipe, Err::<PathBuf, _>(failure(error))).await
            }
        }
    }

    async fn start(
        &self,
        mut stage: Stage,
        pid: u32,
        version: &str,
        force: bool,
        authorized: impl Fn() -> bool,
    ) -> Result<(PathBuf, tokio::process::Child)> {
        if force && self.gate.activity().0 != 0 {
            self.host.disconnect_all_with_reason(
                kd_core::internal::kd_proto::v1::CloseReason::HostShutdown,
            );
            timeout(Duration::from_secs(10), async {
                while self.gate.activity().0 != 0 {
                    sleep(Duration::from_millis(50)).await;
                }
            })
            .await
            .context("host sessions did not close before the update")?;
        }
        ensure!(
            authorized() && pid != 0,
            "desktop update authorization expired"
        );

        let script = stage.path.join(WORKER);
        fs::write(
            &script,
            include_bytes!("../../../../tools/release/apply-windows-service.ps1"),
        )?;
        let mut child = tokio::process::Command::new(system_powershell()?);
        child
            .args([
                "-NoProfile",
                "-NonInteractive",
                "-ExecutionPolicy",
                "Bypass",
                "-File",
            ])
            .arg(script)
            .arg("-ParentProcess")
            .arg(pid.to_string())
            .arg("-Version")
            .arg(version)
            .current_dir(&stage.path)
            .env("TEMP", &stage.path)
            .env("TMP", &stage.path)
            .creation_flags(CREATE_NO_WINDOW)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null());
        let child = child.spawn()?;
        stage.keep = true;
        Ok((stage.path.join(OUTCOME), child))
    }
}

struct Admission(Arc<kd_core::UpdateGate>);

impl Drop for Admission {
    fn drop(&mut self) {
        self.0.unlock();
    }
}

fn failure(error: impl std::fmt::Display) -> Failure {
    Failure::new("update", &error.to_string())
}

fn busy() -> Failure {
    Failure::new("busy", &update::Error::Busy.to_string())
}

async fn reply<T: Serialize>(
    pipe: &mut NamedPipeServer,
    result: Result<T, Failure>,
) -> io::Result<()> {
    timeout(Duration::from_secs(5), wire::write(pipe, &result))
        .await
        .map_err(|_| io::Error::from(io::ErrorKind::TimedOut))?
}

struct Stage {
    path: PathBuf,
    keep: bool,
}

impl Stage {
    fn new(parent: &Path, sid: &str) -> Result<Self> {
        let mut random = [0; 16];
        getrandom::getrandom(&mut random).map_err(|error| io::Error::other(error.to_string()))?;
        let name = random
            .iter()
            .map(|byte| format!("{byte:02x}"))
            .collect::<String>();
        let path = parent.join(format!("update-{name}"));
        let wide_path: Vec<_> = path.as_os_str().encode_wide().chain([0]).collect();
        // The authenticated user may read the result. Every file inherits SYSTEM-only write access.
        let sddl = super::wide(&format!("O:SYD:P(A;OICI;FA;;;SY)(A;OICI;GRGX;;;{sid})"));
        let mut descriptor = ptr::null_mut();
        // SAFETY: SDDL contains an OS-supplied SID. CreateDirectory copies the descriptor.
        unsafe {
            super::process::check(ConvertStringSecurityDescriptorToSecurityDescriptorW(
                sddl.as_ptr(),
                SDDL_REVISION_1,
                &mut descriptor,
                ptr::null_mut(),
            ))?;
            let attributes = SECURITY_ATTRIBUTES {
                nLength: size_of::<SECURITY_ATTRIBUTES>() as u32,
                lpSecurityDescriptor: descriptor,
                bInheritHandle: 0,
            };
            let created = super::process::check(CreateDirectoryW(wide_path.as_ptr(), &attributes));
            LocalFree(descriptor);
            created?;
        }
        Ok(Self { path, keep: false })
    }

    async fn receive(
        &self,
        source: &mut (impl AsyncRead + Unpin),
        artifact: &Artifact,
    ) -> Result<()> {
        let mut file = OpenOptions::new()
            .create_new(true)
            .write(true)
            .open(self.path.join(INSTALLER))?;
        copy_installer(source, &mut file, artifact).await
    }
}

impl Drop for Stage {
    fn drop(&mut self) {
        if !self.keep {
            let _ = fs::remove_dir_all(&self.path);
        }
    }
}

async fn copy_installer(
    source: &mut (impl AsyncRead + Unpin),
    file: &mut File,
    artifact: &Artifact,
) -> Result<()> {
    let mut buffer = [0; 64 * 1024];
    let mut size = 0;
    let mut digest = Sha256::new();
    while size < artifact.size {
        let limit = (artifact.size - size).min(buffer.len() as u64) as usize;
        let count = source.read(&mut buffer[..limit]).await?;
        if count == 0 {
            break;
        }
        file.write_all(&buffer[..count])?;
        digest.update(&buffer[..count]);
        size += count as u64;
    }
    artifact.verify_digest(size, &digest.finalize())?;
    file.sync_all()?;
    Ok(())
}

fn system_powershell() -> io::Result<PathBuf> {
    let mut path = [0; 32768];
    // SAFETY: the buffer is writable for the supplied capacity.
    let length = unsafe { GetSystemDirectoryW(path.as_mut_ptr(), path.len() as u32) } as usize;
    if length == 0 || length >= path.len() {
        return Err(io::Error::last_os_error());
    }
    Ok(
        PathBuf::from(std::ffi::OsString::from_wide(&path[..length]))
            .join(r"WindowsPowerShell\v1.0\powershell.exe"),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn staged_copy_requires_the_exact_signed_length_and_digest() {
        let bytes = b"Example installer";
        let artifact = Artifact {
            url: "https://example.com/setup.exe".into(),
            size: bytes.len() as u64,
            sha256: Sha256::digest(bytes)
                .iter()
                .map(|byte| format!("{byte:02x}"))
                .collect(),
        };
        for (input, accepted) in [
            (bytes.as_slice(), true),
            (&bytes[..bytes.len() - 1], false),
            (b"Corrupt installer", false),
        ] {
            let mut destination = tempfile::tempfile().unwrap();
            assert_eq!(
                copy_installer(&mut &*input, &mut destination, &artifact)
                    .await
                    .is_ok(),
                accepted,
            );
        }
    }
}
