use std::{path::PathBuf, time::Duration};

use anyhow::{Context, Result, ensure};
use clap::Subcommand;
use kd_capture::{
    CaptureError, CaptureOptions, Capturer, DisplayInfo, default_capturer,
    windows::virtual_display::{self, Desktop, Mode, Options, Placement, VirtualDisplay},
};
use kd_sdk::unstable_internal::windows_virtual_display::{
    Action, BUSY, CERTIFICATE_DENIED, EntryPoint, Installation, NOT_ADMIN, UNAVAILABLE,
};

#[derive(Subcommand)]
pub(crate) enum Command {
    /// Sign and install the bundled driver. Requires administrator privileges.
    Setup,
    /// Remove the driver and its local signing certificate. Requires administrator privileges.
    Remove,
    /// Report whether this copy has a driver package and whether the driver is installed.
    Status,
    #[command(hide = true)]
    CheckPackage { inf: PathBuf },
    /// Register the root device for a staged driver package.
    InstallDevice { inf: PathBuf },
    /// List active virtual display connectors.
    List,
    /// Create, capture, resize and remove a temporary display on the console.
    Verify {
        /// Also verify temporary primary selection and restoration.
        #[arg(long)]
        primary: bool,
    },
}

pub(crate) async fn run(command: Command) -> Result<()> {
    match command {
        Command::Setup => manage(Action::Install),
        Command::Remove => manage(Action::Remove),
        Command::Status => {
            println!(
                "{}",
                serde_json::json!({
                    "packageAvailable": Installation::current(EntryPoint::Cli).is_some(),
                    "driverInstalled": virtual_display::adapter_installed(),
                })
            );
            Ok(())
        }
        Command::CheckPackage { inf } => match virtual_display::verify_package_signature(&inf) {
            Ok(()) => Ok(()),
            Err(CaptureError::PermissionDenied) => {
                eprintln!("SetupAPI refused the virtual display catalog publisher.");
                std::process::exit(CERTIFICATE_DENIED as i32);
            }
            Err(error) => Err(error.into()),
        },
        Command::InstallDevice { inf } => {
            if virtual_display::install_device(&inf)? {
                println!("The virtual display adapter requires a restart.");
            }
            Ok(())
        }
        Command::List => {
            let displays = virtual_display::list().context("could not list virtual displays")?;
            for (slot, mode) in displays {
                println!("{slot}: {}x{} at {} Hz", mode.width, mode.height, mode.hz);
            }
            Ok(())
        }
        Command::Verify { primary } => verify(primary).await,
    }
}

fn manage(action: Action) -> Result<()> {
    let Some(installation) = Installation::current(EntryPoint::Cli) else {
        eprintln!(
            "Run the installed KubeDesk CLI with the bundled virtual display driver package."
        );
        std::process::exit(UNAVAILABLE as i32);
    };
    let code = installation.run_script(action).with_context(|| {
        format!(
            "Could not run virtual display setup. Log: {}",
            installation.log().display()
        )
    })?;
    let diagnostic = match code {
        0 => return Ok(()),
        UNAVAILABLE => "The bundled virtual display driver package is unavailable",
        NOT_ADMIN => "Virtual display setup requires administrator privileges",
        BUSY => "Another virtual display setup operation is in progress",
        CERTIFICATE_DENIED => "Windows refused to trust the local virtual display certificate",
        _ => "The virtual display setup operation failed",
    };
    eprintln!(
        "{diagnostic} (exit {code}). Log: {}",
        installation.log().display()
    );
    std::process::exit(code as i32);
}

async fn capture(capturer: &mut dyn Capturer, mode: Mode, display: &DisplayInfo) -> Result<()> {
    let inventory = capturer.displays()?;
    ensure!(
        inventory.iter().any(|info| info.id == display.id),
        "DXGI did not enumerate the virtual display"
    );
    let mut frames = capturer.start(
        &display.id,
        CaptureOptions {
            target_fps: 30,
            ..Default::default()
        },
    )?;
    let frame = tokio::time::timeout(Duration::from_secs(10), frames.recv())
        .await
        .context("timed out capturing a virtual display frame")?
        .context("capture ended before delivering a frame")?;
    frame.validate()?;
    ensure!(
        (frame.width, frame.height) == (mode.width, mode.height),
        "capture returned {}x{}",
        frame.width,
        frame.height
    );
    capturer.stop()?;
    println!(
        "Enumerated {} and captured a {}x{} frame.",
        display.name, frame.width, frame.height
    );
    Ok(())
}

async fn verify(primary: bool) -> Result<()> {
    let mut capturer = default_capturer()?;
    let before = capturer.displays()?;
    let first = Mode {
        width: 1920,
        height: 1080,
        hz: 60,
    };
    let second = Mode {
        width: 2560,
        height: 1440,
        hz: 60,
    };
    let mut display = VirtualDisplay::create(
        Desktop::Current,
        Options {
            mode: first,
            slot: None,
            placement: Placement::Right,
            primary,
        },
    )
    .context("could not create the test virtual display")?;
    let original_id = display.display()?;
    ensure!(
        !primary || original_id.is_primary,
        "virtual display did not become primary"
    );
    capture(&mut *capturer, first, &original_id).await?;
    display.resize(second)?;
    let resized = display.display()?;
    ensure!(
        resized.id == original_id.id,
        "resizing changed the monitor device identity"
    );
    ensure!(
        !primary || resized.is_primary,
        "resizing changed the primary display"
    );
    capture(&mut *capturer, second, &resized).await?;
    display.release()?;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    loop {
        let live = capturer.displays()?;
        let removed = !live.iter().any(|info| info.id == original_id.id);
        let restored = before.iter().all(|original| {
            live.iter().any(|info| {
                info.id == original.id
                    && info.is_primary == original.is_primary
                    && info.position_pixels == original.position_pixels
            })
        });
        if removed && restored {
            break;
        }
        ensure!(
            tokio::time::Instant::now() < deadline,
            "display removal or arrangement restoration timed out"
        );
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    println!("Removed the virtual display and verified the original arrangement.");
    Ok(())
}
