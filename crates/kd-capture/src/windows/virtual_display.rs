//! Control and arrangement of displays backed by the Windows indirect driver.

mod bridge;
mod driver;
mod install;
mod layout;
mod model;
mod open_trace;

use std::{
    sync::Mutex,
    time::{Duration, Instant},
};

use crate::{CaptureError, DisplayInfo, Result};
use driver::Driver;
use layout::Config;
use model::{Arrangement, Endpoint, SLOT_COUNT, Target};

pub use install::{adapter_installed, install_device, verify_package_signature};
pub use model::{Mode, Placement};

static PRIMARY_LEASED: Mutex<bool> = Mutex::new(false);

/// Where the display arrangement can be modified.
#[derive(Clone, Copy, Debug)]
pub enum Desktop {
    /// The current interactive console.
    Current,
    /// The verified physical console session served by the desktop helper.
    Console(u32),
}

/// Settings for one leased virtual display.
#[derive(Clone, Copy, Debug)]
pub struct Options {
    /// Resolution and refresh rate.
    pub mode: Mode,
    /// Preferred stable connector from 1 through 4, if any.
    pub slot: Option<u32>,
    /// Initial placement on the extended desktop.
    pub placement: Placement,
    /// Temporarily make this display primary.
    pub primary: bool,
}

/// Probes the driver and retries cleanup of any disconnected clients' orphaned displays.
pub fn probe() -> Result<()> {
    Driver::open()?.list().map(|_| ())
}

/// Whether this process is in the active physical console session.
pub fn current_console() -> bool {
    bridge::in_console()
}

/// Stable connector numbers and modes currently registered with the driver.
pub fn list() -> Result<Vec<(u32, Mode)>> {
    Ok(Driver::open()?
        .list()?
        .into_iter()
        .map(|record| (record.slot, record.mode))
        .collect())
}

/// Starts the SYSTEM-only display pipe in the active console helper.
pub fn start_console_worker() {
    bridge::start();
}

/// The ID and current geometry of a leased Windows display.
pub struct VirtualDisplay {
    inner: Option<Transport>,
}

enum Transport {
    Local(LocalDisplay),
    Console(Mutex<bridge::Client>),
}

impl VirtualDisplay {
    /// Creates and attaches a display to the requested console.
    pub fn create(desktop: Desktop, options: Options) -> Result<Self> {
        options.validate()?;
        let inner = match desktop {
            Desktop::Current => Transport::Local(LocalDisplay::create(options)?),
            Desktop::Console(session) => {
                Transport::Console(Mutex::new(bridge::Client::create(session, options)?))
            }
        };
        Ok(Self { inner: Some(inner) })
    }

    /// Reads the live display from the same DXGI inventory used for desktop capture.
    pub fn display(&self) -> Result<DisplayInfo> {
        match self.inner.as_ref().ok_or(CaptureError::Unsupported)? {
            Transport::Local(display) => display.display(),
            Transport::Console(client) => client.lock().expect("virtual display client").display(),
        }
    }

    /// Changes the video mode while retaining the connector and its serial number.
    pub fn resize(&mut self, mode: Mode) -> Result<()> {
        mode.validate()?;
        match self.inner.as_mut().ok_or(CaptureError::Unsupported)? {
            Transport::Local(display) => display.resize(mode),
            Transport::Console(client) => client
                .get_mut()
                .expect("virtual display client")
                .resize(mode),
        }
    }

    /// Repositions the extended display without changing its connector or mode.
    pub fn place(&mut self, placement: Placement) -> Result<()> {
        match self.inner.as_mut().ok_or(CaptureError::Unsupported)? {
            Transport::Local(display) => display.place(placement),
            Transport::Console(client) => client
                .get_mut()
                .expect("virtual display client")
                .place(placement),
        }
    }

    /// Requests the nearest Windows per-monitor DPI scaling step for this display.
    pub fn set_scale(&mut self, percent: u32) -> Result<()> {
        if !(25..=1600).contains(&percent) {
            return Err(CaptureError::InvalidInput(
                "invalid requested display scale".into(),
            ));
        }
        match self.inner.as_mut().ok_or(CaptureError::Unsupported)? {
            Transport::Local(display) => display.set_scale(percent),
            Transport::Console(client) => client
                .get_mut()
                .expect("virtual display client")
                .set_scale(percent),
        }
    }

    /// Removes the display and restores the original desktop arrangement.
    pub fn release(&mut self) -> Result<()> {
        match self.inner.take() {
            Some(Transport::Local(mut display)) => display.release(),
            Some(Transport::Console(client)) => client
                .into_inner()
                .expect("virtual display client")
                .release(),
            None => Ok(()),
        }
    }
}

impl Options {
    fn validate(self) -> Result<()> {
        self.mode.validate()?;
        if self
            .slot
            .is_some_and(|slot| !(1..=SLOT_COUNT).contains(&slot))
        {
            return Err(CaptureError::InvalidInput(
                "virtual display slot must be in 1..=4".into(),
            ));
        }
        Ok(())
    }
}

struct LocalDisplay {
    driver: Option<Driver>,
    endpoint: Endpoint,
    options: Options,
    original: Option<Arrangement<Target>>,
}

impl LocalDisplay {
    fn create(options: Options) -> Result<Self> {
        options.validate()?;
        if !bridge::in_console() {
            return Err(CaptureError::Unsupported);
        }
        let mut primary_leased = PRIMARY_LEASED.lock().expect("desktop arrangement");
        if options.primary && *primary_leased {
            return Err(CaptureError::VirtualDisplayLimit);
        }
        let driver = Driver::open()?;
        let previous = Config::active()?.record();
        let endpoint = driver.add(options.slot.unwrap_or(0), options.mode)?;
        if let Err(error) = attach(endpoint, options, &previous) {
            // Closing the driver handle also retries removal if this operation fails.
            let _ = driver.remove(endpoint.display);
            drop(driver);
            let _ = Config::active().and_then(|config| config.restore(&previous, endpoint.target));
            return Err(error);
        }
        if options.primary {
            *primary_leased = true;
        }
        Ok(Self {
            driver: Some(driver),
            endpoint,
            original: options.primary.then_some(previous),
            options,
        })
    }

    fn display(&self) -> Result<DisplayInfo> {
        let id = layout::monitor_id(self.endpoint.target)?;
        let mut info = super::enumerate()?
            .into_iter()
            .map(|display| display.info)
            .find(|display| display.id.eq_ignore_ascii_case(&id))
            .ok_or(CaptureError::DisplayNotFound(id))?;
        info.name = format!("Virtual LCD {}", self.endpoint.display.slot);
        info.is_virtual = true;
        Ok(info)
    }

    fn resize(&mut self, mode: Mode) -> Result<()> {
        if mode == self.endpoint.display.mode {
            return Ok(());
        }
        let _layout = PRIMARY_LEASED.lock().expect("desktop arrangement");
        let driver = self.driver.as_ref().ok_or(CaptureError::Unsupported)?;
        let live = Config::active()?.record();
        let slot = self.endpoint.display.slot;
        let old = self.endpoint.display.mode;
        let state = self.original.as_ref().unwrap_or(&live);
        let new_options = Options {
            mode,
            ..self.options
        };
        let resized = driver
            .resize(slot, mode)
            .and_then(|endpoint| attach(endpoint, new_options, state).map(|()| endpoint));
        match resized {
            Ok(endpoint) => {
                self.endpoint = endpoint;
                self.options = new_options;
                Ok(())
            }
            Err(error) => {
                if let Ok(endpoint) = driver.resize(slot, old) {
                    self.endpoint = endpoint;
                    if let Err(rollback) = attach(endpoint, self.options, state) {
                        tracing::warn!(%rollback, "could not restore the Windows virtual display mode");
                    }
                }
                Err(error)
            }
        }
    }

    fn place(&mut self, placement: Placement) -> Result<()> {
        if self.options.primary {
            return Err(CaptureError::Unsupported);
        }
        let _layout = PRIMARY_LEASED.lock().expect("desktop arrangement");
        layout::place_active(self.endpoint, placement)?;
        self.options.placement = placement;
        Ok(())
    }

    fn set_scale(&self, percent: u32) -> Result<()> {
        let _layout = PRIMARY_LEASED.lock().expect("desktop arrangement");
        layout::set_scale(self.endpoint, percent)
    }

    fn release(&mut self) -> Result<()> {
        let Some(driver) = self.driver.take() else {
            return Ok(());
        };
        let mut primary_leased = PRIMARY_LEASED.lock().expect("desktop arrangement");
        let removed = driver.remove(self.endpoint.display);
        drop(driver);
        let restored = self.original.take().map_or(Ok(()), |original| {
            Config::active()?.restore(&original, self.endpoint.target)
        });
        if self.options.primary {
            *primary_leased = false;
        }
        removed.and(restored)
    }
}

impl Drop for LocalDisplay {
    fn drop(&mut self) {
        if let Err(error) = self.release() {
            tracing::warn!(%error, "could not release the Windows virtual display");
        }
    }
}

fn attach(endpoint: Endpoint, options: Options, previous: &Arrangement<Target>) -> Result<()> {
    layout::attach(endpoint, previous, options.placement, options.primary)?;
    let deadline = Instant::now() + Duration::from_secs(4);
    let mut applied = Instant::now();
    let mut reapplied = 0;
    loop {
        let active = Config::active().is_ok_and(|config| config.mode_is_active(endpoint));
        if active
            && let Ok(id) = layout::monitor_id(endpoint.target)
            && let Ok(displays) = super::enumerate()
            && displays.into_iter().any(|display| {
                let info = display.info;
                info.id.eq_ignore_ascii_case(&id)
                    && info.width == options.mode.width
                    && info.height == options.mode.height
                    && (!options.primary || info.is_primary)
            })
        {
            return Ok(());
        }
        if Instant::now() >= deadline {
            return Err(CaptureError::Timeout(
                "waiting for the Windows virtual display in DXGI",
            ));
        }
        // The configuration is session-local, so when a resize announces the monitor again
        // Windows can bring back the mode it saved for it. Apply ours again once that settles.
        if !active && reapplied < 3 && applied.elapsed() >= Duration::from_millis(500) {
            if let Err(error) =
                layout::attach(endpoint, previous, options.placement, options.primary)
            {
                tracing::debug!(%error, "could not reapply the Windows virtual display mode");
            }
            applied = Instant::now();
            reapplied += 1;
        }
        std::thread::sleep(Duration::from_millis(80));
    }
}
