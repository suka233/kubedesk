use std::{cell::Cell, ptr, time::Instant};

use windows_sys::Win32::{
    Foundation::*,
    System::{LibraryLoader::GetModuleHandleW, SystemServices::SS_ICON},
    UI::{
        Input::KeyboardAndMouse::{EnableWindow, IsWindowEnabled, SetFocus},
        WindowsAndMessaging::*,
    },
};

use super::wide;
use crate::native_text::Language;

const WARNING_ICON: i32 = 10;
const MESSAGE: i32 = 11;
const COUNTDOWN_TIMER: usize = 1;

// A standard Win32 dialog template uses UTF-16 strings and aligns each control to a DWORD.
#[repr(C, align(4))]
struct Control {
    header: DLGITEMTEMPLATE,
    class: [u16; 2],
    title: u16,
    creation_data: u16,
}

impl Control {
    const fn new(id: i32, class: u16, style: u32, [x, y, cx, cy]: [i16; 4]) -> Self {
        Self {
            header: DLGITEMTEMPLATE {
                style: WS_CHILD | WS_VISIBLE | style,
                dwExtendedStyle: 0,
                x,
                y,
                cx,
                cy,
                id: id as u16,
            },
            class: [0xffff, class],
            title: 0,
            creation_data: 0,
        }
    }
}

#[repr(C, align(4))]
struct DialogTemplate {
    header: DLGTEMPLATE,
    menu: u16,
    class: u16,
    title: u16,
    point_size: u16,
    font: [u16; 9],
    controls: [Control; 4],
}

const BUTTON_CLASS: u16 = 0x80;
const EDIT_CLASS: u16 = 0x81;
const STATIC_CLASS: u16 = 0x82;
static TEMPLATE: DialogTemplate = DialogTemplate {
    header: DLGTEMPLATE {
        style: WS_POPUP
            | WS_CAPTION
            | WS_SYSMENU
            | (DS_CENTER | DS_MODALFRAME | DS_SETFONT | DS_SETFOREGROUND) as u32,
        dwExtendedStyle: WS_EX_TOPMOST,
        cdit: 4,
        x: 0,
        y: 0,
        cx: 304,
        cy: 211,
    },
    menu: 0,
    class: 0,
    title: 0,
    point_size: 9,
    font: [83, 101, 103, 111, 101, 32, 85, 73, 0], // Segoe UI
    controls: [
        Control::new(WARNING_ICON, STATIC_CLASS, SS_ICON, [10, 10, 22, 22]),
        Control::new(
            MESSAGE,
            EDIT_CLASS,
            WS_TABSTOP | WS_VSCROLL | (ES_MULTILINE | ES_READONLY | ES_AUTOVSCROLL) as u32,
            [38, 10, 256, 167],
        ),
        Control::new(
            IDOK,
            BUTTON_CLASS,
            WS_TABSTOP | WS_DISABLED,
            [156, 187, 66, 14],
        ),
        Control::new(
            IDCANCEL,
            BUTTON_CLASS,
            WS_TABSTOP | BS_DEFPUSHBUTTON as u32,
            [228, 187, 66, 14],
        ),
    ],
};

struct Dialog {
    language: Language,
    message: Vec<u16>,
    started_at: Cell<Option<Instant>>,
    elapsed_secs: Cell<u64>,
}

pub(super) fn approve(owner: HWND, message: &str, language: Language) -> bool {
    let dialog = Dialog {
        language,
        message: wide(&message.replace('\n', "\r\n")),
        started_at: Cell::new(None),
        elapsed_secs: Cell::new(0),
    };
    // SAFETY: the template is static and the dialog procedure borrows dialog only
    // for the duration of this synchronous call on the owner's GUI thread.
    unsafe {
        DialogBoxIndirectParamW(
            GetModuleHandleW(ptr::null()),
            (&raw const TEMPLATE).cast(),
            owner,
            Some(dialog_proc),
            &raw const dialog as LPARAM,
        ) == IDOK as isize
    }
}

unsafe extern "system" fn dialog_proc(
    window: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> isize {
    // SAFETY: WM_INITDIALOG carries the live Dialog pointer from approve. Win32
    // calls this procedure on the owning thread until the modal call returns.
    unsafe {
        if message == WM_INITDIALOG {
            SetWindowLongPtrW(window, GWLP_USERDATA, lparam);
        }
        let Some(dialog) = (GetWindowLongPtrW(window, GWLP_USERDATA) as *const Dialog).as_ref()
        else {
            return 0;
        };
        match message {
            WM_INITDIALOG => {
                let (_, label) = dialog.language.approval_button(0);
                SetWindowTextW(window, wide(kd_core::build_config().product_name).as_ptr());
                SetDlgItemTextW(window, MESSAGE, dialog.message.as_ptr());
                SetDlgItemTextW(window, IDOK, wide(&label).as_ptr());
                SetDlgItemTextW(window, IDCANCEL, wide(dialog.language.deny()).as_ptr());
                let icon = LoadIconW(ptr::null_mut(), IDI_WARNING);
                SendDlgItemMessageW(window, WARNING_ICON, STM_SETICON, icon as WPARAM, 0);
                if SetTimer(window, COUNTDOWN_TIMER, 100, None) == 0 {
                    EndDialog(window, IDCANCEL as isize);
                } else {
                    SetFocus(GetDlgItem(window, IDCANCEL));
                }
                0
            }
            WM_TIMER if wparam == COUNTDOWN_TIMER => {
                // Start after initial display and measure elapsed time, even if timer
                // messages arrive late.
                let started_at = dialog.started_at.get().unwrap_or_else(|| {
                    let now = Instant::now();
                    dialog.started_at.set(Some(now));
                    now
                });
                let elapsed = started_at.elapsed().as_secs();
                if elapsed != dialog.elapsed_secs.replace(elapsed) {
                    let (enabled, label) = dialog.language.approval_button(elapsed);
                    SetDlgItemTextW(window, IDOK, wide(&label).as_ptr());
                    if enabled {
                        EnableWindow(GetDlgItem(window, IDOK), 1);
                        KillTimer(window, COUNTDOWN_TIMER);
                    }
                }
                1
            }
            WM_COMMAND if (wparam & 0xffff) as i32 == IDOK => {
                if IsWindowEnabled(GetDlgItem(window, IDOK)) != 0 {
                    EndDialog(window, IDOK as isize);
                }
                1
            }
            WM_CLOSE => {
                EndDialog(window, IDCANCEL as isize);
                1
            }
            WM_COMMAND if (wparam & 0xffff) as i32 == IDCANCEL => {
                EndDialog(window, IDCANCEL as isize);
                1
            }
            _ => 0,
        }
    }
}
