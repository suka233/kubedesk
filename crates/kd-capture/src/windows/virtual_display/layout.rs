use std::{
    mem::size_of,
    time::{Duration, Instant},
};

use windows::Win32::{
    Devices::Display::*,
    Foundation::{ERROR_ACCESS_DENIED, ERROR_INSUFFICIENT_BUFFER, ERROR_SUCCESS, LUID, POINTL},
    Graphics::Gdi::DISPLAYCONFIG_PATH_ACTIVE,
};

use super::model::{Arrangement, Endpoint, LayoutItem, Placement, Target, place, relative_to};
use crate::{CaptureError, Point, Result};

const NO_MODE: u32 = u32::MAX;
const ACTIVATE_TIMEOUT: Duration = Duration::from_secs(4);

pub(super) struct Config {
    paths: Vec<DISPLAYCONFIG_PATH_INFO>,
    modes: Vec<DISPLAYCONFIG_MODE_INFO>,
}

fn display_error(operation: &str, code: u32) -> CaptureError {
    if code == ERROR_ACCESS_DENIED.0 {
        CaptureError::PermissionDenied
    } else {
        CaptureError::Platform(format!("{operation} returned {code}"))
    }
}

fn target(path: &DISPLAYCONFIG_PATH_INFO) -> Target {
    Target {
        adapter_low: path.targetInfo.adapterId.LowPart,
        adapter_high: path.targetInfo.adapterId.HighPart,
        id: path.targetInfo.id,
    }
}

fn source(path: &DISPLAYCONFIG_PATH_INFO) -> (LUID, u32) {
    (path.sourceInfo.adapterId, path.sourceInfo.id)
}

fn source_index(path: &DISPLAYCONFIG_PATH_INFO) -> u32 {
    // SAFETY: QueryDisplayConfig is called without QDC_VIRTUAL_MODE_AWARE.
    unsafe { path.sourceInfo.Anonymous.modeInfoIdx }
}

fn target_index(path: &DISPLAYCONFIG_PATH_INFO) -> u32 {
    // SAFETY: QueryDisplayConfig is called without QDC_VIRTUAL_MODE_AWARE.
    unsafe { path.targetInfo.Anonymous.modeInfoIdx }
}

fn header(
    endpoint: Target,
    kind: DISPLAYCONFIG_DEVICE_INFO_TYPE,
    size: usize,
) -> DISPLAYCONFIG_DEVICE_INFO_HEADER {
    DISPLAYCONFIG_DEVICE_INFO_HEADER {
        r#type: kind,
        size: size as u32,
        adapterId: LUID {
            LowPart: endpoint.adapter_low,
            HighPart: endpoint.adapter_high,
        },
        id: endpoint.id,
    }
}

fn query_target<T>(data: &mut T) -> Result<()> {
    // SAFETY: Callers pass a DisplayConfig request with its initialized header first.
    let code = unsafe { DisplayConfigGetDeviceInfo((data as *mut T).cast()) };
    if code == 0 {
        Ok(())
    } else {
        Err(display_error("DisplayConfigGetDeviceInfo", code as u32))
    }
}

pub(super) fn monitor_id(endpoint: Target) -> Result<String> {
    let mut name = DISPLAYCONFIG_TARGET_DEVICE_NAME {
        header: header(
            endpoint,
            DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME,
            size_of::<DISPLAYCONFIG_TARGET_DEVICE_NAME>(),
        ),
        ..Default::default()
    };
    query_target(&mut name)?;
    let id = crate::windows::wide(&name.monitorDevicePath);
    if id.is_empty() {
        return Err(CaptureError::DisplayNotFound(format!(
            "Windows target {}",
            endpoint.id
        )));
    }
    Ok(id)
}

impl Config {
    fn query(flags: QUERY_DISPLAY_CONFIG_FLAGS) -> Result<Self> {
        for _ in 0..4 {
            let mut paths = 0;
            let mut modes = 0;
            // SAFETY: Both output counts are writable.
            let code = unsafe { GetDisplayConfigBufferSizes(flags, &mut paths, &mut modes) };
            if code != ERROR_SUCCESS {
                return Err(display_error("GetDisplayConfigBufferSizes", code.0));
            }
            let mut config = Self {
                paths: vec![DISPLAYCONFIG_PATH_INFO::default(); paths as usize],
                modes: vec![DISPLAYCONFIG_MODE_INFO::default(); modes as usize],
            };
            // SAFETY: The buffers have the capacity supplied by GetDisplayConfigBufferSizes.
            let code = unsafe {
                QueryDisplayConfig(
                    flags,
                    &mut paths,
                    config.paths.as_mut_ptr(),
                    &mut modes,
                    config.modes.as_mut_ptr(),
                    None,
                )
            };
            if code == ERROR_INSUFFICIENT_BUFFER {
                continue;
            }
            if code != ERROR_SUCCESS {
                return Err(display_error("QueryDisplayConfig", code.0));
            }
            config.paths.truncate(paths as usize);
            config.modes.truncate(modes as usize);
            return Ok(config);
        }
        Err(CaptureError::Timeout(
            "reading the Windows display arrangement",
        ))
    }

    pub(super) fn active() -> Result<Self> {
        Self::query(QDC_ONLY_ACTIVE_PATHS)
    }

    fn source_mode(&self, path: &DISPLAYCONFIG_PATH_INFO) -> Option<DISPLAYCONFIG_SOURCE_MODE> {
        let mode = self.modes.get(source_index(path) as usize)?;
        if mode.infoType != DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE {
            return None;
        }
        // SAFETY: The source mode tag selects this union member.
        Some(unsafe { mode.Anonymous.sourceMode })
    }

    pub(super) fn mode_is_active(&self, endpoint: Endpoint) -> bool {
        let expected = endpoint.display.mode;
        self.paths.iter().any(|path| {
            target(path) == endpoint.target
                && self.source_mode(path).is_some_and(|mode| {
                    (mode.width, mode.height) == (expected.width, expected.height)
                })
                && refresh_matches(path.targetInfo.refreshRate, expected.hz)
        })
    }

    fn items(&self) -> Vec<LayoutItem<Target>> {
        self.paths
            .iter()
            .filter_map(|path| {
                let mode = self.source_mode(path)?;
                Some(LayoutItem {
                    id: target(path),
                    origin: Point {
                        x: mode.position.x,
                        y: mode.position.y,
                    },
                    width: mode.width,
                    height: mode.height,
                })
            })
            .collect()
    }

    pub(super) fn record(&self) -> Arrangement<Target> {
        Arrangement::record(self.items())
    }

    fn positions(&mut self, items: &[LayoutItem<Target>]) {
        for path in &self.paths {
            if let Some(item) = items.iter().find(|item| item.id == target(path))
                && let Some(mode) = self.modes.get_mut(source_index(path) as usize)
                && mode.infoType == DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE
            {
                mode.Anonymous.sourceMode.position = POINTL {
                    x: item.origin.x,
                    y: item.origin.y,
                };
            }
        }
        // The primary source has origin (0,0). Give that path the highest priority.
        self.paths.sort_by_key(|path| {
            items
                .iter()
                .find(|item| item.id == target(path))
                .is_none_or(|item| item.origin != Point::default())
        });
    }

    fn compact(&mut self) {
        let mut modes = Vec::new();
        let mut map = vec![NO_MODE; self.modes.len()];
        let mut remap = |index| {
            let Some(mapped) = map.get_mut(index as usize) else {
                return NO_MODE;
            };
            if *mapped == NO_MODE {
                *mapped = modes.len() as u32;
                modes.push(self.modes[index as usize]);
            }
            *mapped
        };
        for path in &mut self.paths {
            path.sourceInfo.Anonymous.modeInfoIdx = remap(source_index(path));
            path.targetInfo.Anonymous.modeInfoIdx = remap(target_index(path));
        }
        self.modes = modes;
    }

    fn apply(&self, allow_changes: bool) -> Result<()> {
        let flags = SDC_USE_SUPPLIED_DISPLAY_CONFIG
            | if allow_changes {
                SDC_ALLOW_CHANGES
            } else {
                SET_DISPLAY_CONFIG_FLAGS(0)
            };
        // SAFETY: The supplied paths reference modes in the accompanying array.
        let checked =
            unsafe { SetDisplayConfig(Some(&self.paths), Some(&self.modes), flags | SDC_VALIDATE) };
        if checked != 0 {
            return Err(display_error("SetDisplayConfig validation", checked as u32));
        }
        // SAFETY: Both arrays remain valid throughout the call. The change is session-local.
        let code =
            unsafe { SetDisplayConfig(Some(&self.paths), Some(&self.modes), flags | SDC_APPLY) };
        if code == 0 {
            Ok(())
        } else {
            Err(display_error("SetDisplayConfig apply", code as u32))
        }
    }

    pub(super) fn restore(
        mut self,
        arrangement: &Arrangement<Target>,
        removed: Target,
    ) -> Result<()> {
        // The departed target can still be visible while PnP updates the desktop.
        self.paths.retain(|path| target(path) != removed);
        let mut items = self.items();
        if !arrangement.restore(&mut items) {
            return Ok(());
        }
        self.positions(&items);
        self.compact();
        self.apply(false)
    }

    fn add_path(&mut self, mut path: DISPLAYCONFIG_PATH_INFO, endpoint: Endpoint, origin: Point) {
        let requested = endpoint.display.mode;
        let source_mode = DISPLAYCONFIG_SOURCE_MODE {
            width: requested.width,
            height: requested.height,
            pixelFormat: DISPLAYCONFIG_PIXELFORMAT_32BPP,
            position: POINTL {
                x: origin.x,
                y: origin.y,
            },
        };
        path.flags = DISPLAYCONFIG_PATH_ACTIVE;
        path.sourceInfo.Anonymous.modeInfoIdx = self.modes.len() as u32;
        self.modes.push(DISPLAYCONFIG_MODE_INFO {
            infoType: DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE,
            id: path.sourceInfo.id,
            adapterId: path.sourceInfo.adapterId,
            Anonymous: DISPLAYCONFIG_MODE_INFO_0 {
                sourceMode: source_mode,
            },
        });
        path.targetInfo.Anonymous.modeInfoIdx = NO_MODE;
        let mut preferred = DISPLAYCONFIG_TARGET_PREFERRED_MODE {
            header: header(
                endpoint.target,
                DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_PREFERRED_MODE,
                size_of::<DISPLAYCONFIG_TARGET_PREFERRED_MODE>(),
            ),
            ..Default::default()
        };
        if query_target(&mut preferred).is_ok()
            && (preferred.width, preferred.height) == (requested.width, requested.height)
            && refresh_matches(
                preferred.targetMode.targetVideoSignalInfo.vSyncFreq,
                requested.hz,
            )
        {
            path.targetInfo.Anonymous.modeInfoIdx = self.modes.len() as u32;
            self.modes.push(DISPLAYCONFIG_MODE_INFO {
                infoType: DISPLAYCONFIG_MODE_INFO_TYPE_TARGET,
                id: path.targetInfo.id,
                adapterId: path.targetInfo.adapterId,
                Anonymous: DISPLAYCONFIG_MODE_INFO_0 {
                    targetMode: preferred.targetMode,
                },
            });
        }
        path.targetInfo.rotation = DISPLAYCONFIG_ROTATION_IDENTITY;
        path.targetInfo.scaling = DISPLAYCONFIG_SCALING_IDENTITY;
        path.targetInfo.refreshRate = DISPLAYCONFIG_RATIONAL {
            Numerator: requested.hz,
            Denominator: 1,
        };
        path.targetInfo.scanLineOrdering = DISPLAYCONFIG_SCANLINE_ORDERING_PROGRESSIVE;
        self.paths.push(path);
    }
}

fn refresh_matches(rate: DISPLAYCONFIG_RATIONAL, hz: u32) -> bool {
    rate.Denominator != 0
        && u64::from(rate.Numerator) == u64::from(rate.Denominator) * u64::from(hz)
}

pub(super) fn attach(
    endpoint: Endpoint,
    previous: &Arrangement<Target>,
    placement: Placement,
    primary: bool,
) -> Result<()> {
    let deadline = Instant::now() + ACTIVATE_TIMEOUT;
    let (mut config, path) = loop {
        let mut active = Config::active()?;
        active.paths.retain(|path| target(path) != endpoint.target);
        let all = Config::query(QDC_ALL_PATHS)?;
        if let Some(path) = all.paths.into_iter().find(|path| {
            target(path) == endpoint.target
                && path.targetInfo.targetAvailable.as_bool()
                && active
                    .paths
                    .iter()
                    .all(|other| source(other) != source(path))
        }) {
            break (active, path);
        }
        if Instant::now() >= deadline {
            return Err(CaptureError::Timeout(
                "attaching the Windows virtual display",
            ));
        }
        std::thread::sleep(Duration::from_millis(80));
    };
    let mut items = config.items();
    previous.restore(&mut items);
    let mode = endpoint.display.mode;
    let origin = place(&items, placement, (mode.width, mode.height));
    config.add_path(path, endpoint, origin);
    if primary {
        for item in &mut items {
            item.origin = relative_to(item.origin, origin);
        }
    }
    items.push(LayoutItem {
        id: endpoint.target,
        origin: if primary { Point::default() } else { origin },
        width: endpoint.display.mode.width,
        height: endpoint.display.mode.height,
    });
    config.positions(&items);
    config.compact();
    config.apply(false).or_else(|_| config.apply(true))
}

pub(super) fn place_active(endpoint: Endpoint, placement: Placement) -> Result<()> {
    let mut config = Config::active()?;
    let mut items = config.items();
    let index = items
        .iter()
        .position(|item| item.id == endpoint.target)
        .ok_or_else(|| CaptureError::DisplayNotFound(endpoint.display.slot.to_string()))?;
    let mut display = items.remove(index);
    let origin = place(&items, placement, (display.width, display.height));
    if display.origin == origin {
        return Ok(());
    }
    display.origin = origin;
    items.push(display);
    config.positions(&items);
    config.apply(false).or_else(|_| config.apply(true))
}

// These CCD operations are implemented by the Windows display settings stack.
// The relative values are offsets into the system's per-monitor scaling table.
pub(super) fn set_scale(endpoint: Endpoint, scale: u32) -> Result<()> {
    const PERCENTS: [u32; 12] = [100, 125, 150, 175, 200, 225, 250, 300, 350, 400, 450, 500];
    #[repr(C)]
    struct ScaleRange {
        header: DISPLAYCONFIG_DEVICE_INFO_HEADER,
        min_relative: i32,
        current_relative: i32,
        max_relative: i32,
    }
    #[repr(C)]
    struct SetScale {
        header: DISPLAYCONFIG_DEVICE_INFO_HEADER,
        relative: i32,
    }
    let config = Config::active()?;
    let path = config
        .paths
        .iter()
        .find(|path| target(path) == endpoint.target)
        .ok_or_else(|| CaptureError::DisplayNotFound(endpoint.display.slot.to_string()))?;
    let (adapter, id) = source(path);
    let source = Target {
        adapter_low: adapter.LowPart,
        adapter_high: adapter.HighPart,
        id,
    };
    let mut range = ScaleRange {
        header: header(
            source,
            DISPLAYCONFIG_DEVICE_INFO_TYPE(-3),
            size_of::<ScaleRange>(),
        ),
        min_relative: 0,
        current_relative: 0,
        max_relative: 0,
    };
    query_target(&mut range)?;
    let preferred = range.min_relative.saturating_neg();
    let relative = PERCENTS
        .iter()
        .enumerate()
        .map(|(index, percent)| {
            (
                index as i32 - preferred.clamp(0, PERCENTS.len() as i32 - 1),
                percent,
            )
        })
        .filter(|&(relative, _)| range.min_relative <= relative && relative <= range.max_relative)
        .min_by_key(|&(_, percent)| percent.abs_diff(scale))
        .map(|(relative, _)| relative)
        .ok_or(CaptureError::Unsupported)?;
    if range.current_relative == relative {
        return Ok(());
    }
    let request = SetScale {
        header: header(
            source,
            DISPLAYCONFIG_DEVICE_INFO_TYPE(-4),
            size_of::<SetScale>(),
        ),
        relative,
    };
    // SAFETY: The source is active and the header describes the complete C-layout request.
    let status = unsafe { DisplayConfigSetDeviceInfo(&request.header) };
    if status == 0 {
        Ok(())
    } else {
        Err(display_error("DisplayConfigSetDeviceInfo", status as u32))
    }
}
