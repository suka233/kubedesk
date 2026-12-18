#![allow(non_upper_case_globals)]

use crate::{tree::TreeStore, *};
use ::windows::{
    Win32::{
        Foundation::{CloseHandle, E_ACCESSDENIED, E_NOINTERFACE, HWND, LPARAM, RECT},
        Graphics::Dwm::{DWMWA_CLOAKED, DWMWA_EXTENDED_FRAME_BOUNDS, DwmGetWindowAttribute},
        System::{
            Com::{
                CLSCTX_INPROC_SERVER, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx,
                CoUninitialize,
            },
            Threading::{
                OpenProcess, PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION,
                QueryFullProcessImageNameW,
            },
        },
        UI::{
            Accessibility::*,
            HiDpi::{
                DPI_AWARENESS_CONTEXT, DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2,
                SetThreadDpiAwarenessContext,
            },
            WindowsAndMessaging::*,
        },
    },
    core::{BSTR, Interface, PWSTR},
};

mod input;
pub(crate) use input::watch_input;
pub(crate) mod workspace;

fn native_error(error: ::windows::core::Error) -> Error {
    if error.code() == E_ACCESSDENIED {
        Error::PermissionDenied("Windows desktop or integrity level")
    } else if error.code().0 as u32 == UIA_E_ELEMENTNOTAVAILABLE {
        Error::StaleElement
    } else {
        platform_error(error)
    }
}

fn pattern_error(error: ::windows::core::Error) -> Error {
    if error.code() == E_NOINTERFACE || error.code().0 as u32 == UIA_E_NOTSUPPORTED {
        Error::Unsupported("UI Automation pattern")
    } else {
        native_error(error)
    }
}

pub(crate) fn permissions() -> Permissions {
    Permissions {
        accessibility: PermissionStatus::NotRequired,
        input_monitoring: PermissionStatus::NotRequired,
        screen_recording: PermissionStatus::NotRequired,
    }
}

/// Use physical coordinates on this thread without changing the host process's DPI policy.
struct DpiGuard(DPI_AWARENESS_CONTEXT);
impl DpiGuard {
    fn enter() -> Result<Self> {
        // SAFETY: The context is valid on supported Windows versions; restored on drop.
        let previous =
            unsafe { SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) };
        if previous.0.is_null() {
            return Err(native_error(::windows::core::Error::from_thread()));
        }
        Ok(Self(previous))
    }
}
impl Drop for DpiGuard {
    fn drop(&mut self) {
        // SAFETY: The guard never leaves its creating thread and restores that thread's policy.
        unsafe {
            SetThreadDpiAwarenessContext(self.0);
        }
    }
}

fn pixel_bounds(rect: RECT) -> PixelBounds {
    PixelBounds {
        rect: Rect {
            x: rect.left,
            y: rect.top,
            width: (i64::from(rect.right) - i64::from(rect.left)).max(0) as u32,
            height: (i64::from(rect.bottom) - i64::from(rect.top)).max(0) as u32,
        },
        display_id: None,
    }
}

fn cached_children(element: &IUIAutomationElement) -> Result<Option<IUIAutomationElementArray>> {
    let mut children = std::ptr::null_mut();
    // SAFETY: This is the same call as GetCachedChildren, but its documented
    // S_OK/null result for a leaf must remain optional. The generated non-null
    // interface wrapper would turn it into E_POINTER and lose the leaf node.
    unsafe {
        (Interface::vtable(element).GetCachedChildren)(Interface::as_raw(element), &mut children)
            .ok()
            .map_err(native_error)?;
        Ok((!children.is_null()).then(|| IUIAutomationElementArray::from_raw(children)))
    }
}

fn process_name(pid: u32) -> String {
    // SAFETY: Only query access is requested; pid comes from the window system.
    let Ok(process) = (unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) })
    else {
        return String::new();
    };
    let mut name = vec![0; 32_768];
    let mut length = name.len() as u32;
    // SAFETY: The output slice holds length UTF-16 units and process is live.
    let result = unsafe {
        QueryFullProcessImageNameW(
            process,
            PROCESS_NAME_WIN32,
            PWSTR(name.as_mut_ptr()),
            &mut length,
        )
    };
    // SAFETY: This is the unique owned process handle returned by OpenProcess.
    let _ = unsafe { CloseHandle(process) };
    if result.is_err() {
        return String::new();
    }
    String::from_utf16_lossy(&name[..length as usize])
        .rsplit(['\\', '/'])
        .next()
        .unwrap_or_default()
        .to_owned()
}

struct Enumeration {
    windows: Vec<WindowInfo>,
    foreground: HWND,
    list: WindowList,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum WindowList {
    All,
    Workspace,
    Shareable,
}

unsafe extern "system" fn enum_window(hwnd: HWND, data: LPARAM) -> ::windows::core::BOOL {
    // SAFETY: EnumWindows supplies a live top-level HWND and the caller's context pointer.
    unsafe {
        if !IsWindowVisible(hwnd).as_bool() {
            return true.into();
        }
        let enumeration = &mut *(data.0 as *mut Enumeration);
        let mut pid = 0;
        GetWindowThreadProcessId(hwnd, Some(&mut pid));
        if enumeration.list != WindowList::All {
            if (enumeration.list == WindowList::Workspace && pid == std::process::id())
                || hwnd == GetShellWindow()
            {
                return true.into();
            }
            let mut class = [0; 256];
            let length = GetClassNameW(hwnd, &mut class).max(0) as usize;
            if crate::workspace::shell_window_class(&String::from_utf16_lossy(&class[..length])) {
                return true.into();
            }
        }
        if enumeration.list == WindowList::Shareable
            && GetWindowLongW(hwnd, GWL_EXSTYLE) as u32 & WS_EX_TOOLWINDOW.0 != 0
        {
            return true.into();
        }
        let mut cloaked = 0_u32;
        let _ = DwmGetWindowAttribute(
            hwnd,
            DWMWA_CLOAKED,
            (&mut cloaked as *mut u32).cast(),
            size_of::<u32>() as u32,
        );
        if cloaked != 0 {
            return true.into();
        }
        let mut bounds = RECT::default();
        if DwmGetWindowAttribute(
            hwnd,
            DWMWA_EXTENDED_FRAME_BOUNDS,
            (&mut bounds as *mut RECT).cast(),
            size_of::<RECT>() as u32,
        )
        .is_err()
            && GetWindowRect(hwnd, &mut bounds).is_err()
        {
            return true.into();
        }
        let mut title = vec![0; (GetWindowTextLengthW(hwnd).max(0) as usize + 1).min(32_768)];
        let length = GetWindowTextW(hwnd, &mut title).max(0) as usize;
        enumeration.windows.push(WindowInfo {
            id: WindowId(hwnd.0 as usize as u64),
            title: String::from_utf16_lossy(&title[..length]),
            process_name: process_name(pid),
            pid,
            bounds: pixel_bounds(bounds),
            is_foreground: enumeration.foreground == hwnd,
            is_minimized: Some(IsIconic(hwnd).as_bool()),
        });
    }
    true.into()
}

pub(crate) fn list_windows() -> Result<Vec<WindowInfo>> {
    enumerate_windows(WindowList::All)
}

pub(crate) fn enumerate_windows(list: WindowList) -> Result<Vec<WindowInfo>> {
    let _dpi = DpiGuard::enter()?;
    // SAFETY: The foreground HWND is observed once for a consistent foreground flag.
    let mut enumeration = Enumeration {
        windows: Vec::new(),
        foreground: unsafe { GetForegroundWindow() },
        list,
    };
    // SAFETY: EnumWindows calls synchronously; the context remains uniquely borrowed.
    unsafe {
        EnumWindows(
            Some(enum_window),
            LPARAM((&mut enumeration as *mut Enumeration) as isize),
        )
    }
    .map_err(native_error)?;
    Ok(enumeration.windows)
}

struct ComGuard;
impl Drop for ComGuard {
    fn drop(&mut self) {
        // SAFETY: Initialized once on the dedicated MTA worker; all COM objects dropped first.
        unsafe {
            CoUninitialize();
        }
    }
}

pub(crate) struct Backend {
    store: TreeStore<IUIAutomationElement>,
    automation: IUIAutomation,
    cache: IUIAutomationCacheRequest,
    _com: ComGuard,
    _dpi: DpiGuard,
}

impl Backend {
    pub fn new() -> Result<Self> {
        let dpi = DpiGuard::enter()?;
        // SAFETY: The worker is newly created, has no UI, and owns all UIA references.
        unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) }
            .ok()
            .map_err(native_error)?;
        let com = ComGuard;
        // SAFETY: In-process UIA creation follows COM initialization on this worker.
        let automation: IUIAutomation =
            unsafe { CoCreateInstance(&CUIAutomation8, None, CLSCTX_INPROC_SERVER) }
                .map_err(native_error)?;
        let version2: IUIAutomation2 = automation.cast().map_err(native_error)?;
        // SAFETY: All calls stay on the MTA. Cache properties and patterns are valid UIA IDs.
        let cache = unsafe {
            version2.SetConnectionTimeout(2_000).map_err(native_error)?;
            version2
                .SetTransactionTimeout(5_000)
                .map_err(native_error)?;
            let cache = automation.CreateCacheRequest().map_err(native_error)?;
            cache
                .SetTreeScope(TreeScope_Subtree)
                .map_err(native_error)?;
            cache
                .SetTreeFilter(&automation.RawViewCondition().map_err(native_error)?)
                .map_err(native_error)?;
            cache
                .SetAutomationElementMode(AutomationElementMode_Full)
                .map_err(native_error)?;
            for property in [
                UIA_ControlTypePropertyId,
                UIA_NamePropertyId,
                UIA_AutomationIdPropertyId,
                UIA_BoundingRectanglePropertyId,
                UIA_IsEnabledPropertyId,
                UIA_IsKeyboardFocusablePropertyId,
                UIA_HasKeyboardFocusPropertyId,
                UIA_IsPasswordPropertyId,
                UIA_ValueValuePropertyId,
                UIA_ToggleToggleStatePropertyId,
                UIA_SelectionItemIsSelectedPropertyId,
                UIA_ExpandCollapseExpandCollapseStatePropertyId,
            ] {
                cache.AddProperty(property).map_err(native_error)?;
            }
            for pattern in [
                UIA_InvokePatternId,
                UIA_ValuePatternId,
                UIA_TogglePatternId,
                UIA_ExpandCollapsePatternId,
                UIA_SelectionItemPatternId,
                UIA_ScrollItemPatternId,
            ] {
                cache.AddPattern(pattern).map_err(native_error)?;
            }
            cache
        };
        Ok(Self {
            store: TreeStore::default(),
            automation,
            cache,
            _com: com,
            _dpi: dpi,
        })
    }

    pub fn snapshot(&mut self, target: WindowTarget, options: SnapshotOptions) -> Result<Snapshot> {
        self.store.begin(options);
        let window = resolve_window(target)?;
        let hwnd = HWND(window.id.0 as usize as *mut _);
        // SAFETY: Window enumeration supplies the native HWND. UIA validates its lifetime.
        // A single cache request fetches properties for the subtree, avoiding
        // per-property IPC. Limits bound the returned tree, not provider-side caching.
        let root = unsafe {
            self.automation
                .ElementFromHandleBuildCache(hwnd, &self.cache)
        }
        .map_err(native_error)?;
        let root = self.walk(root, 0)?;
        Ok(Snapshot {
            window,
            root,
            truncated: self.store.truncated,
        })
    }

    fn walk(&mut self, element: IUIAutomationElement, depth: usize) -> Result<Node> {
        // SAFETY: element and all cached pattern objects were acquired on this MTA.
        unsafe {
            let mut node = Node::empty(
                role(element.CachedControlType().map_err(native_error)?).into(),
                element.CachedName().map_err(native_error)?.to_string(),
            );
            node.automation_id = element
                .CachedAutomationId()
                .ok()
                .map(|v| v.to_string())
                .filter(|v| !v.is_empty());
            node.bounds = element.CachedBoundingRectangle().ok().map(pixel_bounds);
            node.state.enabled = element.CachedIsEnabled().ok().map(|v| v.as_bool());
            node.state.focusable = element
                .CachedIsKeyboardFocusable()
                .ok()
                .map(|v| v.as_bool());
            node.state.focused = element.CachedHasKeyboardFocus().ok().map(|v| v.as_bool());
            if element.CachedIsPassword().is_ok_and(|v| !v.as_bool()) {
                node.value = element
                    .GetCachedPatternAs::<IUIAutomationValuePattern>(UIA_ValuePatternId)
                    .ok()
                    .and_then(|pattern| pattern.CachedValue().ok())
                    .map(|v| v.to_string());
            }
            node.state.selected = element
                .GetCachedPatternAs::<IUIAutomationSelectionItemPattern>(UIA_SelectionItemPatternId)
                .ok()
                .and_then(|pattern| pattern.CachedIsSelected().ok())
                .map(|v| v.as_bool());
            node.state.toggled = element
                .GetCachedPatternAs::<IUIAutomationTogglePattern>(UIA_TogglePatternId)
                .ok()
                .and_then(|pattern| pattern.CachedToggleState().ok())
                .and_then(|state| match state {
                    ToggleState_On => Some(true),
                    ToggleState_Off => Some(false),
                    _ => None,
                });
            node.state.expanded = element
                .GetCachedPatternAs::<IUIAutomationExpandCollapsePattern>(
                    UIA_ExpandCollapsePatternId,
                )
                .ok()
                .and_then(|pattern| pattern.CachedExpandCollapseState().ok())
                .and_then(|state| match state {
                    ExpandCollapseState_Expanded | ExpandCollapseState_PartiallyExpanded => {
                        Some(true)
                    }
                    ExpandCollapseState_Collapsed => Some(false),
                    _ => None,
                });
            let mut node = self.store.add(element.clone(), node);
            let children = match cached_children(&element) {
                Ok(Some(children)) => children,
                Ok(None) => return Ok(node),
                Err(error) => {
                    tracing::debug!(%error, "cached accessibility children unavailable");
                    self.store.truncated = true;
                    return Ok(node);
                }
            };
            let count = children.Length().map_err(native_error)?;
            if count == 0 {
                return Ok(node);
            }
            if depth == self.store.options.max_depth || self.store.full() {
                self.store.truncated = true;
                return Ok(node);
            }
            for index in 0..count {
                if self.store.full() {
                    self.store.truncated = true;
                    break;
                }
                match children
                    .GetElement(index)
                    .map_err(native_error)
                    .and_then(|child| self.walk(child, depth + 1))
                {
                    Ok(child) => node.children.push(child),
                    Err(error) => {
                        tracing::debug!(%error, "cached accessibility child unavailable");
                        self.store.truncated = true;
                    }
                }
            }
            Ok(node)
        }
    }

    pub fn action(&mut self, id: ElementId, action: Action) -> Result<()> {
        let element = self.store.get(id)?;
        // SAFETY: Full native element references are retained in this MTA until
        // the next snapshot. Actions use current patterns to detect stale controls.
        unsafe {
            match action {
                Action::Invoke => element
                    .GetCurrentPatternAs::<IUIAutomationInvokePattern>(UIA_InvokePatternId)
                    .map_err(pattern_error)?
                    .Invoke(),
                Action::SetValue(value) => element
                    .GetCurrentPatternAs::<IUIAutomationValuePattern>(UIA_ValuePatternId)
                    .map_err(pattern_error)?
                    .SetValue(&BSTR::from(value)),
                Action::Focus => element.SetFocus(),
                Action::Toggle => element
                    .GetCurrentPatternAs::<IUIAutomationTogglePattern>(UIA_TogglePatternId)
                    .map_err(pattern_error)?
                    .Toggle(),
                Action::Expand => element
                    .GetCurrentPatternAs::<IUIAutomationExpandCollapsePattern>(
                        UIA_ExpandCollapsePatternId,
                    )
                    .map_err(pattern_error)?
                    .Expand(),
                Action::Collapse => element
                    .GetCurrentPatternAs::<IUIAutomationExpandCollapsePattern>(
                        UIA_ExpandCollapsePatternId,
                    )
                    .map_err(pattern_error)?
                    .Collapse(),
                Action::Select => element
                    .GetCurrentPatternAs::<IUIAutomationSelectionItemPattern>(
                        UIA_SelectionItemPatternId,
                    )
                    .map_err(pattern_error)?
                    .Select(),
                Action::ScrollIntoView => element
                    .GetCurrentPatternAs::<IUIAutomationScrollItemPattern>(UIA_ScrollItemPatternId)
                    .map_err(pattern_error)?
                    .ScrollIntoView(),
            }
            .map_err(native_error)
        }
    }
}

fn role(control: UIA_CONTROLTYPE_ID) -> &'static str {
    match control {
        UIA_ButtonControlTypeId => "button",
        UIA_CheckBoxControlTypeId => "check_box",
        UIA_EditControlTypeId => "text_field",
        UIA_TextControlTypeId => "text",
        UIA_WindowControlTypeId => "window",
        UIA_PaneControlTypeId => "pane",
        UIA_MenuControlTypeId => "menu",
        UIA_MenuBarControlTypeId => "menu_bar",
        UIA_MenuItemControlTypeId => "menu_item",
        UIA_ListControlTypeId => "list",
        UIA_ListItemControlTypeId => "list_item",
        UIA_TreeControlTypeId => "tree",
        UIA_TreeItemControlTypeId => "tree_item",
        UIA_ComboBoxControlTypeId => "combo_box",
        UIA_RadioButtonControlTypeId => "radio_button",
        UIA_TabControlTypeId => "tab",
        UIA_TabItemControlTypeId => "tab_item",
        UIA_GroupControlTypeId => "group",
        UIA_ImageControlTypeId => "image",
        UIA_HyperlinkControlTypeId => "link",
        UIA_DocumentControlTypeId => "document",
        UIA_DataGridControlTypeId => "data_grid",
        UIA_DataItemControlTypeId => "data_item",
        UIA_ScrollBarControlTypeId => "scroll_bar",
        UIA_SliderControlTypeId => "slider",
        UIA_SpinnerControlTypeId => "spinner",
        UIA_ProgressBarControlTypeId => "progress_bar",
        UIA_ToolBarControlTypeId => "tool_bar",
        UIA_ToolTipControlTypeId => "tool_tip",
        UIA_StatusBarControlTypeId => "status_bar",
        UIA_TableControlTypeId => "table",
        UIA_HeaderControlTypeId => "header",
        UIA_HeaderItemControlTypeId => "header_item",
        UIA_TitleBarControlTypeId => "title_bar",
        UIA_SeparatorControlTypeId => "separator",
        UIA_CustomControlTypeId => "custom",
        _ => "unknown",
    }
}
