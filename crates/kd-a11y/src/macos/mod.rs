use crate::{
    geometry::to_pixels,
    tree::{TreeStore, normalize_role},
    *,
};
use core_foundation::{
    array::CFArray,
    base::{CFType, CFTypeID, CFTypeRef, TCFType},
    boolean::CFBoolean,
    dictionary::CFDictionary,
    number::CFNumber,
    string::{CFString, CFStringRef},
};
use core_graphics::{
    display::CGDisplay,
    geometry::{CGPoint, CGSize},
    window,
};
use std::{ffi::c_void, ptr};

mod input;
pub(crate) mod workspace;
pub(crate) use input::{watch_input, watch_native_input};

#[link(name = "ApplicationServices", kind = "framework")]
unsafe extern "C" {
    fn AXIsProcessTrusted() -> bool;
    fn AXUIElementCreateApplication(pid: i32) -> CFTypeRef;
    fn AXUIElementCreateSystemWide() -> CFTypeRef;
    fn AXUIElementCopyElementAtPosition(
        application: CFTypeRef,
        x: f32,
        y: f32,
        element: *mut CFTypeRef,
    ) -> i32;
    fn AXUIElementGetPid(element: CFTypeRef, pid: *mut i32) -> i32;
    fn AXUIElementGetTypeID() -> CFTypeID;
    fn AXUIElementCopyAttributeValue(
        element: CFTypeRef,
        attribute: CFStringRef,
        value: *mut CFTypeRef,
    ) -> i32;
    fn AXUIElementGetAttributeValueCount(
        element: CFTypeRef,
        attribute: CFStringRef,
        count: *mut isize,
    ) -> i32;
    fn AXUIElementCopyAttributeValues(
        element: CFTypeRef,
        attribute: CFStringRef,
        index: isize,
        count: isize,
        values: *mut CFTypeRef,
    ) -> i32;
    fn AXUIElementSetAttributeValue(
        element: CFTypeRef,
        attribute: CFStringRef,
        value: CFTypeRef,
    ) -> i32;
    fn AXUIElementIsAttributeSettable(
        element: CFTypeRef,
        attribute: CFStringRef,
        settable: *mut bool,
    ) -> i32;
    fn AXUIElementPerformAction(element: CFTypeRef, action: CFStringRef) -> i32;
    fn AXUIElementCopyActionNames(element: CFTypeRef, names: *mut CFTypeRef) -> i32;
    fn AXUIElementSetMessagingTimeout(element: CFTypeRef, seconds: f32) -> i32;
    fn AXValueGetTypeID() -> CFTypeID;
    fn AXValueGetValue(value: CFTypeRef, value_type: u32, output: *mut c_void) -> bool;
    fn AXValueCreate(value_type: u32, value: *const c_void) -> CFTypeRef;
}

#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGPreflightScreenCaptureAccess() -> bool;
    fn CGPreflightListenEventAccess() -> bool;
}

pub(crate) fn permissions() -> Permissions {
    let status = |granted| {
        if granted {
            PermissionStatus::Granted
        } else {
            PermissionStatus::Denied
        }
    };
    // SAFETY: These process-wide preflight APIs have no arguments and never prompt.
    unsafe {
        Permissions {
            accessibility: status(AXIsProcessTrusted()),
            input_monitoring: status(CGPreflightListenEventAccess()),
            screen_recording: status(CGPreflightScreenCaptureAccess()),
        }
    }
}

fn ax_result(code: i32) -> Result<()> {
    match code {
        0 => Ok(()),
        -25211 => Err(Error::PermissionDenied("macOS accessibility")),
        -25202 => Err(Error::StaleElement),
        -25204 => Err(Error::CannotComplete),
        -25205 | -25206 | -25208 => Err(Error::Unsupported("accessibility attribute or action")),
        code => Err(Error::Platform(format!("AXError {code}"))),
    }
}

fn reject_own_window(pid: u32) -> Result<()> {
    if pid == std::process::id() {
        // In-process AX requests can run AppKit on the calling thread.
        return Err(Error::Unsupported("own window"));
    }
    Ok(())
}

#[derive(Clone)]
struct Element(CFType);

impl Element {
    fn system_wide() -> Option<Self> {
        // SAFETY: The create-rule reference belongs to the caller.
        let raw = unsafe { AXUIElementCreateSystemWide() };
        if raw.is_null() {
            return None;
        }
        // SAFETY: The non-null reference is transferred once.
        Some(Self(unsafe { CFType::wrap_under_create_rule(raw) }))
    }

    fn at_position(&self, x: f32, y: f32) -> Option<Self> {
        let mut element = ptr::null();
        // SAFETY: self is live and the output is a writable AXUIElementRef.
        let status = unsafe { AXUIElementCopyElementAtPosition(self.raw(), x, y, &mut element) };
        if status != 0 || element.is_null() {
            return None;
        }
        // SAFETY: The successful copy returned an owned reference.
        Some(Self(unsafe { CFType::wrap_under_create_rule(element) }))
    }

    fn pid(&self) -> Option<i32> {
        let mut pid = 0;
        // SAFETY: The returned AX element is live and the PID output is writable.
        (unsafe { AXUIElementGetPid(self.raw(), &mut pid) } == 0 && pid > 0).then_some(pid)
    }

    fn from_value(value: CFType) -> Option<Self> {
        // SAFETY: Only a type identifier is queried; value owns a live CF reference.
        (value.type_of() == unsafe { AXUIElementGetTypeID() }).then_some(Self(value))
    }

    fn application(pid: u32) -> Result<Self> {
        reject_own_window(pid)?;
        // SAFETY: The OS accepts a process identifier and returns an owned AX object.
        let raw = unsafe { AXUIElementCreateApplication(pid as i32) };
        if raw.is_null() {
            return Err(Error::WindowNotFound);
        }
        // SAFETY: The create-rule reference is non-null and transferred once.
        let element = Self(unsafe { CFType::wrap_under_create_rule(raw) });
        element.set_messaging_timeout(2.0)?;
        Ok(element)
    }

    fn set_messaging_timeout(&self, seconds: f32) -> Result<()> {
        // SAFETY: The accessibility element remains live for the call.
        ax_result(unsafe { AXUIElementSetMessagingTimeout(self.raw(), seconds) })
    }

    fn raw(&self) -> CFTypeRef {
        self.0.as_CFTypeRef()
    }

    fn attribute(&self, name: &str) -> Result<Option<CFType>> {
        let name = CFString::new(name);
        let mut value = ptr::null();
        // SAFETY: The element and name are live; value is a valid owned-reference output.
        let code = unsafe {
            AXUIElementCopyAttributeValue(self.raw(), name.as_concrete_TypeRef(), &mut value)
        };
        if code == -25205 || code == -25212 {
            return Ok(None);
        }
        ax_result(code)?;
        if value.is_null() {
            return Ok(None);
        }
        // SAFETY: A successful Copy call gives a retained reference.
        Ok(Some(unsafe { CFType::wrap_under_create_rule(value) }))
    }

    fn text(&self, name: &str) -> Option<String> {
        self.attribute(name)
            .ok()
            .flatten()
            .as_ref()
            .and_then(cf_text)
    }

    fn boolean(&self, name: &str) -> Option<bool> {
        self.attribute(name)
            .ok()
            .flatten()
            .as_ref()
            .and_then(cf_boolean)
    }

    fn count(&self, name: &str) -> Result<usize> {
        let name = CFString::new(name);
        let mut count = 0;
        // SAFETY: Native element and string types are checked; count is writable.
        let code = unsafe {
            AXUIElementGetAttributeValueCount(self.raw(), name.as_concrete_TypeRef(), &mut count)
        };
        if code == -25205 || code == -25212 {
            return Ok(0);
        }
        ax_result(code)?;
        Ok(count.max(0) as usize)
    }

    fn elements(&self, name: &str, count: usize) -> Result<Vec<Element>> {
        if count == 0 {
            return Ok(Vec::new());
        }
        let name = CFString::new(name);
        let mut value = ptr::null();
        // SAFETY: The bounded count fits isize and the Copy output is valid.
        ax_result(unsafe {
            AXUIElementCopyAttributeValues(
                self.raw(),
                name.as_concrete_TypeRef(),
                0,
                count as isize,
                &mut value,
            )
        })?;
        if value.is_null() {
            return Ok(Vec::new());
        }
        // SAFETY: A successful Copy call returns an owned CFArray.
        let array = unsafe { CFArray::<CFType>::wrap_under_create_rule(value.cast()) };
        Ok(array
            .iter()
            .filter_map(|value| Self::from_value((*value).clone()))
            .collect())
    }

    fn read_logical_position(&self) -> Result<CGPoint> {
        let position = self
            .attribute("AXPosition")?
            .ok_or(Error::Unsupported("window geometry"))?;
        let mut point = CGPoint::new(0.0, 0.0);
        // SAFETY: The type is checked before decoding and point is writable.
        let valid = unsafe {
            position.type_of() == AXValueGetTypeID()
                && AXValueGetValue(
                    position.as_CFTypeRef(),
                    1,
                    (&mut point as *mut CGPoint).cast(),
                )
        };
        valid
            .then_some(point)
            .ok_or(Error::Unsupported("window geometry"))
    }

    fn logical_bounds(&self) -> Option<LogicalRect> {
        self.read_logical_bounds().ok()
    }

    fn read_logical_bounds(&self) -> Result<LogicalRect> {
        let point = self.read_logical_position()?;
        let dimensions = self.read_logical_size()?;
        Ok(LogicalRect {
            x: point.x,
            y: point.y,
            width: dimensions.width,
            height: dimensions.height,
        })
    }

    fn read_logical_size(&self) -> Result<CGSize> {
        let size = self
            .attribute("AXSize")?
            .ok_or(Error::Unsupported("window geometry"))?;
        let mut dimensions = CGSize::new(0.0, 0.0);
        // SAFETY: The type is checked before decoding and dimensions is writable.
        let valid = unsafe {
            size.type_of() == AXValueGetTypeID()
                && AXValueGetValue(
                    size.as_CFTypeRef(),
                    2,
                    (&mut dimensions as *mut CGSize).cast(),
                )
        };
        valid
            .then_some(dimensions)
            .ok_or(Error::Unsupported("window geometry"))
    }

    fn set(&self, name: &str, value: &impl TCFType) -> Result<()> {
        let name = CFString::new(name);
        // SAFETY: All borrowed references outlive the setter; AX validates value types.
        ax_result(unsafe {
            AXUIElementSetAttributeValue(
                self.raw(),
                name.as_concrete_TypeRef(),
                value.as_CFTypeRef(),
            )
        })
    }

    fn settable(&self, name: &str) -> Result<Option<bool>> {
        let name = CFString::new(name);
        let mut settable = false;
        // SAFETY: Both CF references and the Boolean output remain valid for this call.
        let code = unsafe {
            AXUIElementIsAttributeSettable(self.raw(), name.as_concrete_TypeRef(), &mut settable)
        };
        if code == -25205 || code == -25212 {
            return Ok(None);
        }
        ax_result(code)?;
        Ok(Some(settable))
    }

    fn perform(&self, name: &str) -> Result<()> {
        let name = CFString::new(name);
        // SAFETY: Both references remain live for the native action call.
        ax_result(unsafe { AXUIElementPerformAction(self.raw(), name.as_concrete_TypeRef()) })
    }

    fn supports(&self, action: &str) -> bool {
        let mut names = ptr::null();
        // SAFETY: names is a writable retained-array output and element is live.
        if unsafe { AXUIElementCopyActionNames(self.raw(), &mut names) } != 0 || names.is_null() {
            return false;
        }
        // SAFETY: Successful CopyActionNames returns an owned array of CFStrings.
        let names = unsafe { CFArray::<CFString>::wrap_under_create_rule(names.cast()) };
        names.iter().any(|name| name.to_string() == action)
    }
}

fn cf_text(value: &CFType) -> Option<String> {
    if let Some(text) = value.downcast::<CFString>() {
        return Some(text.to_string());
    }
    if let Some(number) = value.downcast::<CFNumber>() {
        return number.to_f64().map(|v| v.to_string());
    }
    value
        .downcast::<CFBoolean>()
        .map(|v| bool::from(v).to_string())
}

fn cf_boolean(value: &CFType) -> Option<bool> {
    value
        .downcast::<CFBoolean>()
        .map(bool::from)
        .or_else(|| value.downcast::<CFNumber>()?.to_i64().map(|v| v != 0))
}

fn displays() -> Result<Vec<DisplayGeometry>> {
    let ids = CGDisplay::active_displays()
        .map_err(|code| Error::Platform(format!("CGGetActiveDisplayList: {code}")))?;
    display_inventory(ids, display_geometry)
}

fn display_geometry(id: u32) -> Result<DisplayGeometry> {
    let display = CGDisplay::new(id);
    let bounds = display.bounds();
    if bounds.size.width <= 0.0 || bounds.size.height <= 0.0 {
        return Err(Error::Platform("display bounds unavailable".into()));
    }
    let mode = display
        .display_mode()
        .ok_or_else(|| Error::Platform("display mode unavailable".into()))?;
    let (mut width, mut height) = (mode.pixel_width(), mode.pixel_height());
    if width == 0 || height == 0 {
        return Err(Error::Platform("display mode has no pixels".into()));
    }
    if (bounds.size.width > bounds.size.height) != (width > height) {
        std::mem::swap(&mut width, &mut height);
    }
    let scale = width as f64 / bounds.size.width;
    Ok(DisplayGeometry {
        id: id.into(),
        points: LogicalRect {
            x: bounds.origin.x,
            y: bounds.origin.y,
            width: bounds.size.width,
            height: bounds.size.height,
        },
        pixel_origin: (
            (bounds.origin.x * scale).round() as i32,
            (bounds.origin.y * scale).round() as i32,
        ),
        scale,
    })
}

fn display_inventory(
    ids: impl IntoIterator<Item = u32>,
    read_geometry: impl Fn(u32) -> Result<DisplayGeometry>,
) -> Result<Vec<DisplayGeometry>> {
    let mut displays = Vec::new();
    let mut first_error = None;
    for id in ids {
        match read_geometry(id) {
            Ok(geometry) => displays.push(geometry),
            Err(error) => {
                tracing::warn!(%error, display_id = id, "skipping display with unavailable geometry");
                first_error.get_or_insert(error);
            }
        }
    }
    if displays.is_empty() {
        return Err(first_error.unwrap_or_else(|| Error::Platform("no usable displays".into())));
    }
    Ok(displays)
}

fn dictionary_get(dictionary: &CFDictionary, name: &str) -> Option<CFType> {
    let name = CFString::new(name);
    let value = dictionary.find(name.as_CFTypeRef())?;
    // SAFETY: CGWindow dictionaries use CF objects for all values; retain the lookup.
    Some(unsafe { CFType::wrap_under_get_rule(*value) })
}

fn dictionary_number(dictionary: &CFDictionary, name: &str) -> Option<f64> {
    dictionary_get(dictionary, name)?
        .downcast::<CFNumber>()?
        .to_f64()
}

pub(crate) fn list_windows() -> Result<Vec<WindowInfo>> {
    enumerate_windows(None)
}

pub(crate) fn enumerate_windows(exclude_pid: Option<u32>) -> Result<Vec<WindowInfo>> {
    let displays = displays()?;
    let access = permissions();
    let raw = window::copy_window_info(
        window::kCGWindowListOptionAll | window::kCGWindowListExcludeDesktopElements,
        0,
    )
    .ok_or_else(|| Error::Unavailable("Core Graphics window server".into()))?;
    // SAFETY: CGWindowListCopyWindowInfo always returns an array of CF dictionaries.
    let windows = unsafe { CFArray::<CFType>::wrap_under_get_rule(raw.as_concrete_TypeRef()) };
    let mut output = Vec::new();
    let mut foreground_seen = false;
    let foreground_pid = objc2_app_kit::NSWorkspace::sharedWorkspace()
        .frontmostApplication()
        .map(|app| app.processIdentifier() as u32);
    let mut apps = std::collections::HashMap::new();
    for value in windows.iter() {
        let Some(dictionary) = value.downcast::<CFDictionary>() else {
            continue;
        };
        if dictionary_number(&dictionary, "kCGWindowLayer") != Some(0.0)
            || dictionary_number(&dictionary, "kCGWindowAlpha").unwrap_or(1.0) == 0.0
        {
            continue;
        }
        let pid = dictionary_number(&dictionary, "kCGWindowOwnerPID").unwrap_or(0.0) as u32;
        if exclude_pid == Some(pid) {
            continue;
        }
        let Some(bounds) = dictionary_get(&dictionary, "kCGWindowBounds")
            .and_then(|v| v.downcast::<CFDictionary>())
        else {
            continue;
        };
        let bounds = LogicalRect {
            x: dictionary_number(&bounds, "X").unwrap_or(0.0),
            y: dictionary_number(&bounds, "Y").unwrap_or(0.0),
            width: dictionary_number(&bounds, "Width").unwrap_or(0.0),
            height: dictionary_number(&bounds, "Height").unwrap_or(0.0),
        };
        if bounds.width <= 0.0 || bounds.height <= 0.0 {
            continue;
        }
        let Some(pixel_bounds) = to_pixels(bounds, &displays) else {
            continue;
        };
        let onscreen = dictionary_get(&dictionary, "kCGWindowIsOnscreen")
            .as_ref()
            .and_then(cf_boolean)
            .unwrap_or(false);
        let mut minimized = onscreen.then_some(false);
        if access.accessibility == PermissionStatus::Granted {
            let app = apps.entry(pid).or_insert_with(|| {
                Element::application(pid)
                    .ok()
                    .and_then(|app| {
                        app.count("AXWindows")
                            .ok()
                            .and_then(|n| app.elements("AXWindows", n.min(10_000)).ok())
                    })
                    .unwrap_or_default()
            });
            let matching: Vec<_> = app
                .iter()
                .filter(|w| w.logical_bounds() == Some(bounds))
                .collect();
            if matching.len() == 1 {
                minimized = matching[0].boolean("AXMinimized");
            }
        }
        // Offscreen windows on other spaces, hidden applications and windows
        // that were never shown are not evidence of minimization. Retain only
        // positively minimized windows, which needs Accessibility.
        if !onscreen && minimized != Some(true) {
            continue;
        }
        let is_foreground = onscreen && foreground_pid == Some(pid) && !foreground_seen;
        foreground_seen |= is_foreground;
        output.push(WindowInfo {
            id: WindowId(dictionary_number(&dictionary, "kCGWindowNumber").unwrap_or(0.0) as u64),
            title: if access.screen_recording == PermissionStatus::Granted {
                dictionary_get(&dictionary, "kCGWindowName")
                    .as_ref()
                    .and_then(cf_text)
                    .unwrap_or_default()
            } else {
                String::new()
            },
            process_name: dictionary_get(&dictionary, "kCGWindowOwnerName")
                .as_ref()
                .and_then(cf_text)
                .unwrap_or_default(),
            pid,
            bounds: pixel_bounds,
            is_foreground,
            is_minimized: minimized,
        });
    }
    Ok(output)
}

pub(crate) struct Backend {
    store: TreeStore<Element>,
}

impl Backend {
    pub fn new() -> Result<Self> {
        if permissions().accessibility != PermissionStatus::Granted {
            return Err(Error::PermissionDenied("macOS accessibility"));
        }
        Ok(Self {
            store: TreeStore::default(),
        })
    }

    pub fn snapshot(&mut self, target: WindowTarget, options: SnapshotOptions) -> Result<Snapshot> {
        self.store.begin(options);
        if permissions().accessibility != PermissionStatus::Granted {
            return Err(Error::PermissionDenied("macOS accessibility"));
        }
        let window = resolve_window(target)?;
        let displays = displays()?;
        let app = Element::application(window.pid)?;
        let count = app.count("AXWindows")?;
        let windows = app.elements("AXWindows", count.min(10_000))?;
        let candidates: Vec<_> = windows
            .into_iter()
            .filter(|element| {
                element
                    .logical_bounds()
                    .and_then(|bounds| to_pixels(bounds, &displays))
                    == Some(window.bounds)
            })
            .collect();
        let root = if candidates.len() == 1 {
            candidates.into_iter().next()
        } else {
            let mut named = candidates.into_iter().filter(|element| {
                !window.title.is_empty()
                    && element.text("AXTitle").as_deref() == Some(window.title.as_str())
            });
            let first = named.next();
            if named.next().is_some() { None } else { first }
        }
        .ok_or_else(|| {
            Error::Unavailable(
                "could not uniquely match the Core Graphics window to its accessibility root"
                    .into(),
            )
        })?;
        let root = self.walk(root, 0, &displays, &mut Vec::new())?;
        Ok(Snapshot {
            window,
            root,
            truncated: self.store.truncated,
        })
    }

    fn walk(
        &mut self,
        element: Element,
        depth: usize,
        displays: &[DisplayGeometry],
        ancestors: &mut Vec<CFType>,
    ) -> Result<Node> {
        let role = normalize_role(&element.text("AXRole").unwrap_or_else(|| "unknown".into()));
        let name = element
            .text("AXTitle")
            .filter(|s| !s.is_empty())
            .or_else(|| element.text("AXDescription"))
            .unwrap_or_default();
        let mut node = Node::empty(role, name);
        node.automation_id = element
            .text("AXIdentifier")
            .or_else(|| element.text("AXDOMIdentifier"))
            .filter(|s| !s.is_empty());
        let protected = element
            .text("AXSubrole")
            .is_some_and(|s| s == "AXSecureTextField");
        if !protected {
            node.value = element.text("AXValue");
        }
        node.state = NodeState {
            enabled: element.boolean("AXEnabled"),
            focusable: element.settable("AXFocused").ok().flatten(),
            focused: element.boolean("AXFocused"),
            selected: element.boolean("AXSelected"),
            expanded: element.boolean("AXExpanded"),
            toggled: if matches!(node.role.as_str(), "check_box" | "switch" | "radio_button") {
                element.text("AXValue").and_then(|v| match v.as_str() {
                    "1" | "true" => Some(true),
                    "0" | "false" => Some(false),
                    _ => None,
                })
            } else {
                None
            },
        };
        node.bounds = element
            .logical_bounds()
            .and_then(|bounds| to_pixels(bounds, displays));
        let mut node = self.store.add(element.clone(), node);
        let count = match element.count("AXChildren") {
            Ok(count) => count,
            Err(error) => {
                tracing::debug!(%error, "accessibility children unavailable");
                self.store.truncated = true;
                return Ok(node);
            }
        };
        if count == 0 {
            return Ok(node);
        }
        if depth == self.store.options.max_depth || self.store.full() {
            self.store.truncated = true;
            return Ok(node);
        }
        let remaining = self.store.remaining();
        let children = element.elements("AXChildren", count.min(remaining))?;
        self.store.truncated |= count > children.len();
        ancestors.push(element.0);
        for child in children {
            if self.store.full() {
                self.store.truncated = true;
                break;
            }
            if ancestors.contains(&child.0) {
                self.store.truncated = true;
                continue;
            }
            match self.walk(child, depth + 1, displays, ancestors) {
                Ok(child) => node.children.push(child),
                Err(error) => {
                    tracing::debug!(%error, "accessibility child unavailable");
                    self.store.truncated = true;
                }
            }
        }
        ancestors.pop();
        Ok(node)
    }

    pub fn action(&mut self, id: ElementId, action: Action) -> Result<()> {
        let element = self.store.get(id)?;
        match action {
            Action::Invoke => element.perform("AXPress"),
            Action::SetValue(value) => element.set("AXValue", &CFString::new(&value)),
            Action::Focus => element.set("AXFocused", &CFBoolean::true_value()),
            Action::Toggle => {
                if !matches!(
                    element.text("AXRole").as_deref(),
                    Some("AXCheckBox" | "AXSwitch")
                ) {
                    return Err(Error::Unsupported("toggle pattern"));
                }
                element.perform("AXPress")
            }
            Action::Expand | Action::Collapse => {
                let expanded = matches!(action, Action::Expand);
                let name = if expanded { "AXExpand" } else { "AXCollapse" };
                if element.supports(name) {
                    element.perform(name)
                } else {
                    element.set("AXExpanded", &CFBoolean::from(expanded))
                }
            }
            Action::Select => element.set("AXSelected", &CFBoolean::true_value()),
            Action::ScrollIntoView => element.perform("AXScrollToVisible"),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn display_inventory_keeps_readable_geometries() {
        let geometry = DisplayGeometry {
            id: 2,
            points: LogicalRect {
                width: 1920.0,
                height: 1080.0,
                ..Default::default()
            },
            pixel_origin: (0, 0),
            scale: 2.0,
        };
        let displays = display_inventory([1, 2, 3], |id| {
            if u64::from(id) == geometry.id {
                Ok(geometry)
            } else {
                Err(Error::Platform("display mode unavailable".into()))
            }
        })
        .unwrap();
        assert_eq!(displays, [geometry]);
    }

    #[test]
    fn display_inventory_requires_readable_geometry() {
        let result = display_inventory([1, 2], |id| Err(Error::Platform(format!("display {id}"))));
        assert!(matches!(result, Err(Error::Platform(error)) if error == "display 1"));
        let result = display_inventory([], |_| unreachable!());
        assert!(matches!(result, Err(Error::Platform(error)) if error == "no usable displays"));
    }
}
