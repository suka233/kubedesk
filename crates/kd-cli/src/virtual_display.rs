use std::{path::PathBuf, time::Duration};

use anyhow::{Context, Result, ensure};
use clap::Subcommand;
use kd_capture::{
    CaptureOptions, Capturer, DisplayInfo, default_capturer,
    windows::virtual_display::{self, Desktop, Mode, Options, Placement, VirtualDisplay},
};

#[derive(Subcommand)]
pub(crate) enum Command {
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
