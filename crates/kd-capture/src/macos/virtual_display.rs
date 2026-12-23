//! Runtime bindings for the experimental CoreGraphics virtual display API.
//! The classes are private and their Objective-C ABI can change with macOS.

use super::*;
use objc2::{
    available,
    runtime::{AnyClass, Bool},
    sel,
};
use std::{
    collections::BTreeMap,
    fmt,
    sync::atomic::{AtomicU32, Ordering},
    thread,
};

mod identity;
pub use identity::VirtualDisplayScope;

const VENDOR_ID: u32 = 0x6b64;
const READY_TIMEOUT: Duration = Duration::from_secs(2);
// An application display can take over two seconds to reach another mode, and longer if its last
// change was a moment ago. Giving up early means replacing the display, and once that fails macOS
// may refuse this process another one until it exits.
const APP_VIEW_RESIZE_TIMEOUT: Duration = Duration::from_secs(4);
const APP_VIEW_RESIZE_INTERVAL: Duration = Duration::from_millis(300);
// Up to four attempts: original, rebuild, narrower, and narrower HiDPI.
// Each can spend one readiness and one release wait. Allow one second of overhead.
const CREATE_TIMEOUT: Duration = Duration::from_secs(READY_TIMEOUT.as_secs() * 2 * 4 + 1);
// Each attempt at an application display can also wait for its mode to be applied again.
const APP_VIEW_CREATE_TIMEOUT: Duration = Duration::from_secs(READY_TIMEOUT.as_secs() * 3 * 4 + 1);
// A display created right after another one was released can stay at one point until its mode is
// applied again. Ordinary activation passes through that state in up to about a second.
const PLACEHOLDER_SETTLE: Duration = Duration::from_millis(1200);
const SUBSTITUTE_SETTLE: Duration = Duration::from_millis(200);
const MIN_HIDPI_POINTS: (u32, u32) = (960, 540);
static WORKSPACE_DISPLAYS: AtomicU32 = AtomicU32::new(0);
static EXTENDED_DISPLAYS: AtomicU32 = AtomicU32::new(0);
static REMOTE_DISPLAYS: AtomicU32 = AtomicU32::new(0);
static MATCHED_DISPLAYS: AtomicU32 = AtomicU32::new(0);
static APP_VIEW_DISPLAYS: AtomicU32 = AtomicU32::new(0);
static OWNED_DISPLAYS: Mutex<BTreeMap<u32, OwnedDisplay>> = Mutex::new(BTreeMap::new());
static RECOVERED_SLOTS: Mutex<BTreeSet<u32>> = Mutex::new(BTreeSet::new());

#[derive(Clone, Copy, PartialEq, Eq)]
enum Kind {
    Workspace,
    Remote,
    Extended,
    Matched,
    AppView,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum ProductIdentity {
    Original,
    Alternate,
}

impl ProductIdentity {
    fn other(self) -> Self {
        match self {
            Self::Original => Self::Alternate,
            Self::Alternate => Self::Original,
        }
    }

    fn preferred(serial: u32) -> Self {
        if RECOVERED_SLOTS
            .lock()
            .expect("recovered display slots")
            .contains(&serial)
        {
            Self::Alternate
        } else {
            Self::Original
        }
    }

    fn remember(self, serial: u32) {
        let mut recovered = RECOVERED_SLOTS.lock().expect("recovered display slots");
        match self {
            Self::Original => recovered.remove(&serial),
            Self::Alternate => recovered.insert(serial),
        };
    }
}

#[derive(Clone, Copy)]
enum Creation {
    Initial,
    Adjust,
    Replacement(ProductIdentity),
}

impl Kind {
    fn product_id(self, identity: ProductIdentity) -> u32 {
        let product = match self {
            Self::Workspace => 0x7764,
            Self::Remote => 0x7264,
            Self::Extended => 0x6564,
            Self::Matched => 0x6d64,
            Self::AppView => 0x6164,
        };
        // Keep a fixed pair of identities per slot. WindowServer derives a display UUID
        // from the vendor, product and serial and uses it to restore a saved layout.
        product | u32::from(self.can_retry_identity() && identity == ProductIdentity::Alternate)
    }

    fn can_retry_identity(self) -> bool {
        matches!(self, Self::Extended | Self::Matched | Self::AppView)
    }

    fn matches_product(self, product: u32) -> bool {
        product == self.product_id(ProductIdentity::Original)
            || product == self.product_id(ProductIdentity::Alternate)
    }

    /// How long a mode change may take, and how long after the previous one it starts.
    fn resize_timing(self) -> (Duration, Duration) {
        match self {
            Self::AppView => (APP_VIEW_RESIZE_TIMEOUT, APP_VIEW_RESIZE_INTERVAL),
            Self::Workspace | Self::Remote | Self::Extended | Self::Matched => {
                (READY_TIMEOUT, Duration::ZERO)
            }
        }
    }

    /// How long to wait for the owning thread to report a mode change.
    fn resize_reply_timeout(self) -> Duration {
        let (timeout, interval) = self.resize_timing();
        interval + timeout + Duration::from_secs(1)
    }

    fn reserve(self) -> Result<DisplaySlot> {
        let slots = match self {
            Self::Workspace => &WORKSPACE_DISPLAYS,
            Self::Remote => &REMOTE_DISPLAYS,
            Self::Extended => &EXTENDED_DISPLAYS,
            Self::Matched => &MATCHED_DISPLAYS,
            Self::AppView => &APP_VIEW_DISPLAYS,
        };
        let maximum = self.slots().len() as u32;
        slots
            .fetch_update(Ordering::AcqRel, Ordering::Acquire, |active| {
                (active < maximum).then_some(active + 1)
            })
            .map_err(|_| CaptureError::VirtualDisplayLimit)?;
        Ok(DisplaySlot(slots))
    }
}

struct DisplaySlot(&'static AtomicU32);

impl Drop for DisplaySlot {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::Release);
    }
}

struct Classes {
    display: &'static AnyClass,
    descriptor: &'static AnyClass,
    settings: &'static AnyClass,
    mode: &'static AnyClass,
}

impl Classes {
    fn load() -> Option<Self> {
        if !available!(macos = 14.0) {
            return None;
        }
        let display = AnyClass::get(c"CGVirtualDisplay")?;
        let descriptor = AnyClass::get(c"CGVirtualDisplayDescriptor")?;
        let settings = AnyClass::get(c"CGVirtualDisplaySettings")?;
        let mode = AnyClass::get(c"CGVirtualDisplayMode")?;
        display
            .verify_sel::<(*mut AnyObject,), *mut AnyObject>(sel!(initWithDescriptor:))
            .ok()?;
        display
            .verify_sel::<(*mut AnyObject,), Bool>(sel!(applySettings:))
            .ok()?;
        display.verify_sel::<(), u32>(sel!(displayID)).ok()?;
        descriptor
            .verify_sel::<(*mut NSString,), ()>(sel!(setName:))
            .ok()?;
        // Some runtimes encode the libdispatch object as NSObject rather than a block.
        descriptor
            .verify_sel::<(*mut AnyObject,), ()>(sel!(setQueue:))
            .ok()?;
        descriptor
            .verify_sel::<(u32,), ()>(sel!(setVendorID:))
            .ok()?;
        descriptor
            .verify_sel::<(u32,), ()>(sel!(setProductID:))
            .ok()?;
        descriptor
            .verify_sel::<(u32,), ()>(sel!(setSerialNumber:))
            .ok()?;
        descriptor
            .verify_sel::<(u32,), ()>(sel!(setMaxPixelsWide:))
            .ok()?;
        descriptor
            .verify_sel::<(u32,), ()>(sel!(setMaxPixelsHigh:))
            .ok()?;
        descriptor
            .verify_sel::<(CGSize,), ()>(sel!(setSizeInMillimeters:))
            .ok()?;
        settings.verify_sel::<(u32,), ()>(sel!(setHiDPI:)).ok()?;
        settings
            .verify_sel::<(*mut AnyObject,), ()>(sel!(setModes:))
            .ok()?;
        mode.verify_sel::<(u32, u32, f64), *mut AnyObject>(sel!(initWithWidth:height:refreshRate:))
            .ok()?;
        Some(Self {
            display,
            descriptor,
            settings,
            mode,
        })
    }

    fn create(
        &self,
        kind: Kind,
        identity: ProductIdentity,
        (max_width, max_height): (u32, u32),
        mode: Mode,
        serial: u32,
    ) -> Result<(Retained<AnyObject>, u32)> {
        let queue = DispatchQueue::new("capture.virtual-display", None);
        let name = NSString::from_str(match kind {
            Kind::Workspace => "KubeDesk Workspace",
            Kind::Remote => "KubeDesk Virtual Display",
            Kind::Extended => "KubeDesk Extended Display",
            Kind::Matched => "KubeDesk Window Match",
            Kind::AppView => "KubeDesk Application Display",
        });
        let failure =
            || CaptureError::Platform("macOS rejected the virtual display descriptor".into());
        // SAFETY: The macOS runtime supplied the classes and verified these selectors' ABIs.
        // The descriptor retains its dispatch queue. The display retains the applied settings.
        unsafe {
            let descriptor: Option<Retained<AnyObject>> = msg_send![self.descriptor, new];
            let descriptor = descriptor.ok_or_else(failure)?;
            let _: () = msg_send![&*descriptor, setName: &*name];
            let _: () = msg_send![&*descriptor, setQueue: &*queue];
            let _: () = msg_send![&*descriptor, setVendorID: VENDOR_ID];
            let _: () = msg_send![&*descriptor, setProductID: kind.product_id(identity)];
            let _: () = msg_send![&*descriptor, setSerialNumber: serial];
            let _: () = msg_send![&*descriptor, setMaxPixelsWide: max_width];
            let _: () = msg_send![&*descriptor, setMaxPixelsHigh: max_height];
            let _: () = msg_send![&*descriptor, setSizeInMillimeters:
                physical_size((max_width, max_height), mode)];
            let allocated: objc2::rc::Allocated<AnyObject> = msg_send![self.display, alloc];
            let display: Option<Retained<AnyObject>> =
                msg_send![allocated, initWithDescriptor: &*descriptor];
            let display = display.ok_or_else(failure)?;
            self.apply_mode(&display, mode)?;
            let id: u32 = msg_send![&*display, displayID];
            if id == 0 {
                return Err(failure());
            }
            Ok((display, id))
        }
    }

    fn apply_mode(&self, display: &AnyObject, mode: Mode) -> Result<()> {
        let failure =
            || CaptureError::Platform(format!("macOS rejected the virtual display mode {mode}"));
        let (width, height) = mode.points();
        // SAFETY: The runtime verified these classes and selectors in `load`.
        unsafe {
            let settings: Option<Retained<AnyObject>> = msg_send![self.settings, new];
            let settings = settings.ok_or_else(failure)?;
            let _: () = msg_send![&*settings, setHiDPI: u32::from(mode.hi_dpi)];
            let allocated: objc2::rc::Allocated<AnyObject> = msg_send![self.mode, alloc];
            let refresh = f64::from(mode.refresh_hz.unwrap_or(60));
            let mode: Option<Retained<AnyObject>> =
                msg_send![allocated, initWithWidth: width, height: height, refreshRate: refresh];
            let modes = NSArray::from_retained_slice(&[mode.ok_or_else(failure)?]);
            let _: () = msg_send![&*settings, setModes: &*modes];
            let applied: Bool = msg_send![display, applySettings: &*settings];
            applied.as_bool().then_some(()).ok_or_else(failure)
        }
    }
}

fn physical_size(limit: (u32, u32), mode: Mode) -> CGSize {
    // macOS may substitute a system mode when the descriptor's density is unsuitable.
    // Use 25.4 mm per inch at 96 pixels/inch for 1x. For HiDPI, use 192 points/inch
    // of the halved pixel limit so smaller 2x modes retain sufficient density.
    let points_per_inch = if mode.hi_dpi { 192.0 } else { 96.0 };
    let mm_per_pixel = 25.4 / points_per_inch / f64::from(mode.scale());
    CGSize::new(
        f64::from(limit.0) * mm_per_pixel,
        f64::from(limit.1) * mm_per_pixel,
    )
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct Mode {
    pub(super) pixels: (u32, u32),
    hi_dpi: bool,
    refresh_hz: Option<u32>,
}

impl Mode {
    fn requested(pixels: (u32, u32), limit: (u32, u32), hi_dpi: bool) -> Result<Self> {
        let mut mode = Self {
            pixels,
            hi_dpi,
            refresh_hz: None,
        };
        if hi_dpi && !mode.meets_hidpi_minimum() {
            tracing::info!(requested = %mode, "using 1x below the macOS virtual display HiDPI minimum");
            mode.hi_dpi = false;
        }
        if pixels.0 == 0
            || pixels.1 == 0
            || !mode.fits(limit)
            || (mode.hi_dpi && !mode.has_even_pixels())
        {
            return Err(CaptureError::InvalidInput(
                "virtual display mode outside its pixel limits".into(),
            ));
        }
        Ok(mode)
    }

    /// Holds an upright application display to the HiDPI minimum of the same display on its side.
    fn app_view(pixels: (u32, u32), limit: (u32, u32), hi_dpi: bool) -> Result<Self> {
        if pixels.0 >= pixels.1 {
            return Self::requested(pixels, limit, hi_dpi);
        }
        Self::requested((pixels.1, pixels.0), (limit.1, limit.0), hi_dpi)
            .map(|mode| Self { pixels, ..mode })
    }

    fn meets_hidpi_minimum(self) -> bool {
        let (width, height) = self.points();
        width >= MIN_HIDPI_POINTS.0 && height >= MIN_HIDPI_POINTS.1
    }

    fn has_even_pixels(self) -> bool {
        self.pixels.0.is_multiple_of(2) && self.pixels.1.is_multiple_of(2)
    }

    fn narrower(self) -> Option<Self> {
        let (width, height) = self.pixels;
        let width = width.checked_sub(2).filter(|&width| width > 0)?;
        let mode = Self {
            pixels: (width, height),
            ..self
        };
        // Reducing a validated width by two preserves both its limit and parity.
        (!mode.hi_dpi || mode.meets_hidpi_minimum()).then_some(mode)
    }

    fn hidpi_fallback(self) -> Option<Self> {
        let fallback = Self {
            hi_dpi: true,
            ..self
        };
        (!self.hi_dpi && fallback.meets_hidpi_minimum() && fallback.has_even_pixels())
            .then_some(fallback)
    }

    fn creation_limit(self, limit: (u32, u32)) -> (u32, u32) {
        if self.hi_dpi {
            return limit;
        }
        fn cap_axis(pixels: u32, limit: u32) -> u32 {
            let pixels = u64::from(pixels);
            let expanded = pixels * 4 / 3;
            let even = expanded - expanded % 2;
            // Keep one-pixel axes representable after rounding down.
            even.max(pixels).min(u64::from(limit)) as u32
        }
        (
            cap_axis(self.pixels.0, limit.0),
            cap_axis(self.pixels.1, limit.1),
        )
    }

    fn from_bounds(bounds: CGRect, hi_dpi: bool) -> Option<Self> {
        let (width, height) = (bounds.size.width.round(), bounds.size.height.round());
        let valid = 1.0..=f64::from(u32::MAX);
        if !valid.contains(&width) || !valid.contains(&height) {
            return None;
        }
        let scale = if hi_dpi { 2 } else { 1 };
        Some(Self {
            pixels: (
                (width as u32).checked_mul(scale)?,
                (height as u32).checked_mul(scale)?,
            ),
            hi_dpi,
            refresh_hz: None,
        })
    }

    fn fits(self, (max_width, max_height): (u32, u32)) -> bool {
        self.pixels.0 <= max_width && self.pixels.1 <= max_height
    }

    pub(super) fn scale(self) -> u32 {
        if self.hi_dpi { 2 } else { 1 }
    }

    /// Whether this is the size macOS reports before it has applied any mode.
    fn is_placeholder(self) -> bool {
        self.points() == (1, 1)
    }

    fn points(self) -> (u32, u32) {
        let scale = self.scale();
        (self.pixels.0 / scale, self.pixels.1 / scale)
    }
}

impl fmt::Display for Mode {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let (point_width, point_height) = self.points();
        let (width, height) = self.pixels;
        write!(
            f,
            "{point_width}x{point_height} points, {width}x{height} pixels, HiDPI={}",
            self.hi_dpi
        )
    }
}

struct OwnedDisplay {
    hi_dpi: bool,
    log_match_capture: bool,
    releasing: bool,
    app_capture: Option<Arc<super::shareable_content::Stage>>,
}

struct DisplayRegistration(u32);

impl DisplayRegistration {
    fn new(id: u32, kind: Kind, hi_dpi: bool) -> Self {
        owned_displays().insert(
            id,
            OwnedDisplay {
                hi_dpi,
                log_match_capture: matches!(kind, Kind::Matched),
                releasing: false,
                app_capture: matches!(kind, Kind::AppView)
                    .then(|| Arc::new(super::shareable_content::Stage::new(id))),
            },
        );
        Self(id)
    }
}

impl Drop for DisplayRegistration {
    fn drop(&mut self) {
        owned_displays().remove(&self.0);
    }
}

fn owned_displays() -> std::sync::MutexGuard<'static, BTreeMap<u32, OwnedDisplay>> {
    OWNED_DISPLAYS
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

pub(super) fn owned_mode(id: u32, bounds: CGRect) -> Option<Result<Mode>> {
    let hi_dpi = owned_displays().get(&id)?.hi_dpi;
    // The current mode can stay unavailable to the process that created this display.
    Some(
        Mode::from_bounds(bounds, hi_dpi)
            .ok_or_else(|| CaptureError::DisplayNotFound(id.to_string())),
    )
}

pub(super) fn app_capture(id: u32) -> Result<Arc<super::shareable_content::Stage>> {
    owned_displays()
        .get(&id)
        .filter(|display| !display.releasing)
        .and_then(|display| display.app_capture.clone())
        .ok_or_else(|| CaptureError::DisplayNotFound(id.to_string()))
}

pub(super) fn take_match_capture_diagnostics(id: u32) -> bool {
    owned_displays()
        .get_mut(&id)
        .is_some_and(|display| std::mem::take(&mut display.log_match_capture))
}

pub(super) fn mark_releasing(id: u32) {
    if let Some(display) = owned_displays().get_mut(&id) {
        display.releasing = true;
    }
}

pub(super) fn is_releasing(id: u32) -> bool {
    owned_displays()
        .get(&id)
        .is_some_and(|display| display.releasing)
}

enum CreateError {
    Native(CaptureError),
    BoundsUnavailable(CaptureError),
}

struct NativeDisplay {
    object: Option<Retained<AnyObject>>,
    registration: DisplayRegistration,
    product_identity: ProductIdentity,
}

impl NativeDisplay {
    fn create(
        classes: &Classes,
        kind: Kind,
        product_identity: ProductIdentity,
        limit: (u32, u32),
        mode: Mode,
        serial: u32,
        try_other_identity_early: bool,
    ) -> std::result::Result<(Self, Mode), CreateError> {
        // A previous candidate can still be online after a timed-out removal.
        if identity::product_online(kind.product_id(product_identity), serial)
            .map_err(CreateError::Native)?
        {
            return Err(CreateError::Native(CaptureError::VirtualDisplayLimit));
        }
        let creating = Instant::now();
        let (object, id) = objc2::rc::autoreleasepool(|_| {
            classes.create(kind, product_identity, limit, mode, serial)
        })
        .map_err(CreateError::Native)?;
        let settings_applied = Instant::now();
        let display = Self {
            object: Some(object),
            registration: DisplayRegistration::new(id, kind, mode.hi_dpi),
            product_identity,
        };
        let actual = wait_for_mode(id, mode, READY_TIMEOUT, |actual| {
            creation_settle(kind, actual, try_other_identity_early)
        })
        .map_err(CreateError::BoundsUnavailable)?;
        if kind.can_retry_identity() {
            tracing::debug!(
                display_id = id,
                settings_ms = (settings_applied - creating).as_millis(),
                activation_ms = settings_applied.elapsed().as_millis(),
                "application or match display mode observed"
            );
        }
        Ok((display, actual))
    }

    fn apply(&self, classes: &Classes, mode: Mode, timeout: Duration) -> Result<Mode> {
        objc2::rc::autoreleasepool(|_| {
            classes.apply_mode(self.object.as_ref().expect("live display"), mode)
        })?;
        wait_for_mode(self.registration.0, mode, timeout, |_| None)
    }
}

impl Drop for NativeDisplay {
    fn drop(&mut self) {
        let id = self.registration.0;
        objc2::rc::autoreleasepool(|_| {
            annotation_filter::stop_captures_for_virtual_display(id);
            drop(self.object.take());
        });
        let deadline = Instant::now() + READY_TIMEOUT;
        while Instant::now() < deadline && active_display_ids().is_ok_and(|ids| ids.contains(&id)) {
            thread::sleep(Duration::from_millis(20));
        }
        if active_display_ids().is_ok_and(|ids| ids.contains(&id)) {
            tracing::warn!(
                display_id = id,
                "macOS virtual display still active after release"
            );
        }
    }
}

enum Command {
    Resize(Mode, mpsc::SyncSender<Result<Mode>>),
    Release,
}

/// Runs mode changes on the owning thread until the display is released.
fn serve_resizes(
    kind: Kind,
    work: &mpsc::Receiver<Command>,
    mut change: impl FnMut(Mode, Duration) -> Result<Mode>,
) {
    let (timeout, interval) = kind.resize_timing();
    let mut changed = Instant::now();
    while let Ok(Command::Resize(mode, reply)) = work.recv() {
        thread::sleep(interval.saturating_sub(changed.elapsed()));
        let actual = change(mode, timeout);
        changed = Instant::now();
        let _ = reply.send(actual);
    }
}

pub(super) fn is_workspace_display(id: u32) -> bool {
    is_kind(id, Kind::Workspace)
}

pub(super) fn is_app_view_display(id: u32) -> bool {
    is_kind(id, Kind::AppView)
}

pub(super) fn is_hidden_display(id: u32) -> bool {
    matches!(native_kind(id), Some(Kind::Workspace | Kind::AppView))
}

fn native_kind(id: u32) -> Option<Kind> {
    if CGDisplayVendorNumber(id) != VENDOR_ID {
        return None;
    }
    let product = CGDisplayModelNumber(id);
    [
        Kind::Workspace,
        Kind::Remote,
        Kind::Extended,
        Kind::Matched,
        Kind::AppView,
    ]
    .into_iter()
    .find(|kind| kind.matches_product(product))
}

pub(super) fn kind(id: u32) -> Option<VirtualDisplayKind> {
    match native_kind(id)? {
        Kind::Workspace => Some(VirtualDisplayKind::Workspace),
        Kind::Remote | Kind::Extended => Some(VirtualDisplayKind::Remote),
        Kind::Matched => Some(VirtualDisplayKind::WindowMatch),
        Kind::AppView => Some(VirtualDisplayKind::AppView),
    }
}

fn is_kind(id: u32, kind: Kind) -> bool {
    CGDisplayVendorNumber(id) == VENDOR_ID && kind.matches_product(CGDisplayModelNumber(id))
}

pub(crate) fn supported() -> bool {
    Classes::load().is_some()
}

/// Owns a macOS virtual display. Its creating thread releases it on drop.
pub struct VirtualDisplay {
    id: u32,
    requested: Mode,
    limit: (u32, u32),
    commands: mpsc::Sender<Command>,
    removed: Option<mpsc::Receiver<()>>,
    resize_timeout: Duration,
    removal_timeout: Duration,
    scope: VirtualDisplayScope,
    product_identity: ProductIdentity,
}

impl VirtualDisplay {
    /// Creates an extended workspace display, accepting the system's mode if needed.
    pub fn new(width: u32, height: u32) -> Result<Self> {
        VirtualDisplayScope::default().workspace(width, height)
    }

    /// Creates a virtual monitor in the normal display inventory.
    pub fn new_remote(width: u32, height: u32) -> Result<Self> {
        VirtualDisplayScope::default().remote(width, height)
    }

    /// Creates a display for window matching, with its maximum physical size fixed at creation.
    pub fn new_matched(size: (u32, u32), limit: (u32, u32), hi_dpi: bool) -> Result<Self> {
        VirtualDisplayScope::default().matched(size, limit, hi_dpi)
    }

    /// Creates and positions a display for application capture outside the ordinary inventory.
    /// As with matched displays, macOS can limit the usable mode range at creation.
    pub fn new_app_view(size: (u32, u32), limit: (u32, u32), hi_dpi: bool) -> Result<Self> {
        VirtualDisplayScope::default().app_view(size, limit, hi_dpi)
    }

    /// Starts resolving capture metadata while the application windows are being placed.
    pub fn prepare_app_view_capture(&self) {
        if let Ok(stage) = app_capture(self.id) {
            stage.prefetch();
        }
    }

    /// Limits top-level capture on the stage to the selected window IDs.
    pub fn select_app_view_windows(&self, ids: impl IntoIterator<Item = u64>) {
        if let Ok(stage) = app_capture(self.id()) {
            stage.select_roots(ids);
        }
    }

    fn create(
        scope: VirtualDisplayScope,
        kind: Kind,
        size: (u32, u32),
        limit: (u32, u32),
        hi_dpi: bool,
    ) -> Result<Self> {
        let mode = if kind == Kind::AppView {
            Mode::app_view(size, limit, hi_dpi)?
        } else {
            Mode::requested(size, limit, hi_dpi)?
        };
        Self::spawn(scope, kind, mode, limit, Creation::Initial)
    }

    fn spawn(
        scope: VirtualDisplayScope,
        kind: Kind,
        requested: Mode,
        limit: (u32, u32),
        creation: Creation,
    ) -> Result<Self> {
        let classes = Classes::load().ok_or(CaptureError::Unsupported)?;
        let slot = kind.reserve()?;
        let (serial, claim) = scope.claim(kind)?;
        let (ready, result) = mpsc::sync_channel(1);
        let (commands, work) = mpsc::channel();
        let (done, removed) = mpsc::channel();
        let _worker = thread::Builder::new()
            .name("capture.virtual-display".into())
            .spawn(move || {
                let preferred = if kind == Kind::AppView {
                    ProductIdentity::for_app_view_slot(&claim)
                } else if kind.can_retry_identity() {
                    ProductIdentity::preferred(serial)
                } else {
                    ProductIdentity::Original
                };
                let mut first_app_view =
                    kind == Kind::AppView && matches!(creation, Creation::Initial);
                let display = create_mode(
                    kind,
                    requested,
                    limit,
                    creation,
                    preferred,
                    |limit, mode, product| {
                        NativeDisplay::create(
                            &classes,
                            kind,
                            product,
                            limit,
                            mode,
                            serial,
                            std::mem::take(&mut first_app_view),
                        )
                        .map(|created| {
                            recover_placeholder(kind, mode, created, |display| {
                                display.apply(&classes, mode, READY_TIMEOUT)
                            })
                        })
                    },
                );
                match display {
                    Ok((display, limit, mode)) => {
                        let id = display.registration.0;
                        if kind.can_retry_identity() && read_mode(id, requested) == Some(requested)
                        {
                            if kind == Kind::AppView {
                                if preferred != display.product_identity {
                                    display.product_identity.save_app_view_slot(&claim);
                                }
                            } else {
                                display.product_identity.remember(serial);
                            }
                        }
                        if ready
                            .send(Ok((id, limit, mode, display.product_identity)))
                            .is_ok()
                        {
                            serve_resizes(kind, &work, |mode, timeout| {
                                display.apply(&classes, mode, timeout)
                            });
                        }
                    }
                    Err(error) => {
                        let _ = ready.send(Err(error));
                    }
                }
                drop(claim);
                drop(slot);
                let _ = done.send(());
            })
            .map_err(|error| CaptureError::Platform(error.to_string()))?;
        let timeout = match kind {
            Kind::AppView => APP_VIEW_CREATE_TIMEOUT,
            Kind::Workspace | Kind::Remote | Kind::Extended | Kind::Matched => CREATE_TIMEOUT,
        };
        let (id, limit, mode, product_identity) = result.recv_timeout(timeout).map_err(|_| {
            CaptureError::Platform(format!(
                "creating a macOS virtual display timed out with requested {requested}, effective bounds unavailable"
            ))
        })??;
        Ok(Self {
            id,
            requested: mode,
            limit,
            commands,
            removed: Some(removed),
            resize_timeout: kind.resize_reply_timeout(),
            removal_timeout: match kind {
                Kind::Workspace => Duration::from_millis(500),
                Kind::Remote | Kind::Extended | Kind::Matched | Kind::AppView => {
                    READY_TIMEOUT + Duration::from_millis(100)
                }
            },
            scope,
            product_identity,
        })
    }

    /// Resizes a matched display, returning a replacement when the caller needs to migrate windows.
    pub fn resize_matched(
        &mut self,
        size: (u32, u32),
        limit: (u32, u32),
        hi_dpi: bool,
    ) -> Result<Option<Self>> {
        let requested = Mode::requested(size, limit, hi_dpi)?;
        let scope = self.scope;
        self.resize_matched_with(requested, limit, |mode, limit, creation| {
            Self::spawn(scope, Kind::Matched, mode, limit, creation)
        })
    }

    /// Replaces a matched display whose capture did not follow its mode change.
    pub fn rebuild_matched(
        &self,
        size: (u32, u32),
        limit: (u32, u32),
        hi_dpi: bool,
    ) -> Result<Self> {
        let requested = Mode::requested(size, limit, hi_dpi)?;
        Self::spawn(
            self.scope,
            Kind::Matched,
            requested,
            limit,
            Creation::Replacement(self.product_identity.other()),
        )
    }

    fn resize_matched_with<T>(
        &mut self,
        requested: Mode,
        limit: (u32, u32),
        replace: impl FnOnce(Mode, (u32, u32), Creation) -> Result<T>,
    ) -> Result<Option<T>> {
        if requested.hi_dpi != self.requested.hi_dpi || !requested.fits(self.limit) {
            return replace(requested, limit, Creation::Adjust).map(Some);
        }

        match self.resize_in_place(requested) {
            Ok(true) => return Ok(None),
            Ok(false) => {}
            Err(error) => tracing::warn!(%error, "could not apply matched display mode in place"),
        }
        let identity = self.product_identity.other();
        log_identity_retry(Kind::Matched, requested, identity);
        replace(requested, limit, Creation::Replacement(identity)).map(Some)
    }

    /// Changes the pixel dimensions of an application display without replacing its native ID.
    /// Returns an error if the requested size cannot be reached at its current scale.
    pub fn resize_app_view(&mut self, size: (u32, u32)) -> Result<()> {
        if !is_app_view_display(self.id) {
            return Err(CaptureError::InvalidInput(
                "not an application display".into(),
            ));
        }
        let requested = Mode::app_view(size, self.limit, self.requested.hi_dpi)?;
        if requested.hi_dpi != self.requested.hi_dpi {
            return Err(CaptureError::InvalidInput(
                "requested size requires changing the application display scale".into(),
            ));
        }
        let before = DisplayArrangement::capture()?;
        let resized = self.resize_in_place(requested);
        before.restore_app_view_layout()?;
        if !resized? {
            return Err(CaptureError::Platform(format!(
                "macOS substituted a different mode for the requested {requested}"
            )));
        }
        Ok(())
    }

    /// Replaces an application display after its in-place mode change failed.
    pub fn rebuild_app_view(
        &self,
        size: (u32, u32),
        limit: (u32, u32),
        hi_dpi: bool,
    ) -> Result<Self> {
        let requested = Mode::app_view(size, limit, hi_dpi)?;
        let before = DisplayArrangement::capture()?;
        let identity = self.product_identity.other();
        log_identity_retry(Kind::AppView, requested, identity);
        let replacement = Self::spawn(
            self.scope,
            Kind::AppView,
            requested,
            limit,
            Creation::Replacement(identity),
        )
        .and_then(|display| {
            if read_mode(display.id(), requested) == Some(requested) {
                Ok(display)
            } else {
                Err(CaptureError::Platform(format!(
                    "replacement application display did not reach {requested}"
                )))
            }
        });
        before.finish_app_view_creation(replacement)
    }

    fn resize_in_place(&mut self, requested: Mode) -> Result<bool> {
        if read_mode(self.id, requested) != Some(requested) {
            let (reply, applied) = mpsc::sync_channel(1);
            self.commands
                .send(Command::Resize(requested, reply))
                .map_err(|_| CaptureError::Platform("virtual display worker stopped".into()))?;
            let actual = applied
                .recv_timeout(self.resize_timeout)
                .map_err(|_| {
                    CaptureError::Platform(format!(
                        "resizing a macOS virtual display timed out with requested {requested}, effective bounds unavailable"
                    ))
                })??;
            if actual != requested {
                return Ok(false);
            }
        }
        self.requested = requested;
        Ok(true)
    }

    /// Native display handle for ScreenCaptureKit and Quartz geometry lookup.
    pub fn id(&self) -> u32 {
        self.id
    }

    /// Stable identifier used by the native capturer's display inventory.
    pub fn capture_id(&self) -> Result<String> {
        Ok(self.info()?.id)
    }

    /// Current capture geometry, including the effect of any layout changes.
    pub fn info(&self) -> Result<DisplayInfo> {
        display_info(self.id)
    }

    /// Requested physical size, useful for reusing an existing workspace display.
    pub fn requested_size(&self) -> (u32, u32) {
        self.requested.pixels
    }

    /// Maximum physical size accepted by the current virtual display descriptor.
    pub fn maximum_size(&self) -> (u32, u32) {
        self.limit
    }

    /// Converts Quartz points to pixels for the active mode.
    pub fn scale_factor(&self) -> f64 {
        f64::from(self.requested.scale())
    }

    /// Current display rectangle in Quartz desktop points.
    pub fn bounds(&self) -> Result<Rect> {
        active_bounds(self.id).ok_or_else(|| CaptureError::DisplayNotFound(self.id.to_string()))
    }

    /// Quartz bounds of the other application displays owned by this process.
    pub fn other_app_view_bounds(&self) -> Vec<Rect> {
        let displays: Vec<_> = owned_displays()
            .iter()
            .filter(|&(id, display)| {
                *id != self.id && !display.releasing && display.app_capture.is_some()
            })
            .map(|(&id, _)| id)
            .collect();
        displays.into_iter().filter_map(active_bounds).collect()
    }

    /// Usable Quartz bounds without the menu bar and Dock, if AppKit lists the display.
    pub fn work_area(&self) -> Result<Option<Rect>> {
        self.work_area_with_timeout(Duration::from_secs(1))
    }

    /// Reads the work area within the caller's wait budget when using the main queue.
    pub fn work_area_with_timeout(&self, timeout: Duration) -> Result<Option<Rect>> {
        // AppKit can still be processing a display change. Stage placement can use
        // its Quartz bounds and menu-bar inset while that inventory catches up.
        super::work_areas(Some(self.id), timeout).map(|areas| areas.into_iter().next())
    }

    /// Makes this display primary, aligning it with `source` in a layout saved before creation.
    /// A display being replaced is moved aside until its windows can be migrated.
    pub fn make_primary(
        &self,
        before: &DisplayArrangement,
        source: u32,
        replacing: Option<u32>,
    ) -> Result<()> {
        let current = DisplayArrangement::capture()?;
        let app_views = current.app_view_displays();
        let positions =
            before.primary_positions(&current, self.id, source, replacing, &app_views)?;
        configure_layout(self.id, &positions)
    }

    /// Releases the display and waits for Quartz to remove it from the desktop.
    pub fn release_and_wait(mut self, timeout: Duration) -> Result<()> {
        let deadline = Instant::now() + timeout;
        self.request_release(timeout)?;
        while active_display_ids()?.contains(&self.id) {
            if Instant::now() >= deadline {
                return Err(CaptureError::Timeout("releasing the virtual display"));
            }
            thread::sleep(Duration::from_millis(20));
        }
        Ok(())
    }

    /// Asks the owning thread to release the display while the caller continues.
    pub fn schedule_release(&self) {
        let _ = self.commands.send(Command::Release);
    }

    /// Releases the display on its owning thread without waiting for its reply on drop.
    pub fn release_in_background(mut self) {
        self.schedule_release();
        self.removed.take();
    }

    fn request_release(&mut self, timeout: Duration) -> Result<()> {
        if let Some(removed) = self.removed.take() {
            self.schedule_release();
            removed.recv_timeout(timeout).map_err(|error| match error {
                mpsc::RecvTimeoutError::Timeout => {
                    CaptureError::Timeout("releasing a virtual display")
                }
                mpsc::RecvTimeoutError::Disconnected => {
                    CaptureError::Platform("virtual display worker stopped".into())
                }
            })?;
        }
        Ok(())
    }
}

impl Drop for VirtualDisplay {
    fn drop(&mut self) {
        let _ = self.request_release(self.removal_timeout);
    }
}

/// Applies the mode of a new application display once more if macOS left it at one point.
/// Replacing it instead would again create a display right after a release.
fn recover_placeholder<T>(
    kind: Kind,
    requested: Mode,
    (display, actual): (T, Mode),
    apply: impl FnOnce(&T) -> Result<Mode>,
) -> (T, Mode) {
    if kind != Kind::AppView || !actual.is_placeholder() {
        return (display, actual);
    }
    let started = Instant::now();
    let applied = apply(&display);
    let elapsed_ms = started.elapsed().as_millis();
    match applied {
        Ok(actual) => {
            tracing::info!(%requested, %actual, elapsed_ms, "applied the application display mode again");
            (display, actual)
        }
        Err(error) => {
            tracing::warn!(%requested, %error, elapsed_ms, "could not apply the application display mode again");
            (display, actual)
        }
    }
}

fn create_mode<T>(
    kind: Kind,
    requested: Mode,
    limit: (u32, u32),
    creation: Creation,
    preferred: ProductIdentity,
    mut attempt: impl FnMut(
        (u32, u32),
        Mode,
        ProductIdentity,
    ) -> std::result::Result<(T, Mode), CreateError>,
) -> Result<(T, (u32, u32), Mode)> {
    let replacement = matches!(creation, Creation::Replacement(_));
    let mut identity = match creation {
        Creation::Replacement(identity) => identity,
        Creation::Initial | Creation::Adjust => preferred,
    };
    let mut exact_limit = replacement && !matches!(kind, Kind::AppView | Kind::Extended);
    let mut effective_limit = if exact_limit {
        requested.pixels
    } else if kind == Kind::Extended {
        limit
    } else {
        requested.creation_limit(limit)
    };
    let initial_limit = effective_limit;
    let result = attempt(effective_limit, requested, identity);
    let substituted = matches!(&result, Ok((_, actual)) if *actual != requested);
    let unavailable = matches!(&result, Err(CreateError::BoundsUnavailable(_)));
    let result = if !replacement && (substituted || kind.can_retry_identity() && unavailable) {
        // The saved display group can override the requested mode even with a different
        // settings table. Release the candidate before reusing its reserved serial.
        let placeholder = matches!(&result, Ok((_, actual)) if actual.is_placeholder());
        drop(result);
        if kind.can_retry_identity() {
            identity = identity.other();
            log_identity_retry(kind, requested, identity);
        } else {
            log_rebuild(requested);
        }
        if !kind.can_retry_identity() || placeholder && kind == Kind::Matched {
            exact_limit = true;
            effective_limit = requested.pixels;
        }
        attempt(effective_limit, requested, identity)
    } else {
        result
    };
    let starting_match = kind == Kind::Matched && matches!(creation, Creation::Initial);
    let (display, actual, effective_limit, mode) = match result {
        Ok((display, actual)) => (display, actual, effective_limit, requested),
        Err(CreateError::Native(error)) => return Err(error),
        Err(CreateError::BoundsUnavailable(error)) => {
            let Some(retry) = requested.narrower() else {
                return Err(error);
            };
            retry_narrower(requested, retry, |mode| {
                let retry_limit = if mode.hi_dpi != requested.hi_dpi {
                    if starting_match { initial_limit } else { limit }
                } else if kind == Kind::Extended {
                    limit
                } else if exact_limit {
                    mode.pixels
                } else {
                    mode.creation_limit(limit)
                };
                attempt(retry_limit, mode, identity)
                    .map(|(display, actual)| (display, actual, retry_limit, mode))
            })
            .map_err(|failure| {
                if starting_match {
                    return failure;
                }
                tracing::info!(%requested, reason = %error, fallback_error = %failure, "macOS virtual display activation retry failed");
                error
            })?
        }
    };
    if (starting_match || kind == Kind::AppView) && actual != mode && actual.is_placeholder() {
        return Err(CaptureError::Platform(format!(
            "activating a macOS window match or application display timed out with requested {requested}, effective {actual}"
        )));
    }
    if actual != mode {
        tracing::warn!(requested = %mode, %actual, "using the effective macOS virtual display mode");
    }
    Ok((display, effective_limit, mode))
}

fn retry_narrower<T>(
    requested: Mode,
    retry: Mode,
    mut attempt: impl FnMut(Mode) -> std::result::Result<T, CreateError>,
) -> Result<T> {
    // A 3840-pixel-wide 1x virtual display can stay offline. macOS can save it as
    // an independent output and reuse that configuration for any mode with the
    // same pixel dimensions, including HiDPI.
    tracing::info!(%requested, %retry, "macOS did not bring the virtual display online, trying a nearby size");
    let failure = match attempt(retry) {
        Ok(result) => return Ok(result),
        Err(CreateError::Native(error) | CreateError::BoundsUnavailable(error)) => error,
    };
    let Some(hidpi) = retry.hidpi_fallback() else {
        return Err(failure);
    };
    tracing::info!(%requested, retry = %hidpi, reason = %failure, "retrying macOS virtual display activation in HiDPI");
    attempt(hidpi).map_err(|error| match error {
        CreateError::Native(error) | CreateError::BoundsUnavailable(error) => error,
    })
}

fn log_rebuild(requested: Mode) {
    tracing::info!(%requested, "rebuilding macOS virtual display with the requested pixel limit");
}

fn log_identity_retry(kind: Kind, requested: Mode, identity: ProductIdentity) {
    let product_id = kind.product_id(identity);
    tracing::info!(%requested, product_id, "retrying macOS virtual display mode with the other product identity");
}

fn read_mode(id: u32, requested: Mode) -> Option<Mode> {
    let mut actual = Mode::from_bounds(CGDisplayBounds(id), requested.hi_dpi)
        .filter(|_| active_display_ids().is_ok_and(|ids| ids.contains(&id)))?;
    if requested.refresh_hz.is_some() {
        let hz = macos_display_refresh_hz(id);
        actual.refresh_hz = Some(if hz > 0.0 { hz.round() as u32 } else { 60 });
    }
    Some(actual)
}

/// How long a new display has to stay at a mode it was not given before that counts as final.
fn creation_settle(kind: Kind, actual: Mode, try_other_identity_early: bool) -> Option<Duration> {
    if actual.is_placeholder() {
        (kind == Kind::AppView).then_some(PLACEHOLDER_SETTLE)
    } else {
        // A stable, active mode can be a restored display setting. The alternate
        // candidate still gets its full activation window.
        try_other_identity_early.then_some(SUBSTITUTE_SETTLE)
    }
}

fn wait_for_mode(
    id: u32,
    requested: Mode,
    timeout: Duration,
    settle: impl Fn(Mode) -> Option<Duration>,
) -> Result<Mode> {
    observe_mode(id, requested, timeout, settle, || read_mode(id, requested))
}

/// Waits until `read` reports the requested mode. Ends early with another mode that lasts for the
/// time `settle` gives it, if any.
fn observe_mode(
    id: u32,
    requested: Mode,
    timeout: Duration,
    settle: impl Fn(Mode) -> Option<Duration>,
    mut read: impl FnMut() -> Option<Mode>,
) -> Result<Mode> {
    let deadline = Instant::now() + timeout;
    let mut substituted = None;
    loop {
        let actual = read();
        if actual == Some(requested) {
            return Ok(requested);
        }
        let now = Instant::now();
        substituted = match (actual, substituted) {
            (Some(actual), Some((prior, since))) if actual == prior => Some((prior, since)),
            (actual, _) => actual.map(|actual| (actual, now)),
        };
        if let Some((actual, since)) = substituted
            && settle(actual).is_some_and(|settle| now - since >= settle)
        {
            tracing::info!(
                display_id = id, %requested, %actual,
                "macOS application display settled on a substituted mode"
            );
            return Ok(actual);
        }
        if now >= deadline {
            if let Some(actual) = actual {
                tracing::warn!(display_id = id, %requested, %actual, "macOS virtual display mode activation timed out");
                return Ok(actual);
            }
            return Err(CaptureError::Platform(format!(
                "activating macOS virtual display {id} timed out with requested {requested}, effective bounds unavailable"
            )));
        }
        thread::sleep(Duration::from_millis(20));
    }
}

pub(super) fn active_bounds(id: u32) -> Option<Rect> {
    let rect = CGDisplayBounds(id);
    (rect.size.width > 0.0 && rect.size.height > 0.0).then_some(Rect {
        x: rect.origin.x.round() as i32,
        y: rect.origin.y.round() as i32,
        width: rect.size.width.round() as u32,
        height: rect.size.height.round() as u32,
    })
}

pub(crate) fn physical_bounds() -> Result<Vec<(u32, Rect)>> {
    let mut displays: Vec<_> = active_display_ids()?
        .into_iter()
        .filter(|&id| native_kind(id).is_none())
        .filter_map(|id| Some((id, active_bounds(id)?)))
        .collect();
    let primary = CGMainDisplayID();
    displays.sort_by_key(|&(id, _)| id != primary);
    Ok(displays)
}

/// Reads the preferred physical display, excluding displays created by this app.
pub fn macos_physical_display() -> Result<(u32, DisplayInfo)> {
    let displays = physical_bounds()?;
    let (id, _) = displays
        .iter()
        .find(|&&(id, _)| CGDisplayIsBuiltin(id))
        .or_else(|| displays.first())
        .copied()
        .ok_or(CaptureError::Unsupported)?;
    Ok((id, display_info(id)?))
}

/// Reads the same physical display after a mode or rotation change.
pub fn macos_physical_display_by_id(id: u32) -> Result<DisplayInfo> {
    if native_kind(id).is_some() {
        return Err(CaptureError::DisplayNotFound(id.to_string()));
    }
    display_info(id)
}

/// Refresh rate of the current Quartz mode, or zero if it is unavailable.
pub fn macos_display_refresh_hz(id: u32) -> f64 {
    CGDisplayCopyDisplayMode(id).map_or(0.0, |mode| CGDisplayMode::refresh_rate(Some(&mode)))
}

/// Extended monitor whose mode and position can be updated independently of the primary.
pub struct ExtendedDisplay {
    display: VirtualDisplay,
}

impl ExtendedDisplay {
    /// Creates an extended monitor and keeps the original primary and other screen origins.
    pub fn create(
        scope: VirtualDisplayScope,
        size: (u32, u32),
        limit: (u32, u32),
        hi_dpi: bool,
        side: crate::DisplaySide,
        refresh_hz: u32,
    ) -> Result<Self> {
        let mut mode = Mode::requested(size, limit, hi_dpi)?;
        mode.refresh_hz = Some(refresh_hz);
        let before = DisplayArrangement::capture()?;
        let display = VirtualDisplay::spawn(scope, Kind::Extended, mode, limit, Creation::Initial)?;
        if let Err(error) = before.position_extension(display.id(), side) {
            drop(display);
            if let Err(restore) = before.restore_app_view_layout() {
                tracing::warn!(%restore, "could not restore the original display arrangement");
            }
            return Err(error);
        }
        Ok(Self { display })
    }

    /// Resizes in place within the descriptor limit, recreating for a different HiDPI mode or limit.
    pub fn configure(
        &mut self,
        size: (u32, u32),
        limit: (u32, u32),
        hi_dpi: bool,
        side: crate::DisplaySide,
        refresh_hz: u32,
    ) -> Result<DisplayInfo> {
        let before = DisplayArrangement::capture()?;
        let old_mode = self.display.requested;
        let mut requested = Mode::requested(size, limit, hi_dpi)?;
        requested.refresh_hz = Some(refresh_hz);
        if requested.hi_dpi != old_mode.hi_dpi || !requested.fits(self.display.limit) {
            let replacement =
                Self::create(self.display.scope, size, limit, hi_dpi, side, refresh_hz)?;
            let previous = std::mem::replace(self, replacement);
            drop(previous);
            DisplayArrangement::capture()?.position_extension(self.display.id(), side)?;
        } else {
            let resized = self.display.resize_in_place(requested)?;
            if !resized {
                return Err(CaptureError::Platform(
                    "macOS did not apply the requested display mode".into(),
                ));
            }
            if let Err(error) = before.position_extension(self.display.id(), side) {
                let _ = self.display.resize_in_place(old_mode);
                if let Err(restore) = before.restore_app_view_layout() {
                    tracing::warn!(%restore, "could not restore the previous display arrangement");
                }
                return Err(error);
            }
        }
        self.info()
    }

    /// Capture geometry in the extended desktop.
    pub fn info(&self) -> Result<DisplayInfo> {
        self.display.info()
    }

    /// Refresh rate Quartz applied to the extended display, defaulting to 60 when unknown.
    pub fn refresh_hz(&self) -> u32 {
        let hz = macos_display_refresh_hz(self.display.id());
        if hz.is_finite() && hz > 0.0 {
            hz.round().clamp(1.0, 144.0) as u32
        } else {
            60
        }
    }
}

/// Active Quartz display origins saved before changing the primary display.
#[derive(Debug)]
pub struct DisplayArrangement {
    displays: Vec<(u32, Rect)>,
}

type DisplayOrigin = (u32, i32, i32);

impl DisplayArrangement {
    /// Records the current layout, with the primary display first.
    pub fn capture() -> Result<Self> {
        let primary = CGMainDisplayID();
        let mut displays: Vec<_> = active_display_ids()?
            .into_iter()
            .filter_map(|id| Some((id, active_bounds(id)?)))
            .collect();
        displays.sort_by_key(|&(id, _)| id != primary);
        if displays.first().is_none_or(|&(id, _)| id != primary) {
            return Err(CaptureError::Platform(
                "macOS primary display unavailable".into(),
            ));
        }
        Ok(Self { displays })
    }

    /// Lists the displays and their saved frames in Quartz points.
    pub fn displays(&self) -> &[(u32, Rect)] {
        &self.displays
    }

    /// Finds a saved screen opened from the normal physical display inventory.
    pub fn physical_display(&self, capture_id: &str) -> Option<(u32, Rect)> {
        self.displays.iter().copied().find(|&(id, _)| {
            native_kind(id).is_none() && display_info(id).is_ok_and(|info| info.id == capture_id)
        })
    }

    fn position_extension(&self, display: u32, side: crate::DisplaySide) -> Result<()> {
        let (primary, bounds) = self.displays[0];
        let current = Self::capture()?;
        let size = current
            .bounds(display)
            .ok_or_else(|| CaptureError::DisplayNotFound(display.to_string()))?;
        let original = self
            .displays
            .iter()
            .filter(|&&(id, _)| id != display && current.bounds(id).is_some());
        let origin = side.origin(
            bounds,
            original.clone().map(|&(_, rect)| rect),
            (size.width, size.height),
        );
        let mut positions = original
            .filter(|&&(id, old)| {
                current
                    .bounds(id)
                    .is_some_and(|now| (now.x, now.y) != (old.x, old.y))
            })
            .map(|&(id, rect)| (id, rect.x, rect.y))
            .collect::<Vec<_>>();
        positions.insert(0, (display, origin.x, origin.y));
        configure_layout(primary, &positions)
    }

    fn bounds(&self, display: u32) -> Option<Rect> {
        self.displays
            .iter()
            .find_map(|&(id, rect)| (id == display).then_some(rect))
    }

    fn primary_positions(
        &self,
        current: &Self,
        primary: u32,
        source: u32,
        replacing: Option<u32>,
        app_views: &[u32],
    ) -> Result<Vec<DisplayOrigin>> {
        let target = current
            .bounds(primary)
            .ok_or_else(|| CaptureError::DisplayNotFound(primary.to_string()))?;
        let displays: Vec<_> = current
            .displays
            .iter()
            .copied()
            .filter(|&(id, _)| id != primary && Some(id) != replacing && !app_views.contains(&id))
            // Adding a virtual display can already have shifted the other displays.
            .map(|(id, rect)| (id, self.bounds(id).unwrap_or(rect)))
            .collect();
        let anchor = displays
            .iter()
            .find_map(|&(id, rect)| (id == source).then_some(rect))
            .ok_or_else(|| CaptureError::DisplayNotFound(source.to_string()))?;
        let left = displays
            .iter()
            .fold(anchor.x, |left, (_, rect)| left.min(rect.x));
        let x = i64::from(left) - i64::from(target.width);
        let y = i64::from(anchor.y);
        let mut positions = vec![(primary, 0, 0)];
        for (id, rect) in displays {
            positions.push(display_origin(
                id,
                i64::from(rect.x) - x,
                i64::from(rect.y) - y,
            )?);
        }
        if let Some(id) = replacing
            && let Some(rect) = current.bounds(id)
        {
            // The replacement stays adjacent to the saved displays after the old one is released.
            positions.push(display_origin(id, -i64::from(rect.width), 0)?);
        }
        Ok(positions)
    }

    /// Restores the primary display and moves the matched displays aside for window restoration.
    /// If the old primary is gone, the first survivor becomes primary.
    pub fn restore(&self, temporary: &[u32]) -> Result<()> {
        let current = Self::capture()?;
        let positions =
            self.restored_positions(&current, temporary, &current.app_view_displays())?;
        configure_layout(positions[0].0, &positions)
    }

    fn restored_positions(
        &self,
        current: &Self,
        temporary: &[u32],
        app_views: &[u32],
    ) -> Result<Vec<DisplayOrigin>> {
        let (primary, origin) = self
            .displays
            .iter()
            .filter(|(id, _)| !app_views.contains(id) && !temporary.contains(id))
            .find_map(|&(id, _)| Some((id, current.bounds(id)?)))
            .ok_or_else(|| {
                CaptureError::Platform("no original desktop display remains active".into())
            })?;
        let leftmost = current
            .displays
            .iter()
            .filter(|(id, _)| !temporary.contains(id) && !app_views.contains(id))
            .map(|&(_, rect)| rect)
            .min_by_key(|rect| rect.x)
            .unwrap_or(origin);
        let mut positions = vec![(primary, 0, 0)];
        let mut x = i64::from(leftmost.x) - i64::from(origin.x);
        let y = i64::from(leftmost.y) - i64::from(origin.y);
        for &id in temporary {
            if let Some(rect) = current.bounds(id) {
                x -= i64::from(rect.width);
                positions.push(display_origin(id, x, y)?);
            }
        }
        Ok(positions)
    }

    fn app_view_displays(&self) -> Vec<u32> {
        self.displays
            .iter()
            .filter_map(|&(id, _)| is_app_view_display(id).then_some(id))
            .collect()
    }

    fn finish_app_view_creation(&self, created: Result<VirtualDisplay>) -> Result<VirtualDisplay> {
        let result = created.and_then(|display| {
            self.position_new_app_view(display.id())?;
            Ok(display)
        });
        if result.is_err()
            && let Err(error) = self.restore_app_view_layout()
        {
            tracing::warn!(%error, "could not restore the layout after application display creation failed");
        }
        result
    }

    fn position_new_app_view(&self, display_id: u32) -> Result<()> {
        let current = Self::capture().map_err(|error| {
            CaptureError::Platform(format!(
                "reading the desktop after creating application display {display_id}: {error}"
            ))
        })?;
        let primary_before = self.displays[0].0;
        let primary_after = current.displays[0].0;
        tracing::debug!(
            display_id,
            primary_before,
            primary_after,
            displays_before_points = ?self.displays,
            displays_after_points = ?current.displays,
            "application display layout before and after creation"
        );
        let mut app_views = current.app_view_displays();
        if !app_views.contains(&display_id) {
            app_views.push(display_id);
        }
        let positions = current.app_view_positions(self, &app_views, true)?;
        if !positions.is_empty() {
            configure_layout(primary_before, &positions)?;
        }
        if primary_after != primary_before {
            tracing::info!(
                display_id,
                previous_primary = primary_after,
                restored_primary = primary_before,
                ?positions,
                "restored primary display after creating application display"
            );
        }
        Ok(())
    }

    /// Keeps application displays outside the live desktop while preserving their placement.
    pub fn position_app_views() -> Result<()> {
        let current = Self::capture()?;
        let positions =
            current.app_view_positions(&current, &current.app_view_displays(), false)?;
        if positions.is_empty() {
            return Ok(());
        }
        configure_layout(current.displays[0].0, &positions)?;
        tracing::debug!(?positions, "positioned application displays");
        Ok(())
    }

    /// Restores the primary display and surviving origins after removing application displays.
    pub fn restore_app_view_layout(&self) -> Result<()> {
        let current = Self::capture()?;
        let positions = current.app_view_positions(self, &current.app_view_displays(), false)?;
        if positions.is_empty() {
            return Ok(());
        }
        configure_layout(self.displays[0].0, &positions)
    }

    fn app_view_positions(
        &self,
        before: &Self,
        app_views: &[u32],
        keep_new_left: bool,
    ) -> Result<Vec<DisplayOrigin>> {
        let primary = before.displays[0].0;
        let restore_primary = self.displays[0].0 != primary;
        let mut positions = Vec::new();
        if restore_primary {
            if self.bounds(primary).is_none() {
                return Err(CaptureError::Platform(format!(
                    "restoring macOS primary display {primary}: display no longer active"
                )));
            }
            positions.push((primary, 0, 0));
        }

        let mut edge = None;
        let mut left = i64::MAX;
        for &(id, live) in &self.displays {
            if app_views.contains(&id) {
                continue;
            }
            // Creating an application display can displace existing desktop displays.
            let saved = before.bounds(id).unwrap_or(live);
            if id != primary && (restore_primary || (saved.x, saved.y) != (live.x, live.y)) {
                positions.push((id, saved.x, saved.y));
            }
            let right = i64::from(saved.x) + i64::from(live.width);
            left = left.min(i64::from(saved.x));
            if edge.is_none_or(|(x, _)| right >= x) {
                edge = Some((right, saved.y));
            }
        }
        let Some((mut x, y)) = edge else {
            return Ok(positions);
        };
        let y = i64::from(y);

        // WindowServer can attach an application stage immediately to the left of the
        // desktop. Keep that placement when the desktop did not move, and keep
        // an existing left stage there when another stage opens or matching ends.
        let left_stage = app_views
            .iter()
            .find_map(|&id| {
                let saved = before.bounds(id)?;
                (i64::from(saved.x) + i64::from(saved.width) <= left).then_some((id, saved))
            })
            .or_else(|| {
                if keep_new_left
                    && positions.is_empty()
                    && let [id] = app_views
                {
                    let live = self.bounds(*id)?;
                    return (i64::from(live.x) + i64::from(live.width) == left)
                        .then_some((*id, live));
                }
                None
            });
        // Keep existing stages in their previous order even if the new display was listed first.
        let mut app_views = app_views.to_vec();
        app_views.sort_by_key(|id| {
            before
                .displays
                .iter()
                .position(|(saved, _)| saved == id)
                .unwrap_or(usize::MAX)
        });
        for id in app_views {
            if let Some(rect) = self.bounds(id) {
                if let Some((left_id, saved)) = left_stage
                    && id == left_id
                {
                    let stage_x = i64::from(saved.x).min(left - i64::from(rect.width));
                    if restore_primary || (i64::from(rect.x), rect.y) != (stage_x, saved.y) {
                        positions.push(display_origin(id, stage_x, i64::from(saved.y))?);
                    }
                    continue;
                }
                if restore_primary || (i64::from(rect.x), i64::from(rect.y)) != (x, y) {
                    positions.push(display_origin(id, x, y)?);
                }
                x += i64::from(rect.width);
            }
        }
        Ok(positions)
    }
}

fn display_origin(id: u32, x: i64, y: i64) -> Result<DisplayOrigin> {
    let (Ok(x), Ok(y)) = (i32::try_from(x), i32::try_from(y)) else {
        return Err(CaptureError::Platform(
            "macOS display origin out of range".into(),
        ));
    };
    Ok((id, x, y))
}

fn configure_layout(primary: u32, positions: &[DisplayOrigin]) -> Result<()> {
    let before = tracing::enabled!(tracing::Level::DEBUG).then(DisplayArrangement::capture);
    let result = apply_layout(primary, positions);
    if let Some(before) = before {
        let after = DisplayArrangement::capture();
        tracing::debug!(
            ?before,
            ?after,
            "macOS display layout before and after arrangement"
        );
    }
    if let Err(error) = &result {
        let actual_primary = CGMainDisplayID();
        let actual = actual_origins(positions);
        tracing::warn!(expected_primary = primary, actual_primary, expected_origins = ?positions,
            actual_origins = ?actual, %error, "macOS display arrangement failed");
    }
    result
}

fn actual_origins(positions: &[DisplayOrigin]) -> Vec<(u32, Option<Rect>)> {
    positions
        .iter()
        .map(|&(id, _, _)| (id, active_bounds(id).filter(|_| CGDisplayIsActive(id))))
        .collect()
}

fn layout_timeout(
    primary: u32,
    positions: &[DisplayOrigin],
    actual_primary: u32,
    actual: &[(u32, Option<Rect>)],
) -> CaptureError {
    let stage = if actual_primary != primary {
        "primary display"
    } else {
        "display origins"
    };
    CaptureError::Platform(format!(
        "verifying macOS {stage}: expected primary {primary} and origins {positions:?}, found primary {actual_primary} and bounds {actual:?}"
    ))
}

fn apply_layout(primary: u32, positions: &[DisplayOrigin]) -> Result<()> {
    let mut config = std::ptr::null_mut();
    let check = |stage, error: CGError| {
        if error.0 == 0 {
            Ok(())
        } else {
            Err(CaptureError::Platform(format!(
                "{stage} macOS display configuration: {error:?}"
            )))
        }
    };
    // SAFETY: Begin initializes the configuration. Complete and cancel each consume it.
    unsafe {
        check("beginning", CGBeginDisplayConfiguration(&mut config))?;
        for &(id, x, y) in positions {
            // Setting a mirrored follower's origin directly removes it from the mirror set.
            if CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay {
                continue;
            }
            let error = CGConfigureDisplayOrigin(config, id, x, y);
            if error.0 != 0 {
                let _ = CGCancelDisplayConfiguration(config);
                return Err(CaptureError::Platform(format!(
                    "setting macOS display {id} origin to ({x}, {y}): {error:?}"
                )));
            }
        }
        check(
            "committing",
            CGCompleteDisplayConfiguration(config, CGConfigureOption::ForAppOnly),
        )?;
    }
    let deadline = Instant::now() + READY_TIMEOUT;
    loop {
        let actual_primary = CGMainDisplayID();
        if actual_primary == primary
            && positions.iter().all(|&(id, x, y)| {
                CGDisplayIsActive(id)
                    && active_bounds(id).is_some_and(|bounds| (bounds.x, bounds.y) == (x, y))
            })
        {
            return Ok(());
        }
        if Instant::now() >= deadline {
            return Err(layout_timeout(
                primary,
                positions,
                actual_primary,
                &actual_origins(positions),
            ));
        }
        thread::sleep(Duration::from_millis(20));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    fn create_ordinary_mode<T>(
        requested: Mode,
        limit: (u32, u32),
        retry_substituted: bool,
        mut attempt: impl FnMut((u32, u32), Mode) -> std::result::Result<(T, Mode), CreateError>,
    ) -> Result<(T, (u32, u32), Mode)> {
        let creation = if retry_substituted {
            Creation::Initial
        } else {
            Creation::Replacement(ProductIdentity::Original)
        };
        create_mode(
            Kind::Remote,
            requested,
            limit,
            creation,
            ProductIdentity::Original,
            |limit, mode, _| attempt(limit, mode),
        )
    }

    fn create_initial_match<T>(
        requested: Mode,
        limit: (u32, u32),
        mut attempt: impl FnMut((u32, u32), Mode) -> std::result::Result<(T, Mode), CreateError>,
    ) -> Result<(T, (u32, u32), Mode)> {
        create_mode(
            Kind::Matched,
            requested,
            limit,
            Creation::Initial,
            ProductIdentity::Original,
            |limit, mode, _| attempt(limit, mode),
        )
    }

    fn bounds(width: f64, height: f64) -> CGRect {
        CGRect::new(CGPoint::default(), CGSize::new(width, height))
    }

    fn screen(x: i32, y: i32, width: u32, height: u32) -> Rect {
        Rect {
            x,
            y,
            width,
            height,
        }
    }

    #[test]
    fn arrangement_timeout_reports_expected_and_observed_primary_and_origins() {
        let expected = [(4, 0, 0), (1, 960, 0)];
        let actual = [(4, Some(screen(800, -24, 960, 540))), (1, None)];
        for (primary, stage) in [(1, "primary display"), (4, "display origins")] {
            let detail = layout_timeout(4, &expected, primary, &actual).to_string();
            assert!(detail.contains(&format!("verifying macOS {stage}")));
            assert!(detail.contains(&format!("expected primary 4 and origins {expected:?}")));
            assert!(detail.contains(&format!("found primary {primary} and bounds {actual:?}")));
        }
    }

    fn apply_positions(current: &mut DisplayArrangement, positions: &[DisplayOrigin]) {
        assert_eq!(positions.len(), current.displays.len());
        assert_eq!((positions[0].1, positions[0].2), (0, 0));
        current.displays = positions
            .iter()
            .map(|&(id, x, y)| {
                (
                    id,
                    Rect {
                        x,
                        y,
                        ..current.bounds(id).unwrap()
                    },
                )
            })
            .collect();
        for (index, &(id, a)) in current.displays.iter().enumerate() {
            for &(other, b) in &current.displays[index + 1..] {
                assert_ne!(id, other);
                assert!(
                    i64::from(a.x) + i64::from(a.width) <= i64::from(b.x)
                        || i64::from(b.x) + i64::from(b.width) <= i64::from(a.x)
                        || i64::from(a.y) + i64::from(a.height) <= i64::from(b.y)
                        || i64::from(b.y) + i64::from(b.height) <= i64::from(a.y)
                );
            }
        }
    }

    fn apply_scoped_positions(
        current: &mut DisplayArrangement,
        primary: u32,
        changes: &[DisplayOrigin],
    ) {
        let anchor = current.bounds(primary).unwrap();
        for (id, rect) in &mut current.displays {
            let (_, x, y) = changes
                .iter()
                .copied()
                .find(|(changed, _, _)| changed == id)
                .unwrap_or((*id, rect.x - anchor.x, rect.y - anchor.y));
            (rect.x, rect.y) = (x, y);
        }
        current.displays.sort_by_key(|&(id, _)| id != primary);
    }

    #[test]
    fn makes_virtual_display_primary_and_restores_the_original_layout() {
        let built_in = screen(0, 0, 1728, 1117);
        let external = screen(1728, 0, 1920, 1080);
        let virtual_display = screen(1728, 0, 1904, 940);
        let original = DisplayArrangement {
            displays: vec![(1, built_in), (2, external)],
        };
        let mut current = DisplayArrangement {
            displays: vec![
                (1, built_in),
                (3, virtual_display),
                (
                    2,
                    Rect {
                        x: 3632,
                        ..external
                    },
                ),
            ],
        };

        let matched = original
            .primary_positions(&current, 3, 1, None, &[])
            .unwrap();
        assert_eq!(matched, [(3, 0, 0), (1, 1904, 0), (2, 3632, 0)]);
        apply_positions(&mut current, &matched);

        let restored = original.restored_positions(&current, &[3], &[]).unwrap();
        assert_eq!(restored, [(1, 0, 0), (3, -1904, 0)]);
        apply_scoped_positions(&mut current, 1, &restored);
        current.displays.retain(|&(id, _)| id != 3);
        assert_eq!(current.displays(), original.displays());
    }

    #[test]
    fn replacement_aligns_with_the_viewed_screen_and_moves_the_old_primary_aside() {
        let old = screen(0, 0, 1904, 940);
        let built_in = screen(1904, 120, 1728, 1117);
        let external = screen(3632, 0, 1920, 1080);
        let replacement = screen(3632, 120, 960, 540);
        let before = DisplayArrangement {
            displays: vec![(3, old), (1, built_in), (2, external)],
        };
        let mut current = DisplayArrangement {
            displays: vec![
                (3, old),
                (1, built_in),
                (4, replacement),
                (
                    2,
                    Rect {
                        x: 4592,
                        ..external
                    },
                ),
            ],
        };

        let positions = before
            .primary_positions(&current, 4, 2, Some(3), &[])
            .unwrap();
        assert_eq!(
            positions,
            [(4, 0, 0), (1, 960, 120), (2, 2688, 0), (3, -1904, 0)]
        );
        apply_positions(&mut current, &positions);
    }

    #[test]
    fn application_display_that_starts_primary_is_placed_beside_the_original_primary() {
        let before = DisplayArrangement {
            displays: vec![(1, screen(0, 0, 1536, 960))],
        };
        let mut current = DisplayArrangement {
            displays: vec![(2, screen(0, 0, 960, 540)), (1, screen(960, 0, 1536, 960))],
        };
        let positions = current.app_view_positions(&before, &[2], false).unwrap();
        assert_eq!(positions, [(1, 0, 0), (2, 1536, 0)]);
        apply_positions(&mut current, &positions);
        assert_eq!(
            current.displays(),
            [(1, screen(0, 0, 1536, 960)), (2, screen(1536, 0, 960, 540))]
        );
        assert!(
            current
                .app_view_positions(&current, &[2], false)
                .unwrap()
                .is_empty()
        );
    }

    #[test]
    fn removing_the_last_app_stage_restores_the_matched_primary_and_desktop_origins() {
        let desktop = screen(1920, 0, 1536, 960);
        let matched = screen(0, 0, 1920, 940);
        let before = DisplayArrangement {
            displays: vec![(2, matched), (1, desktop), (3, screen(3456, 0, 1280, 800))],
        };
        let mut current = DisplayArrangement {
            displays: vec![
                (1, screen(0, 0, 1536, 960)),
                (2, screen(1536, 0, 1920, 940)),
            ],
        };
        let positions = current.app_view_positions(&before, &[], false).unwrap();
        assert_eq!(positions, [(2, 0, 0), (1, 1920, 0)]);
        apply_scoped_positions(&mut current, 2, &positions);
        assert_eq!(current.displays(), [(2, matched), (1, desktop)]);
    }

    #[test]
    fn a_new_left_stage_keeps_its_origin_when_no_desktop_display_moved() {
        let before = DisplayArrangement {
            displays: vec![
                (1, screen(0, 0, 1728, 1117)),
                (2, screen(1728, 0, 1920, 1080)),
            ],
        };
        let current = DisplayArrangement {
            displays: vec![
                (1, before.displays[0].1),
                (2, before.displays[1].1),
                (3, screen(-1280, 0, 1280, 800)),
            ],
        };
        assert!(
            current
                .app_view_positions(&before, &[3], true)
                .unwrap()
                .is_empty()
        );
    }

    #[test]
    fn an_existing_left_stage_keeps_its_origin_when_a_second_stage_opens() {
        let stable = screen(0, 0, 1920, 940);
        let desktop = screen(1920, 0, 1536, 960);
        let first = screen(-1280, 0, 1280, 800);
        let matching = DisplayArrangement {
            displays: vec![(1, stable), (2, desktop)],
        };
        let mut current = DisplayArrangement {
            displays: vec![(1, stable), (2, desktop), (3, first)],
        };
        assert!(
            current
                .app_view_positions(&matching, &[3], true)
                .unwrap()
                .is_empty()
        );
        let before = DisplayArrangement {
            displays: current.displays.clone(),
        };
        current.displays.push((4, screen(2000, 960, 1280, 800)));
        let positions = current.app_view_positions(&before, &[3, 4], true).unwrap();
        assert_eq!(positions, [(4, 3456, 0)]);
        apply_scoped_positions(&mut current, 1, &positions);
        assert!(
            current
                .app_view_positions(&current, &[3, 4], false)
                .unwrap()
                .is_empty()
        );
        assert_eq!(current.bounds(3), Some(first));
    }

    #[test]
    fn application_display_creation_restores_displaced_desktop_origins_and_keeps_app_order() {
        let built_in = screen(0, 0, 1200, 800);
        let external = screen(1200, 60, 1280, 720);
        let app = screen(2480, 60, 640, 480);
        let before = DisplayArrangement {
            displays: vec![(1, built_in), (2, external), (3, app)],
        };
        for new_primary in [true, false] {
            let mut current = DisplayArrangement {
                displays: vec![
                    (1, screen(if new_primary { 960 } else { 0 }, 0, 1200, 800)),
                    (2, screen(2160, 60, 1280, 720)),
                    (3, screen(3440, 60, 640, 480)),
                    (4, screen(if new_primary { 0 } else { 1200 }, 0, 960, 540)),
                ],
            };
            if new_primary {
                current.displays.rotate_right(1);
            }

            let positions = current.app_view_positions(&before, &[4, 3], false).unwrap();
            let expected = [(1, 0, 0), (2, 1200, 60), (3, 2480, 60), (4, 3120, 60)];
            assert_eq!(
                positions,
                if new_primary {
                    &expected[..]
                } else {
                    &expected[1..]
                }
            );
            apply_scoped_positions(&mut current, 1, &positions);
            assert_eq!(current.displays()[0].0, 1);
            assert_eq!(current.bounds(1), Some(built_in));
            assert_eq!(current.bounds(2), Some(external));
            assert_eq!(current.bounds(3), Some(app));
            assert_eq!(current.bounds(4), Some(screen(3120, 60, 960, 540)));
        }
    }

    #[test]
    fn match_and_app_view_own_separate_display_origins_in_all_open_and_close_orders() {
        const MAIN: u32 = 1;
        const OTHER: u32 = 2;
        const MATCH: u32 = 3;
        const APP: u32 = 4;

        for app_first in [false, true] {
            for app_ends_first in [false, true] {
                let mut current = DisplayArrangement {
                    displays: vec![
                        (MAIN, screen(0, 0, 1200, 800)),
                        (OTHER, screen(1200, 60, 1280, 720)),
                    ],
                };
                let open_app = |current: &mut DisplayArrangement| {
                    let before = DisplayArrangement {
                        displays: current.displays.clone(),
                    };
                    for (_, rect) in &mut current.displays {
                        rect.x += 640;
                    }
                    current.displays.insert(0, (APP, screen(0, 0, 640, 480)));
                    let positions = current.app_view_positions(&before, &[APP], false).unwrap();
                    assert_eq!(positions[0], (before.displays[0].0, 0, 0));
                    apply_positions(current, &positions);
                };
                if app_first {
                    open_app(&mut current);
                }
                let before = DisplayArrangement {
                    displays: current.displays.clone(),
                };
                current.displays.push((MATCH, screen(-960, 0, 960, 540)));
                let matching = before
                    .primary_positions(&current, MATCH, MAIN, None, &[APP])
                    .unwrap();
                assert!(matching.iter().all(|pos| pos.0 != APP));
                apply_scoped_positions(&mut current, MATCH, &matching);
                if !app_first {
                    open_app(&mut current);
                }

                // A desktop display moves during the match, independently of either feature.
                current
                    .displays
                    .iter_mut()
                    .find(|(id, _)| *id == OTHER)
                    .unwrap()
                    .1
                    .y = 170;
                if app_ends_first {
                    let matched = current.bounds(MATCH);
                    current.displays.retain(|(id, _)| *id != APP);
                    assert_eq!(current.displays[0].0, MATCH);
                    assert_eq!(current.bounds(MATCH), matched);
                }
                let restored = before
                    .restored_positions(&current, &[MATCH], &[APP])
                    .unwrap();
                assert_eq!(restored, [(MAIN, 0, 0), (MATCH, -960, 0)]);
                apply_scoped_positions(&mut current, MAIN, &restored);
                current.displays.retain(|(id, _)| *id != MATCH);
                assert_eq!(current.bounds(OTHER), Some(screen(1200, 170, 1280, 720)));
                if !app_ends_first {
                    let app_positions =
                        current.app_view_positions(&current, &[APP], false).unwrap();
                    assert!(app_positions.iter().all(|pos| pos.0 == APP));
                    apply_scoped_positions(&mut current, MAIN, &app_positions);
                    assert_eq!(current.bounds(APP), Some(screen(2480, 170, 640, 480)));
                    assert!(
                        current
                            .app_view_positions(&current, &[APP], false)
                            .unwrap()
                            .is_empty()
                    );
                    current.displays.retain(|(id, _)| *id != APP);
                }
                assert_eq!(
                    current.displays(),
                    [
                        (MAIN, screen(0, 0, 1200, 800)),
                        (OTHER, screen(1200, 170, 1280, 720))
                    ]
                );
            }
        }
    }

    #[test]
    fn descriptor_density_depends_on_the_scale_and_pixel_limit() {
        let limit = (3840, 2160);
        let one_x = Mode::requested((1920, 1080), limit, false).unwrap();
        let hidpi = Mode::requested((1920, 1080), limit, true).unwrap();
        let normal = physical_size(one_x.creation_limit(limit), one_x);
        let retina = physical_size(hidpi.creation_limit(limit), hidpi);
        for (size, width, height) in [(normal, 677.3333333333334, 381.0), (retina, 254.0, 142.875)]
        {
            assert!((size.width - width).abs() < 1e-9);
            assert!((size.height - height).abs() < 1e-9);
        }
    }

    #[test]
    fn default_application_display_mode_leaves_room_for_in_place_resizing() {
        let limit = (2560, 1440);
        let initial = Mode::requested((1920, 1080), limit, false).unwrap();
        let descriptor_limit = initial.creation_limit(limit);
        assert_eq!(descriptor_limit, limit);
        for size in [(1456, 940), (2560, 1300), (1920, 1080)] {
            assert!(Mode::requested(size, descriptor_limit, false).is_ok());
        }
    }

    #[test]
    fn one_times_creation_caps_each_axis_and_rounds_the_expansion_down_to_even() {
        for (size, limit, expected) in [
            ((1920, 1080), (3840, 2160), (2560, 1440)),
            ((1456, 940), (3840, 2160), (1940, 1252)),
            ((1920, 1080), (2501, 1080), (2501, 1080)),
            ((1, u32::MAX), (2, u32::MAX), (1, u32::MAX)),
        ] {
            let requested = Mode::requested(size, limit, false).unwrap();
            let (attempt_limit, effective_limit, applied) =
                create_ordinary_mode(requested, limit, true, |limit, mode| Ok((limit, mode)))
                    .unwrap();
            assert_eq!(attempt_limit, expected);
            assert_eq!(effective_limit, expected);
            assert_eq!(applied, requested);
        }
    }

    #[test]
    fn matching_bounds_keep_the_initial_display_and_limit() {
        let limit = (3840, 2160);
        let requested = Mode::requested((1920, 1080), limit, true).unwrap();
        let actual = Mode::from_bounds(bounds(960.0, 540.0), true).unwrap();
        let (display, effective_limit, applied) =
            create_ordinary_mode(requested, limit, true, |pixel_limit, mode| {
                assert_eq!(pixel_limit, limit);
                assert_eq!(mode, requested);
                Ok(("original", actual))
            })
            .unwrap();
        assert_eq!(display, "original");
        assert_eq!(effective_limit, limit);
        assert_eq!(applied, requested);
    }

    #[test]
    fn a_saved_mode_rebuilds_once_with_the_same_size_and_an_alternate_product() {
        let limit = (1536, 1000);
        let requested = Mode::requested((1280, 800), limit, false).unwrap();
        let substitute = Mode::from_bounds(bounds(800.0, 600.0), false).unwrap();
        for kind in [Kind::AppView, Kind::Matched] {
            for creation in [Creation::Initial, Creation::Adjust] {
                let mut products = Vec::new();
                let (actual, effective_limit, mode) = create_mode(
                    kind,
                    requested,
                    limit,
                    creation,
                    ProductIdentity::Original,
                    |limit_used, mode, identity| {
                        assert_eq!((limit_used, mode), (limit, requested));
                        let product = kind.product_id(identity);
                        assert!(kind.matches_product(product));
                        products.push(product);
                        let actual = match identity {
                            ProductIdentity::Original => substitute,
                            ProductIdentity::Alternate => requested,
                        };
                        Ok((actual, actual))
                    },
                )
                .unwrap();
                assert_eq!(
                    products,
                    [
                        kind.product_id(ProductIdentity::Original),
                        kind.product_id(ProductIdentity::Alternate)
                    ]
                );
                assert_ne!(products[0], products[1]);
                assert_eq!(
                    (actual, effective_limit, mode),
                    (requested, limit, requested)
                );
            }
        }
    }

    #[test]
    fn an_in_place_mode_failure_creates_the_replacement_directly_with_the_other_product() {
        let limit = (1536, 1000);
        let requested = Mode::requested((1280, 800), limit, false).unwrap();
        for kind in [Kind::AppView, Kind::Matched] {
            for running in [ProductIdentity::Original, ProductIdentity::Alternate] {
                let mut attempts = Vec::new();
                create_mode(
                    kind,
                    requested,
                    limit,
                    Creation::Replacement(running.other()),
                    ProductIdentity::Original,
                    |_, mode, identity| {
                        attempts.push((mode, identity));
                        Ok(((), mode))
                    },
                )
                .unwrap();
                assert_eq!(attempts, [(requested, running.other())]);
            }
        }
    }

    #[test]
    fn an_exact_recovery_can_be_reused_on_the_next_open_of_its_slot() {
        let serial = u32::MAX;
        assert_eq!(
            ProductIdentity::preferred(serial),
            ProductIdentity::Original
        );
        ProductIdentity::Alternate.remember(serial);
        let size = (1280, 800);
        let requested = Mode::requested(size, size, false).unwrap();
        let mut attempts = Vec::new();
        create_mode(
            Kind::AppView,
            requested,
            size,
            Creation::Initial,
            ProductIdentity::preferred(serial),
            |_, mode, identity| {
                attempts.push(identity);
                Ok(((), mode))
            },
        )
        .unwrap();
        assert_eq!(attempts, [ProductIdentity::Alternate]);
        ProductIdentity::Original.remember(serial);
        assert_eq!(
            ProductIdentity::preferred(serial),
            ProductIdentity::Original
        );
    }

    #[test]
    fn a_resize_above_the_creation_limit_rebuilds_with_a_new_limit() {
        let limit = (3840, 2160);
        let original = Mode::requested((1920, 1080), limit, false).unwrap();
        let (commands, work) = mpsc::channel();
        let (_, removed) = mpsc::channel();
        let mut display = VirtualDisplay {
            id: 0,
            requested: original,
            limit: original.creation_limit(limit),
            commands,
            removed: Some(removed),
            resize_timeout: Duration::ZERO,
            removal_timeout: Duration::ZERO,
            scope: VirtualDisplayScope::default(),
            product_identity: ProductIdentity::Original,
        };

        let requested = Mode::requested((2562, 1440), limit, false).unwrap();
        let replacement = display
            .resize_matched_with(requested, limit, |mode, limit, creation| {
                assert!(matches!(creation, Creation::Adjust));
                create_mode(
                    Kind::Matched,
                    mode,
                    limit,
                    creation,
                    ProductIdentity::Original,
                    |limit, mode, _| Ok((limit, mode)),
                )
            })
            .unwrap();
        assert_eq!(replacement, Some(((3416, 1920), (3416, 1920), requested)));
        assert_eq!(display.limit, (2560, 1440));
        assert_eq!(display.requested, original);
        assert!(matches!(work.try_recv(), Err(mpsc::TryRecvError::Empty)));
    }

    #[test]
    fn only_application_displays_wait_longer_and_space_their_mode_changes() {
        for (kind, timeout, interval) in [
            (
                Kind::AppView,
                Duration::from_secs(4),
                Duration::from_millis(300),
            ),
            (Kind::Matched, READY_TIMEOUT, Duration::ZERO),
            (Kind::Extended, READY_TIMEOUT, Duration::ZERO),
        ] {
            let mode = Mode::requested((1920, 1080), (1920, 1080), false).unwrap();
            let (commands, work) = mpsc::channel();
            let started = Instant::now();
            let worker = thread::spawn(move || {
                let mut changes = Vec::new();
                serve_resizes(kind, &work, |mode, timeout| {
                    changes.push((Instant::now(), timeout));
                    Ok(mode)
                });
                changes
            });
            let replies: Vec<_> = (0..2)
                .map(|_| {
                    let (reply, applied) = mpsc::sync_channel(1);
                    commands.send(Command::Resize(mode, reply)).unwrap();
                    applied
                })
                .collect();
            for applied in replies {
                assert_eq!(applied.recv().unwrap().unwrap(), mode);
            }
            commands.send(Command::Release).unwrap();
            let changes = worker.join().unwrap();
            assert_eq!(changes.len(), 2);
            let mut previous = started;
            for (at, waits) in changes {
                assert_eq!(waits, timeout);
                assert!(at - previous >= interval);
                previous = at;
            }
            // The caller must not give up while the owning thread still waits for the mode.
            assert!(kind.resize_reply_timeout() >= interval + timeout + Duration::from_secs(1));
        }
    }

    #[test]
    fn a_mode_wait_lasts_as_long_as_its_caller_allows() {
        let mode = Mode::requested((1920, 1080), (1920, 1080), false).unwrap();
        let timeout = Duration::from_millis(120);
        let started = Instant::now();
        assert!(wait_for_mode(u32::MAX - 4, mode, timeout, |_| None).is_err());
        assert!((timeout..READY_TIMEOUT).contains(&started.elapsed()));
    }

    #[test]
    fn an_application_display_stuck_at_one_point_gets_its_mode_again_before_a_replacement() {
        use ProductIdentity::{Alternate, Original};
        let limit = (4664, 4664);
        let requested = Mode::app_view((1080, 1920), limit, true).unwrap();
        let placeholder = Mode::from_bounds(bounds(1.0, 1.0), true).unwrap();
        // Modes read for each candidate after its creation and after applying the mode again.
        let create = |kind, creation, candidates: &[(Mode, Option<Mode>)]| {
            let mut identities = Vec::new();
            let mut applied = Vec::new();
            let created = create_mode(
                kind,
                requested,
                limit,
                creation,
                Original,
                |limit_used, mode, identity| {
                    assert_eq!(mode, requested);
                    assert!(kind != Kind::AppView || limit_used == limit);
                    let candidate = identities.len();
                    identities.push(identity);
                    let (actual, again) = candidates[candidate];
                    Ok(recover_placeholder(
                        kind,
                        mode,
                        (candidate, actual),
                        |&display| {
                            applied.push(display);
                            again.ok_or(CaptureError::Timeout("activation"))
                        },
                    ))
                },
            );
            (created.map(|(display, ..)| display), identities, applied)
        };
        let app = |creation, candidates: &[_]| create(Kind::AppView, creation, candidates);

        // An ordinary activation, and a mode restored from an earlier display.
        let (created, identities, applied) = app(Creation::Initial, &[(requested, None)]);
        assert_eq!((created.unwrap(), applied), (0, vec![]));
        assert_eq!(identities, [Original]);
        let restored = Mode::from_bounds(bounds(800.0, 600.0), true).unwrap();
        let (created, identities, applied) =
            app(Creation::Initial, &[(restored, None), (requested, None)]);
        assert_eq!((created.unwrap(), applied), (1, vec![]));
        assert_eq!(identities, [Original, Alternate]);

        // The same display recovers, also while it replaces another one.
        for (creation, identity) in [
            (Creation::Initial, Original),
            (Creation::Replacement(Alternate), Alternate),
        ] {
            let (created, identities, applied) = app(creation, &[(placeholder, Some(requested))]);
            assert_eq!((created.unwrap(), applied), (0, vec![0]));
            assert_eq!(identities, [identity]);
        }

        // It does not, or the mode is refused, so the other identity gets its turn.
        for again in [Some(placeholder), None] {
            let (created, identities, applied) = app(
                Creation::Initial,
                &[(placeholder, again), (placeholder, Some(requested))],
            );
            assert_eq!((created.unwrap(), applied), (1, vec![0, 1]));
            assert_eq!(identities, [Original, Alternate]);
        }

        // A display that never leaves one point is an error.
        let stuck = (placeholder, Some(placeholder));
        let (created, identities, applied) = app(Creation::Initial, &[stuck, stuck]);
        assert!(created.is_err());
        assert_eq!((identities.len(), applied), (2, vec![0, 1]));
        let (created, identities, _) = app(Creation::Replacement(Alternate), &[stuck]);
        assert!(created.is_err());
        assert_eq!(identities, [Alternate]);

        // Other kinds keep what they do now.
        let (created, _, applied) = create(Kind::Remote, Creation::Initial, &[stuck, stuck]);
        assert_eq!((created.unwrap(), applied), (1, vec![]));
    }

    #[test]
    fn a_new_application_display_gets_time_to_leave_one_point_on_its_own() {
        let requested = Mode::app_view((1080, 1920), (4664, 4664), true).unwrap();
        let placeholder = Mode::from_bounds(bounds(1.0, 1.0), true).unwrap();
        let observe = |kind, activation: Option<Duration>| {
            let started = Instant::now();
            let actual = observe_mode(
                0,
                requested,
                READY_TIMEOUT,
                |actual| creation_settle(kind, actual, true),
                || {
                    let activated = activation.is_some_and(|after| started.elapsed() >= after);
                    Some(if activated { requested } else { placeholder })
                },
            );
            (actual.unwrap(), started.elapsed())
        };
        thread::scope(|scope| {
            // The slowest ordinary activation seen took one second.
            scope.spawn(|| {
                let (actual, _) = observe(Kind::AppView, Some(Duration::from_secs(1)));
                assert_eq!(actual, requested);
            });
            // One that is stuck does not use up the whole wait.
            scope.spawn(|| {
                let (actual, elapsed) = observe(Kind::AppView, None);
                assert_eq!(actual, placeholder);
                assert!((PLACEHOLDER_SETTLE..READY_TIMEOUT).contains(&elapsed));
            });
            scope.spawn(|| {
                let (actual, elapsed) = observe(Kind::Matched, None);
                assert_eq!(actual, placeholder);
                assert!(elapsed >= READY_TIMEOUT);
            });
        });
    }

    #[test]
    fn an_initial_match_recreates_a_display_stuck_at_one_pixel() {
        let size = (1280, 720);
        let limit = (1920, 1080);
        let requested = Mode::requested(size, limit, false).unwrap();
        let placeholder = Mode::from_bounds(bounds(1.0, 1.0), false).unwrap();
        let mut attempts = Vec::new();
        let (_, effective_limit, mode) = create_initial_match(requested, limit, |limit, mode| {
            attempts.push((limit, mode));
            Ok((
                (),
                if attempts.len() == 1 {
                    placeholder
                } else {
                    requested
                },
            ))
        })
        .unwrap();
        assert_eq!(
            attempts,
            [
                (requested.creation_limit(limit), requested),
                (size, requested)
            ]
        );
        assert_eq!(effective_limit, size);
        assert_eq!(mode, requested);

        let mut attempts = 0;
        let failure = create_initial_match(requested, limit, |_, _| {
            attempts += 1;
            Ok(((), placeholder))
        });
        assert!(failure.is_err());
        assert_eq!(attempts, 2);
    }

    #[test]
    fn an_unavailable_mode_gets_one_identity_retry_before_changing_size() {
        for (size, narrower, hi_dpi) in [
            ((1280, 720), (1278, 720), false),
            ((3840, 2020), (3838, 2020), true),
        ] {
            let requested = Mode::requested(size, size, true).unwrap();
            let expected = Mode::requested(narrower, size, hi_dpi).unwrap();
            let mut attempts = Vec::new();
            let (_, effective_limit, activated) =
                create_initial_match(requested, size, |limit, mode| {
                    attempts.push((limit, mode));
                    if attempts.len() <= 2 {
                        Err(CreateError::BoundsUnavailable(CaptureError::Timeout(
                            "activation",
                        )))
                    } else {
                        Ok(((), mode))
                    }
                })
                .unwrap();
            assert_eq!(
                attempts,
                [(size, requested), (size, requested), (size, expected)]
            );
            assert_eq!(effective_limit, size);
            assert_eq!(activated, expected);
        }
    }

    #[test]
    fn an_initial_match_tries_the_narrower_size_at_one_times_before_hidpi() {
        let limit = (3840, 2160);
        let requested = Mode::requested((3840, 2020), limit, false).unwrap();
        let narrower = Mode::requested((3838, 2020), limit, false).unwrap();
        let hidpi = Mode::requested((3838, 2020), limit, true).unwrap();
        let candidates = [
            (limit, requested),
            (limit, requested),
            (limit, narrower),
            (limit, hidpi),
        ];
        for expected in [&candidates[..3], &candidates[..]] {
            let mut attempts = Vec::new();
            let (actual, effective_limit, mode) =
                create_initial_match(requested, limit, |limit, mode| {
                    attempts.push((limit, mode));
                    if attempts.len() == expected.len() {
                        Ok((mode, mode))
                    } else {
                        Err(CreateError::BoundsUnavailable(CaptureError::Timeout(
                            "activation",
                        )))
                    }
                })
                .unwrap();
            let &(expected_limit, expected_mode) = expected.last().unwrap();
            assert_eq!(attempts, expected);
            assert_eq!(
                (actual, effective_limit, mode),
                (expected_mode, expected_limit, expected_mode)
            );
        }
    }

    #[test]
    fn an_initial_match_can_retry_at_a_narrower_width_after_the_exact_limit_rebuild() {
        let limit = (3840, 2160);
        let requested = Mode::requested((1922, 1080), limit, false).unwrap();
        let narrower = Mode::requested((1920, 1080), limit, false).unwrap();
        let hidpi = Mode::requested((1920, 1080), limit, true).unwrap();
        let placeholder = Mode::from_bounds(bounds(1.0, 1.0), false).unwrap();
        let mut attempts = Vec::new();
        let (_, effective_limit, mode) = create_initial_match(requested, limit, |limit, mode| {
            attempts.push((limit, mode));
            match attempts.len() {
                1 => Ok(((), placeholder)),
                2 | 3 => Err(CreateError::BoundsUnavailable(CaptureError::Timeout(
                    "activation",
                ))),
                4 => Ok(((), mode)),
                _ => panic!("unexpected creation attempt"),
            }
        })
        .unwrap();
        assert_eq!(
            attempts,
            [
                ((2562, 1440), requested),
                (requested.pixels, requested),
                (narrower.pixels, narrower),
                ((2562, 1440), hidpi),
            ]
        );
        assert_eq!(effective_limit, (2562, 1440));
        assert_eq!(mode, hidpi);
    }

    #[test]
    fn substituted_mode_is_rebuilt_once_at_the_requested_pixel_limit() {
        struct Candidate<'a>(&'a Cell<bool>);

        impl Drop for Candidate<'_> {
            fn drop(&mut self) {
                self.0.set(false);
            }
        }

        let initial_limit = (3840, 2160);
        let requested = Mode::requested((2560, 1440), initial_limit, false).unwrap();
        let substitute = Mode::from_bounds(bounds(1920.0, 1080.0), false).unwrap();
        let mut limits = Vec::new();
        let live = Cell::new(false);
        let ((display, actual), limit, applied) =
            create_ordinary_mode(requested, initial_limit, true, |limit, mode| {
                assert!(!live.replace(true));
                assert_eq!(mode, requested);
                limits.push(limit);
                let actual = if limits.len() == 1 {
                    substitute
                } else {
                    requested
                };
                Ok(((Candidate(&live), actual), actual))
            })
            .unwrap();
        assert_eq!(limits, [(3412, 1920), requested.pixels]);
        assert_eq!(limit, requested.pixels);
        assert_eq!(actual, requested);
        assert_eq!(applied, requested);
        assert!(live.get());
        drop(display);
        assert!(!live.get());
    }

    #[test]
    fn a_second_substitution_is_accepted_even_if_the_limit_was_already_exact() {
        let size = (3840, 2160);
        let requested = Mode::requested(size, size, false).unwrap();
        let substitute = Mode::from_bounds(bounds(1920.0, 1080.0), false).unwrap();
        let mut limits = Vec::new();
        let (actual, limit, applied) =
            create_ordinary_mode(requested, size, true, |limit, mode| {
                assert_eq!(mode, requested);
                limits.push(limit);
                Ok((substitute, substitute))
            })
            .unwrap();
        assert_eq!(limits, [size, size]);
        assert_eq!(limit, size);
        assert_eq!(actual.pixels, (1920, 1080));
        assert_eq!(actual.scale(), 1);
        assert_eq!(applied, requested);
    }

    #[test]
    fn a_mismatched_in_place_resize_gets_one_replacement_attempt() {
        let requested = Mode::requested((2560, 1440), (3840, 2160), false).unwrap();
        let substitute = Mode::from_bounds(bounds(1920.0, 1080.0), false).unwrap();
        let mut limits = Vec::new();
        let (actual, limit, applied) =
            create_ordinary_mode(requested, (3840, 2160), false, |limit, mode| {
                assert_eq!(mode, requested);
                limits.push(limit);
                Ok((substitute, substitute))
            })
            .unwrap();
        assert_eq!(limits, [requested.pixels]);
        assert_eq!(limit, requested.pixels);
        assert_eq!(actual, substitute);
        assert_eq!(applied, requested);
    }

    #[test]
    fn unavailable_one_times_bounds_retry_with_the_narrower_pixels_in_hidpi() {
        let id = u32::MAX - 1;
        let limit = (3840, 2160);
        for (size, retry_substituted, first_limit, narrower_limit) in [
            ((1922, 1080), true, (2562, 1440), (2560, 1440)),
            ((3840, 2020), true, limit, limit),
            ((1922, 1080), false, (1922, 1080), (1920, 1080)),
        ] {
            let requested = Mode::requested(size, limit, false).unwrap();
            let pixels = (size.0 - 2, size.1);
            let narrower = Mode::requested(pixels, limit, false).unwrap();
            let hidpi = Mode::requested(pixels, limit, true).unwrap();
            let rect = bounds(f64::from(pixels.0 / 2), f64::from(pixels.1 / 2));
            let mut attempts = Vec::new();
            let (_display, effective_limit, applied) =
                create_ordinary_mode(requested, limit, retry_substituted, |limit, mode| {
                    assert!(!owned_displays().contains_key(&id));
                    attempts.push((limit, mode));
                    let display = DisplayRegistration::new(id, Kind::Matched, mode.hi_dpi);
                    if !mode.hi_dpi {
                        return Err(CreateError::BoundsUnavailable(CaptureError::Platform(
                            "effective bounds unavailable".into(),
                        )));
                    }
                    Ok((display, owned_mode(id, rect).unwrap().unwrap()))
                })
                .unwrap();
            assert_eq!(
                attempts,
                [
                    (first_limit, requested),
                    (narrower_limit, narrower),
                    (limit, hidpi)
                ]
            );
            assert_eq!(effective_limit, limit);
            assert_eq!(applied, hidpi);
            let geometry = display_geometry(id, rect, || panic!("owned display mode lookup"));
            assert_eq!(geometry.unwrap(), (pixels.0, pixels.1, 2.0));
        }
    }

    #[test]
    fn a_replacement_keeps_a_narrower_one_times_display_when_it_comes_online() {
        let limit = (3840, 2160);
        let requested = Mode::requested((3840, 2020), limit, false).unwrap();
        let narrower = Mode::requested((3838, 2020), limit, false).unwrap();
        let mut attempts = Vec::new();
        let (actual, effective_limit, mode) =
            create_ordinary_mode(requested, limit, true, |limit, mode| {
                attempts.push((limit, mode));
                if mode == requested {
                    Err(CreateError::BoundsUnavailable(CaptureError::Timeout(
                        "activation",
                    )))
                } else {
                    Ok((mode, mode))
                }
            })
            .unwrap();
        assert_eq!(attempts, [(limit, requested), (limit, narrower)]);
        assert_eq!((actual, effective_limit, mode), (narrower, limit, narrower));
    }

    #[test]
    fn failed_hidpi_fallback_preserves_the_one_times_creation_error() {
        let size = (1922, 1080);
        let limit = (3840, 2160);
        let requested = Mode::requested(size, limit, false).unwrap();
        let narrower = Mode::requested((1920, 1080), limit, false).unwrap();
        let hidpi = Mode::requested(narrower.pixels, limit, true).unwrap();
        let substitute = Mode::from_bounds(bounds(1280.0, 720.0), false).unwrap();
        let mut attempts = Vec::new();
        let result = create_ordinary_mode(requested, limit, true, |limit, mode| {
            attempts.push((limit, mode));
            match attempts.len() {
                1 => Ok(((), substitute)),
                2 => Err(CreateError::BoundsUnavailable(CaptureError::Platform(
                    "one times bounds unavailable".into(),
                ))),
                3 => Err(CreateError::BoundsUnavailable(CaptureError::Platform(
                    "narrower bounds unavailable".into(),
                ))),
                4 => Err(CreateError::BoundsUnavailable(CaptureError::Platform(
                    "HiDPI bounds unavailable".into(),
                ))),
                _ => panic!("unexpected creation attempt"),
            }
        });
        assert_eq!(
            attempts,
            [
                ((2562, 1440), requested),
                (size, requested),
                (narrower.pixels, narrower),
                (limit, hidpi)
            ]
        );
        assert!(
            matches!(result, Err(CaptureError::Platform(error)) if error == "one times bounds unavailable")
        );
    }

    #[test]
    fn unavailable_bounds_retry_requires_a_representable_mode_at_the_same_scale() {
        for (size, hi_dpi, retry_size) in [
            ((1, 1080), false, None),
            ((2, 1080), false, None),
            ((1918, 1080), false, Some((1916, 1080))),
            ((1920, 1078), false, Some((1918, 1078))),
            ((1921, 1080), false, Some((1919, 1080))),
            ((1920, 1081), false, Some((1918, 1081))),
            ((1923, 1080), false, Some((1921, 1080))),
            ((1922, 1081), false, Some((1920, 1081))),
            ((1920, 1080), true, None),
        ] {
            let requested = Mode::requested(size, size, hi_dpi).unwrap();
            let mut expected = vec![(size, requested)];
            if let Some(pixels) = retry_size {
                let mode = Mode::requested(pixels, size, hi_dpi).unwrap();
                expected.push((mode.creation_limit(size), mode));
            }
            for initial_match in [true, false] {
                let mut expected = expected.clone();
                if initial_match {
                    expected.insert(1, (size, requested));
                }
                let mut attempts = Vec::new();
                let attempt = |limit, mode| {
                    attempts.push((limit, mode));
                    Err(CreateError::BoundsUnavailable(CaptureError::Timeout(
                        "activation",
                    )))
                };
                let result = if initial_match {
                    create_initial_match::<()>(requested, size, attempt)
                } else {
                    create_ordinary_mode::<()>(requested, size, true, attempt)
                };
                assert_eq!(attempts, expected);
                assert!(matches!(result, Err(CaptureError::Timeout("activation"))));
            }
        }
    }

    #[test]
    fn native_creation_errors_do_not_retry_in_hidpi() {
        let size = (1920, 1080);
        let requested = Mode::requested(size, size, false).unwrap();
        let mut attempts = Vec::new();
        let result = create_ordinary_mode::<()>(requested, size, true, |limit, mode| {
            attempts.push((limit, mode));
            Err(CreateError::Native(CaptureError::Platform(
                "descriptor rejected".into(),
            )))
        });
        assert_eq!(attempts, [(size, requested)]);
        assert!(
            matches!(result, Err(CaptureError::Platform(error)) if error == "descriptor rejected")
        );
    }

    #[test]
    fn hidpi_uses_one_times_below_either_point_minimum() {
        let limit = (3840, 2160);
        for size in [(1456, 940), (1918, 1080), (1920, 1078)] {
            let mode = Mode::requested(size, limit, true).unwrap();
            assert_eq!(mode.points(), size);
            assert_eq!(mode.scale(), 1);
        }
        let mode = Mode::requested((1920, 1080), limit, true).unwrap();
        assert_eq!(mode.points(), MIN_HIDPI_POINTS);
        assert_eq!(mode.scale(), 2);
    }

    #[test]
    fn upright_application_displays_keep_hidpi_down_to_the_turned_minimum() {
        let limit = (2160, 3840);
        let mode = Mode::app_view((1080, 1920), limit, true).unwrap();
        assert_eq!((mode.points(), mode.scale()), ((540, 960), 2));
        for size in [(1078, 1920), (1080, 1918)] {
            let mode = Mode::app_view(size, limit, true).unwrap();
            assert_eq!((mode.points(), mode.scale()), (size, 1));
        }
        let wide = Mode::app_view((1920, 1080), (3840, 2160), true).unwrap();
        assert_eq!((wide.points(), wide.scale()), ((960, 540), 2));
        assert!(Mode::app_view((1080, 3842), limit, true).is_err());
    }

    #[test]
    fn display_info_geometry_reads_owned_bounds_without_accessing_the_display_mode() {
        let id = u32::MAX;
        let registration = DisplayRegistration::new(id, Kind::Matched, true);
        let read_mode = || panic!("should not query the mode of an owned display");
        assert_eq!(
            display_geometry(id, bounds(960.0, 540.0), read_mode).unwrap(),
            (1920, 1080, 2.0)
        );
        assert_eq!(
            display_geometry(id, bounds(1280.0, 720.0), read_mode).unwrap(),
            (2560, 1440, 2.0)
        );
        assert!(matches!(
            display_geometry(id, bounds(0.0, 0.0), read_mode),
            Err(CaptureError::DisplayNotFound(_))
        ));
        drop(registration);
        let unavailable = || Err(CaptureError::Platform("display mode unavailable".into()));
        assert!(matches!(
            display_geometry(id, bounds(960.0, 540.0), unavailable),
            Err(CaptureError::Platform(_))
        ));
        assert_eq!(
            display_geometry(id, bounds(540.0, 1080.0), || Ok((2160, 1080))).unwrap(),
            (1080, 2160, 2.0)
        );
    }

    #[test]
    fn capture_diagnostics_are_reserved_once_per_matched_display() {
        let [matched, remote] = [u32::MAX - 2, u32::MAX - 3];
        let registration = DisplayRegistration::new(matched, Kind::Matched, false);
        let _remote = DisplayRegistration::new(remote, Kind::Remote, false);
        assert!(!take_match_capture_diagnostics(remote));
        assert!(take_match_capture_diagnostics(matched));
        assert!(!take_match_capture_diagnostics(matched));
        drop(registration);
        let _replacement = DisplayRegistration::new(matched, Kind::Matched, false);
        assert!(take_match_capture_diagnostics(matched));
    }

    #[test]
    fn virtual_display_slots_are_independent_and_reusable() {
        let workspace = Kind::Workspace.reserve().unwrap();
        let remote = Kind::Remote.reserve().unwrap();
        let second = Kind::Remote.reserve().unwrap();
        let matched = Kind::Matched.reserve().unwrap();
        let replacement = Kind::Matched.reserve().unwrap();
        let mut app_views: Vec<_> = (0..5).map(|_| Kind::AppView.reserve().unwrap()).collect();
        assert!(matches!(
            Kind::Workspace.reserve(),
            Err(CaptureError::VirtualDisplayLimit)
        ));
        assert!(matches!(
            Kind::Remote.reserve(),
            Err(CaptureError::VirtualDisplayLimit)
        ));
        assert!(matches!(
            Kind::Matched.reserve(),
            Err(CaptureError::VirtualDisplayLimit)
        ));
        assert!(matches!(
            Kind::AppView.reserve(),
            Err(CaptureError::VirtualDisplayLimit)
        ));
        drop(app_views.pop());
        assert!(Kind::AppView.reserve().is_ok());
        drop(app_views);
        drop(replacement);
        assert!(Kind::Matched.reserve().is_ok());
        drop(second);
        assert!(Kind::Remote.reserve().is_ok());
        drop((remote, workspace, matched));
        assert!(Kind::Workspace.reserve().is_ok());
    }
}
