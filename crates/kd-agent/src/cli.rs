//! Service, session-helper and tray entry points for platforms other than macOS.

use anyhow::{Result, bail};
use clap::{Parser, Subcommand};
use std::path::PathBuf;

#[derive(Parser)]
#[command(version, about = "System service and interactive desktop helper")]
struct Args {
    #[command(subcommand)]
    command: Option<Command>,
    #[arg(long, global = true)]
    data_dir: Option<PathBuf>,
    #[arg(long)]
    print_build_config: bool,
    #[arg(long, hide = true, conflicts_with_all = ["session_helper", "tray", "user_worker"])]
    service: bool,
    #[arg(long, hide = true, conflicts_with_all = ["tray", "user_worker"])]
    session_helper: bool,
    #[arg(long, hide = true)]
    tray: bool,
    #[arg(long, hide = true, conflicts_with = "tray")]
    user_worker: bool,
    #[arg(long, hide = true)]
    pipe: Option<String>,
    #[arg(long, hide = true)]
    parent_pid: Option<u32>,
    #[cfg(windows)]
    #[arg(long, hide = true, requires = "session_helper", value_parser = pattern_size)]
    helper_pattern: Option<(u32, u32)>,
    #[cfg(windows)]
    #[arg(long, hide = true, requires = "session_helper")]
    input_pipe: Option<String>,
    #[cfg(windows)]
    #[arg(long, hide = true, requires_all = ["service", "temporary_parent_created", "temporary_log_id"])]
    temporary_parent: Option<u32>,
    #[cfg(windows)]
    #[arg(long, hide = true, requires = "temporary_parent")]
    temporary_parent_created: Option<u64>,
    #[cfg(windows)]
    #[arg(long, hide = true, requires = "temporary_parent")]
    temporary_log_id: Option<String>,
}
#[derive(Subcommand)]
enum Command {
    Install {
        #[cfg(windows)]
        #[arg(long, hide = true)]
        migrate_from: Option<PathBuf>,
    },
    Uninstall {
        #[arg(long)]
        purge: bool,
    },
    Start,
    Stop,
    Run,
    /// Measures the desktop helper path locally with an isolated host.
    #[cfg(windows)]
    TestDesktop {
        /// Read the loopback host password from this file.
        #[arg(long)]
        password_file: PathBuf,
        /// Capture a synthetic display of this size in the helper.
        #[arg(long, value_name = "WIDTHxHEIGHT", value_parser = pattern_size)]
        pattern_size: Option<(u32, u32)>,
    },
    #[cfg(windows)]
    #[command(hide = true)]
    CloseDesktop {
        #[arg(required = true)]
        executables: Vec<PathBuf>,
    },
    #[cfg(windows)]
    #[command(hide = true)]
    CleanupStaging {
        desktop: PathBuf,
    },
    #[cfg(windows)]
    #[command(hide = true)]
    TemporaryHost {
        token: String,
    },
}

pub fn main() -> Result<()> {
    let args = Args::parse();
    if args.print_build_config {
        println!("{}", serde_json::to_string_pretty(kd_core::build_config())?);
        return Ok(());
    }
    #[cfg(windows)]
    {
        use kd_agent::windows::{install, pipe, service, tray};
        if args.session_helper || args.tray || args.user_worker {
            let name = args
                .pipe
                .ok_or_else(|| anyhow::anyhow!("missing parent pipe"))?;
            let parent = args
                .parent_pid
                .ok_or_else(|| anyhow::anyhow!("missing parent PID"))?;
            if args.tray {
                return tray::run(name, parent);
            }
            if args.user_worker {
                return kd_agent::windows::user::run(name, parent);
            }
            let runtime = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()?;
            return runtime.block_on(async {
                let mut stream = pipe::connect(&name, parent).await?;
                kd_agent::helper::serve_native(
                    &mut stream,
                    args.helper_pattern,
                    args.input_pipe.map(|name| (name, parent)),
                    args.data_dir.as_deref(),
                )
                .await
                .inspect_err(|error| tracing::error!(%error, "desktop helper failed"))
            });
        }
        let data_directory = || kd_agent::config::data_directory(args.data_dir.clone());
        if args.service {
            if let Some((parent, log_id)) = args
                .temporary_parent
                .zip(args.temporary_parent_created)
                .zip(args.temporary_log_id)
            {
                return service::dispatch_temporary(data_directory()?, parent, &log_id);
            }
            return service::dispatch(data_directory()?);
        }
        match args.command {
            Some(Command::Install { migrate_from }) => {
                install::install_with_migration(&data_directory()?, migrate_from.as_deref())
            }
            Some(Command::Uninstall { purge }) => install::uninstall(purge),
            Some(Command::Start) => install::start(),
            Some(Command::Stop) => install::stop(),
            Some(Command::Run) => service::foreground(data_directory()?),
            Some(Command::TestDesktop {
                password_file,
                pattern_size,
            }) => {
                let directory = args.data_dir.ok_or_else(|| {
                    anyhow::anyhow!("--data-dir must name a new directory for the test host")
                })?;
                kd_agent::windows::test_host::run(directory, &password_file, pattern_size)
            }
            Some(Command::CloseDesktop { executables }) => {
                kd_agent::windows::upgrade::close_desktop(&executables).map_err(Into::into)
            }
            Some(Command::CleanupStaging { desktop }) => {
                kd_agent::windows::upgrade::cleanup_staging(&desktop)
            }
            Some(Command::TemporaryHost { token }) => {
                kd_agent::windows::elevation::supervise(&token)
            }
            None => bail!("a service command is required; see --help"),
        }
    }
    #[cfg(not(windows))]
    bail!("system service commands require Windows")
}

#[cfg(windows)]
fn pattern_size(value: &str) -> Result<(u32, u32)> {
    let (width, height) = value
        .split_once('x')
        .ok_or_else(|| anyhow::anyhow!("expected WIDTHxHEIGHT"))?;
    let (width, height) = (width.parse()?, height.parse()?);
    anyhow::ensure!(
        (1..=4096).contains(&width) && (1..=4096).contains(&height),
        "pattern dimensions must be in 1..=4096"
    );
    Ok((width, height))
}

#[cfg(all(test, windows))]
mod tests {
    use super::*;

    #[test]
    fn desktop_test_accepts_a_sized_pattern() {
        let args = Args::try_parse_from([
            "agent",
            "--data-dir",
            "capture-test",
            "test-desktop",
            "--password-file",
            "test-password",
            "--pattern-size",
            "3840x2160",
        ])
        .unwrap();
        assert!(matches!(
            args.command,
            Some(Command::TestDesktop {
                pattern_size: Some((3840, 2160)),
                ..
            })
        ));
        assert!(pattern_size("4097x1080").is_err());
    }

    #[test]
    fn install_accepts_a_portable_state_directory_with_spaces() {
        let source = r"Example Data\core";
        let args = Args::try_parse_from(["agent", "install", "--migrate-from", source]).unwrap();
        assert!(
            matches!(args.command, Some(Command::Install { migrate_from })
            if migrate_from.as_deref() == Some(std::path::Path::new(source)))
        );
    }

    #[test]
    fn close_desktop_accepts_complete_paths_with_spaces() {
        let images = [
            r"C:\Program Files\Example\desktop\App.exe",
            r"C:\Program Files\Example\desktop\Previous.exe",
        ];
        let args = Args::try_parse_from(["agent", "close-desktop", images[0], images[1]]).unwrap();
        assert!(
            matches!(args.command, Some(Command::CloseDesktop { executables })
            if executables == images.map(PathBuf::from))
        );
    }
}
