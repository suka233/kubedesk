//! USB HID usages and native physical key codes.
//!
//! HID values pack the page into bits 16..32 and the usage into bits 0..16,
//! matching Flutter physical keys. [`CODE_TABLE`] includes every code in the
//! W3C UI Events code recommendation, plus F13–F24 and common media extensions.
//! Codes without an assigned HID usage have `None`; no synthetic USB IDs are
//! invented. Native codes are absent where the platform has no equivalent.
//!
//! Several physical usages share a code or virtual key. Reverse single-value
//! lookups return the first (canonical) row; use the plural lookups to preserve
//! ambiguity. `Hiragana` and `Katakana` are legacy aliases of `Lang4` and `Lang3`.

/// A page-qualified USB HID usage, independent of the keyboard layout.
#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub struct HidUsage(pub u32);

impl HidUsage {
    /// Constructs a usage on an arbitrary USB page.
    pub const fn new(page: u16, usage: u16) -> Self {
        Self(((page as u32) << 16) | usage as u32)
    }

    /// Constructs a keyboard/keypad page (0x07) usage.
    pub const fn keyboard(usage: u16) -> Self {
        Self::new(0x07, usage)
    }

    /// Constructs a consumer page (0x0c) usage.
    pub const fn consumer(usage: u16) -> Self {
        Self::new(0x0c, usage)
    }

    /// Returns the USB usage page.
    pub const fn page(self) -> u16 {
        (self.0 >> 16) as u16
    }

    /// Returns the usage within its page.
    pub const fn usage(self) -> u16 {
        self.0 as u16
    }

    /// Returns whether this is one of the eight keyboard modifiers.
    pub const fn is_modifier(self) -> bool {
        self.0 >= 0x0700e0 && self.0 <= 0x0700e7
    }
}

/// Prefix used by a Windows set-1 scan code.
#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
pub enum ScanPrefix {
    /// Ordinary one-byte make code.
    None,
    /// Extended key, sent with `KEYEVENTF_EXTENDEDKEY`.
    E0,
    /// Pause sequence; SendInput requires the special virtual-key path.
    E1,
}

/// A Windows set-1 make code, including its extended-key identity.
#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
pub struct WindowsScanCode {
    /// The make code, without the prefix or break bit.
    pub code: u8,
    /// The prefix, which distinguishes keys such as Enter and NumpadEnter.
    pub prefix: ScanPrefix,
}

/// One standard code and its available platform equivalents.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct KeyMapping {
    /// W3C `KeyboardEvent.code` value (case sensitive).
    pub code: &'static str,
    /// Physical USB usage, if one is assigned.
    pub hid: Option<HidUsage>,
    /// macOS `kVK_*` virtual key code.
    pub macos: Option<u16>,
    /// Windows set-1 scan code.
    pub windows_scan: Option<WindowsScanCode>,
    /// Windows virtual key on a US keyboard (OEM keys are layout dependent).
    pub windows_vk: Option<u16>,
    /// Linux evdev key code, without the XKB offset of eight.
    pub evdev: Option<u16>,
}

const fn row(code: &'static str, hid: u32, mac: u16, scan: u16, vk: u16, evdev: u16) -> KeyMapping {
    KeyMapping {
        code,
        hid: if hid == 0 { None } else { Some(HidUsage(hid)) },
        macos: if mac == 0xffff { None } else { Some(mac) },
        windows_scan: if scan == 0 {
            None
        } else {
            Some(WindowsScanCode {
                code: scan as u8,
                prefix: match scan >> 8 {
                    0xe0 => ScanPrefix::E0,
                    0xe1 => ScanPrefix::E1,
                    _ => ScanPrefix::None,
                },
            })
        },
        windows_vk: if vk == 0 { None } else { Some(vk) },
        evdev: if evdev == 0 { None } else { Some(evdev) },
    }
}

mod data;
pub use data::CODE_TABLE;

/// Looks up a code string, including legacy aliases and unassigned codes.
pub fn mapping_from_code(code: &str) -> Option<&'static KeyMapping> {
    CODE_TABLE.iter().find(|entry| entry.code == code)
}

/// Returns the canonical row for a USB usage.
pub fn mapping_from_hid(hid: HidUsage) -> Option<&'static KeyMapping> {
    CODE_TABLE.iter().find(|entry| entry.hid == Some(hid))
}

/// Converts a code to its USB usage; unassigned and unknown codes return `None`.
pub fn code_to_hid(code: &str) -> Option<HidUsage> {
    mapping_from_code(code)?.hid
}

/// Converts a USB usage to its canonical W3C code.
pub fn hid_to_code(hid: HidUsage) -> Option<&'static str> {
    Some(mapping_from_hid(hid)?.code)
}

/// Returns a native macOS key code, when the physical key exists there.
pub fn hid_to_macos(hid: HidUsage) -> Option<u16> {
    mapping_from_hid(hid)?.macos
}

/// Returns a Windows set-1 scan code, including E0/E1 information.
pub fn hid_to_windows_scan(hid: HidUsage) -> Option<WindowsScanCode> {
    mapping_from_hid(hid)?.windows_scan
}

/// Returns the Windows virtual key for a US keyboard layout.
pub fn hid_to_windows_vk(hid: HidUsage) -> Option<u16> {
    mapping_from_hid(hid)?.windows_vk
}

/// Returns a Linux evdev key code.
pub fn hid_to_evdev(hid: HidUsage) -> Option<u16> {
    mapping_from_hid(hid)?.evdev
}

fn matching_hids(predicate: impl Fn(&KeyMapping) -> bool) -> impl Iterator<Item = HidUsage> {
    CODE_TABLE
        .iter()
        .filter(move |row| {
            predicate(row)
                && row.hid.is_some_and(|hid| {
                    mapping_from_hid(hid).is_some_and(|canonical| canonical.code == row.code)
                })
        })
        .filter_map(|row| row.hid)
}

/// Returns every usage sharing this macOS key code, in canonical order.
pub fn hids_from_macos(code: u16) -> impl Iterator<Item = HidUsage> {
    matching_hids(move |row| row.macos == Some(code))
}

/// Returns every usage sharing this Windows scan code, in canonical order.
pub fn hids_from_windows_scan(code: WindowsScanCode) -> impl Iterator<Item = HidUsage> {
    matching_hids(move |row| row.windows_scan == Some(code))
}

/// Returns every usage sharing this Windows virtual key, in canonical order.
pub fn hids_from_windows_vk(code: u16) -> impl Iterator<Item = HidUsage> {
    matching_hids(move |row| row.windows_vk == Some(code))
}

/// Returns every usage sharing this Linux evdev code, in canonical order.
pub fn hids_from_evdev(code: u16) -> impl Iterator<Item = HidUsage> {
    matching_hids(move |row| row.evdev == Some(code))
}

/// Returns the canonical USB usage for a macOS virtual key code.
pub fn macos_to_hid(code: u16) -> Option<HidUsage> {
    hids_from_macos(code).next()
}

/// Returns the canonical USB usage for a Windows scan code.
pub fn windows_scan_to_hid(code: WindowsScanCode) -> Option<HidUsage> {
    hids_from_windows_scan(code).next()
}

/// Returns the canonical USB usage for a Windows virtual key.
pub fn windows_vk_to_hid(code: u16) -> Option<HidUsage> {
    hids_from_windows_vk(code).next()
}

/// Returns the canonical USB usage for a Linux evdev code.
pub fn evdev_to_hid(code: u16) -> Option<HidUsage> {
    hids_from_evdev(code).next()
}
