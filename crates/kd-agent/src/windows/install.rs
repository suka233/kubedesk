use super::{
    process,
    registry::{Key, Root, SasStore},
    updates,
};
use crate::{
    config::{Names, require_dedicated_directory},
    sas::{self, Registry},
};
use anyhow::{Context, Result, bail, ensure};
use std::{
    ffi::OsString,
    path::{Path, PathBuf},
    time::{Duration, Instant},
};
use windows_service::{
    service::*,
    service_manager::{ServiceManager, ServiceManagerAccess},
};

pub(super) fn manager(create: bool) -> Result<ServiceManager> {
    Ok(ServiceManager::local_computer(
        None::<&str>,
        if create {
            ServiceManagerAccess::CONNECT | ServiceManagerAccess::CREATE_SERVICE
        } else {
            ServiceManagerAccess::CONNECT
        },
    )?)
}
fn absent(error: &windows_service::Error) -> bool {
    matches!(error, windows_service::Error::Winapi(error) if error.raw_os_error() == Some(1060))
}

fn require_service_data_directory(directory: &Path) -> Result<()> {
    require_dedicated_directory(
        directory,
        &[
            "identity.key",
            "settings.toml",
            "known-peers.json",
            "input-sharing.json",
            "state.lock",
            "agent.log",
            "agent.log.1",
            crate::diagnostics::HELPER_LOG,
            "desktop-helper.log.1",
            "agent.toml",
            "agent-audit.jsonl",
            "recordings",
            super::user::WORKSPACE_LOGONS,
            "account.json",
            ".settings.tmp",
            "embedding",
            ".installing-state",
            ".installing-agent.toml",
            updates::DIRECTORY,
        ],
    )
}

/// Installs an auto-start LocalSystem service and records reversible machine policy.
pub fn install(directory: &Path) -> Result<()> {
    install_with_migration(directory, None)
}

/// Installs the service, adopting the idle desktop host identity on first use.
pub fn install_with_migration(directory: &Path, migrate_from: Option<&Path>) -> Result<()> {
    ensure!(
        directory.file_name().is_some(),
        "a dedicated service data directory is required"
    );
    let executable = std::env::current_exe()?;
    ensure!(
        executable.parent() != Some(directory),
        "service data must be separate from program files"
    );
    let program_directory = executable.parent().context("missing program directory")?;
    require_dedicated_directory(
        program_directory,
        &[
            "kubedesk-agent.exe",
            "kubedesk.exe",
            "brand.json",
            "agent.example.toml",
            "firewall.ps1",
            "verify-uninstall.ps1",
            "verify-user-channels.ps1",
            "uninstall.exe",
            "desktop",
            // The installer adds these when it carries the virtual display driver.
            "virtual-display-driver.ps1",
            "virtual-display",
            "virtual-display-install.log",
        ],
    )?;
    super::install_state::prepare_service_directory(directory)?;
    require_service_data_directory(directory)?;
    process::protect_program_directory(program_directory)?;
    process::protect_data_directory(directory)?;
    let names = Names::default();
    let manager = manager(true)?;
    let existing = match manager.open_service(
        &names.service,
        ServiceAccess::CHANGE_CONFIG | ServiceAccess::QUERY_CONFIG | ServiceAccess::QUERY_STATUS,
    ) {
        Ok(service) => Some(service),
        Err(error) if absent(&error) => None,
        Err(error) => return Err(error.into()),
    };
    let key = Key::create(Root::Machine, &names.install_key)?;
    if let Some(service) = &existing {
        ensure!(
            key.string("Executable")?.as_deref() == Some(executable.to_string_lossy().as_ref()),
            "service name is already installed from another location"
        );
        ensure!(
            service.query_status()?.current_state == ServiceState::Stopped,
            "stop the service before updating its installation"
        );
    }
    if let Some(source) = migrate_from {
        super::install_state::adopt(directory, source)?;
    }
    let mut registry = SasStore::machine()?;
    let first_install = registry.backup()?.is_none();
    let mut created = None;
    let result = (|| -> Result<()> {
        sas::install(&mut registry)?;
        key.set_string("DataDirectory", Some(&directory.to_string_lossy()))?;
        key.set_string("Executable", Some(&executable.to_string_lossy()))?;
        let info = ServiceInfo {
            name: names.service.clone().into(),
            display_name: names.display.clone().into(),
            service_type: ServiceType::OWN_PROCESS,
            start_type: ServiceStartType::AutoStart,
            error_control: ServiceErrorControl::Normal,
            executable_path: executable,
            launch_arguments: vec![
                "--service".into(),
                "--data-dir".into(),
                directory.as_os_str().into(),
            ],
            dependencies: Vec::new(),
            account_name: None,
            account_password: None,
        };
        if let Some(service) = existing {
            service.change_config(&info)?;
        } else {
            created = Some(
                // Restart failure actions require SERVICE_START on the handle.
                manager.create_service(
                    &info,
                    ServiceAccess::CHANGE_CONFIG | ServiceAccess::START | ServiceAccess::DELETE,
                )?,
            );
            let service = created.as_ref().expect("created service");
            service.set_description(&names.display)?;
            service.update_failure_actions(ServiceFailureActions {
                reset_period: ServiceFailureResetPeriod::After(Duration::from_secs(86_400)),
                reboot_msg: None,
                command: None,
                actions: Some(vec![ServiceAction {
                    action_type: ServiceActionType::Restart,
                    delay: Duration::from_secs(5),
                }]),
            })?;
        }
        Ok(())
    })();
    if result.is_err() && first_install {
        if let Some(service) = created.take() {
            service
                .delete()
                .context("installation failed and service rollback also failed")?;
        }
        // The snapshot is retained if restoration fails, so uninstall can retry.
        if let Err(error) = sas::uninstall(&mut registry) {
            return Err(error).context("installation failed and policy rollback also failed");
        }
    }
    result
}

/// Starts the installed service and waits for its running status.
pub fn start() -> Result<()> {
    let service = manager(false)?.open_service(
        Names::default().service,
        ServiceAccess::START | ServiceAccess::QUERY_STATUS,
    )?;
    if service.query_status()?.current_state != ServiceState::Running {
        service.start::<OsString>(&[])?;
    }
    wait(&service, ServiceState::Running)
}

pub(super) fn wait(service: &Service, state: ServiceState) -> Result<()> {
    let deadline = Instant::now() + Duration::from_secs(30);
    loop {
        let current = service.query_status()?;
        if current.current_state == state {
            return Ok(());
        }
        if Instant::now() >= deadline {
            bail!("service did not reach {state:?} before timeout");
        }
        std::thread::sleep(Duration::from_millis(100));
    }
}

/// Stops the installed service and waits for the process to release program files.
pub fn stop() -> Result<()> {
    let service = match manager(false)?.open_service(
        Names::default().service,
        ServiceAccess::STOP | ServiceAccess::QUERY_STATUS,
    ) {
        Ok(service) => service,
        Err(error) if absent(&error) => return Ok(()),
        Err(error) => return Err(error.into()),
    };
    stop_service(&service)
}
fn stop_service(service: &Service) -> Result<()> {
    let status = service.query_status()?;
    let state = status.current_state;
    if state == ServiceState::Stopped {
        return Ok(());
    }
    if state != ServiceState::StopPending {
        service.stop()?;
    }
    wait(service, ServiceState::Stopped)?;
    if let Some(pid) = status.process_id {
        process::wait_for_exit(pid)?;
    }
    Ok(())
}

/// Stops and deletes the service, restores SAS, and optionally removes device state.
pub fn uninstall(purge: bool) -> Result<()> {
    let names = Names::default();
    let key = Key::create(Root::Machine, &names.install_key)?;
    let directory = key.string("DataDirectory")?.map(PathBuf::from);
    let manager = manager(false)?;
    match manager.open_service(
        &names.service,
        ServiceAccess::STOP | ServiceAccess::QUERY_STATUS | ServiceAccess::DELETE,
    ) {
        Ok(service) => {
            stop_service(&service)?;
            service.delete()?;
        }
        Err(error) if absent(&error) => {}
        Err(error) => return Err(error.into()),
    }
    let deadline = Instant::now() + Duration::from_secs(30);
    loop {
        match manager.open_service(&names.service, ServiceAccess::QUERY_STATUS) {
            Err(error) if absent(&error) => break,
            _ if Instant::now() >= deadline => bail!("service is still marked for deletion"),
            _ => std::thread::sleep(Duration::from_millis(100)),
        }
    }
    sas::uninstall(&mut SasStore::machine()?)?;
    if purge && let Some(directory) = directory {
        ensure!(
            directory.is_absolute() && directory.file_name().is_some(),
            "invalid saved service data directory"
        );
        updates::purge_stages(&directory).context("purge update stages")?;
        match std::fs::remove_dir_all(&directory) {
            Ok(()) => {}
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(error) => return Err(error).context("purge device data"),
        }
    }
    drop(key);
    Key::delete_tree(Root::Machine, &names.install_key)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn service_data_directory_accepts_update_stages() {
        let directory = tempfile::tempdir().unwrap();
        let stage_name = "update-0123456789abcdef0123456789abcdef";
        let stage = directory.path().join(updates::DIRECTORY).join(stage_name);
        fs::create_dir_all(&stage).unwrap();
        fs::write(stage.join("setup.exe"), b"installer").unwrap();
        require_service_data_directory(directory.path()).unwrap();

        fs::create_dir(directory.path().join(stage_name)).unwrap();
        assert!(require_service_data_directory(directory.path()).is_err());
    }
}
