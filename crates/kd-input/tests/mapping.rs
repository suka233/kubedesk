use std::collections::HashSet;

use kd_input::{HidUsage, mapping::*};

#[test]
fn includes_the_complete_standard_code_vocabulary() {
    let standard: Vec<_> = include_str!("standard_codes.txt").lines().collect();
    assert_eq!(standard.len(), 172);
    for code in standard {
        assert!(
            mapping_from_code(code).is_some(),
            "missing standard code: {code}"
        );
    }
    for unassigned in [
        "Hyper",
        "Super",
        "Turbo",
        "FnLock",
        "Suspend",
        "Resume",
        "Unidentified",
    ] {
        assert_eq!(code_to_hid(unassigned), None, "must not invent a USB usage");
    }
    assert_eq!(code_to_hid("keyA"), None);
    assert_eq!(code_to_hid(""), None);
    assert_eq!(hid_to_code(HidUsage::keyboard(0xffff)), None);
    assert_eq!(macos_to_hid(0xffff), None);
    assert_eq!(evdev_to_hid(0), None);
    assert_eq!(windows_vk_to_hid(0), None);
}

#[test]
fn hid_and_code_roundtrips_have_explicit_canonical_aliases() {
    let mut usages = HashSet::new();
    for entry in CODE_TABLE {
        let Some(hid) = entry.hid else {
            continue;
        };
        if !usages.insert(hid) {
            continue;
        }
        let code = hid_to_code(hid).expect("known usage");
        let canonical = code_to_hid(code).expect("code with usage");
        assert_eq!(hid_to_code(canonical), Some(code));
        if canonical != hid {
            assert!(matches!(
                hid.0,
                0x070032 | 0x07007f..=0x070081 | 0x010081 | 0x0700cc
            ));
        }
    }
    assert_eq!(code_to_hid("Hiragana"), code_to_hid("Lang4"));
    assert_eq!(code_to_hid("Katakana"), code_to_hid("Lang3"));
    assert_eq!(hid_to_code(HidUsage::consumer(0xe9)), Some("AudioVolumeUp"));
    assert_eq!(hid_to_code(HidUsage::keyboard(0x80)), Some("AudioVolumeUp"));
}

#[test]
fn native_roundtrips_preserve_every_candidate() {
    for row in CODE_TABLE {
        let Some(hid) = row.hid else {
            continue;
        };
        if let Some(code) = row.macos {
            assert!(
                hids_from_macos(code).any(|candidate| candidate == hid),
                "macOS {}",
                row.code
            );
            assert_eq!(
                hid_to_macos(macos_to_hid(code).expect("reverse")),
                Some(code)
            );
        }
        if let Some(code) = row.windows_scan {
            assert!(
                hids_from_windows_scan(code).any(|candidate| candidate == hid),
                "Windows scan {}",
                row.code
            );
            assert_eq!(
                hid_to_windows_scan(windows_scan_to_hid(code).expect("reverse")),
                Some(code)
            );
        }
        if let Some(code) = row.windows_vk {
            assert!(
                hids_from_windows_vk(code).any(|candidate| candidate == hid),
                "Windows VK {}",
                row.code
            );
            assert_eq!(
                hid_to_windows_vk(windows_vk_to_hid(code).expect("reverse")),
                Some(code)
            );
        }
        if let Some(code) = row.evdev {
            assert!(
                hids_from_evdev(code).any(|candidate| candidate == hid),
                "evdev {}",
                row.code
            );
            assert_eq!(
                hid_to_evdev(evdev_to_hid(code).expect("reverse")),
                Some(code)
            );
        }
    }
    let enter_candidates: HashSet<_> = hids_from_windows_vk(0x0d).collect();
    assert_eq!(
        enter_candidates,
        HashSet::from([HidUsage::keyboard(0x28), HidUsage::keyboard(0x58)])
    );
    let volume_candidates: Vec<_> = hids_from_macos(0x48).collect();
    assert_eq!(
        volume_candidates,
        vec![HidUsage::consumer(0xe9), HidUsage::keyboard(0x80)]
    );
    assert_eq!(
        hids_from_macos(0x72).collect::<Vec<_>>(),
        vec![HidUsage::keyboard(0x49), HidUsage::keyboard(0x75)]
    );
    let f24 = WindowsScanCode {
        code: 0x76,
        prefix: ScanPrefix::None,
    };
    assert_eq!(
        hids_from_windows_scan(f24).collect::<Vec<_>>(),
        vec![HidUsage::keyboard(0x73), HidUsage::keyboard(0x94)]
    );
}

#[test]
fn all_letters_digits_and_function_keys_use_standard_usages() {
    for (offset, letter) in ('A'..='Z').enumerate() {
        assert_eq!(
            code_to_hid(&format!("Key{letter}")),
            Some(HidUsage::keyboard(4 + offset as u16))
        );
    }
    for digit in 0..=9 {
        let usage = if digit == 0 { 0x27 } else { 0x1d + digit };
        assert_eq!(
            code_to_hid(&format!("Digit{digit}")),
            Some(HidUsage::keyboard(usage))
        );
        assert_eq!(
            hid_to_windows_vk(HidUsage::keyboard(usage)),
            Some(0x30 + digit)
        );
    }
    let mac_fkeys = [
        0x7a, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6d, 0x67, 0x6f, 0x69, 0x6b, 0x71,
        0x6a, 0x40, 0x4f, 0x50, 0x5a,
    ];
    for number in 1..=24 {
        let usage = HidUsage::keyboard(if number <= 12 {
            0x39 + number
        } else {
            0x5b + number
        });
        assert_eq!(code_to_hid(&format!("F{number}")), Some(usage));
        assert_eq!(hid_to_windows_vk(usage), Some(0x6f + number));
        assert_eq!(
            hid_to_macos(usage),
            mac_fkeys.get(usize::from(number - 1)).copied()
        );
        assert!(hid_to_windows_scan(usage).is_some());
        assert!(hid_to_evdev(usage).is_some());
    }
}

#[test]
fn arrows_numpad_iso_and_asian_keys_have_known_native_values() {
    for (code, usage, mac, scan, prefix, evdev) in [
        ("KeyA", 4, Some(0), 0x1e, ScanPrefix::None, 30),
        ("ArrowUp", 0x52, Some(0x7e), 0x48, ScanPrefix::E0, 103),
        ("ArrowDown", 0x51, Some(0x7d), 0x50, ScanPrefix::E0, 108),
        ("ArrowLeft", 0x50, Some(0x7b), 0x4b, ScanPrefix::E0, 105),
        ("ArrowRight", 0x4f, Some(0x7c), 0x4d, ScanPrefix::E0, 106),
        ("NumpadEnter", 0x58, Some(0x4c), 0x1c, ScanPrefix::E0, 96),
        ("NumpadDivide", 0x54, Some(0x4b), 0x35, ScanPrefix::E0, 98),
        ("Numpad0", 0x62, Some(0x52), 0x52, ScanPrefix::None, 82),
        (
            "IntlBackslash",
            0x64,
            Some(0x0a),
            0x56,
            ScanPrefix::None,
            86,
        ),
        ("IntlRo", 0x87, Some(0x5e), 0x73, ScanPrefix::None, 89),
        ("IntlYen", 0x89, Some(0x5d), 0x7d, ScanPrefix::None, 124),
        ("KanaMode", 0x88, None, 0x70, ScanPrefix::None, 93),
        ("Convert", 0x8a, None, 0x79, ScanPrefix::None, 92),
        ("NonConvert", 0x8b, None, 0x7b, ScanPrefix::None, 94),
        ("Lang1", 0x90, Some(0x68), 0x72, ScanPrefix::None, 122),
        ("Lang2", 0x91, Some(0x66), 0x71, ScanPrefix::None, 123),
        ("Lang3", 0x92, None, 0x78, ScanPrefix::None, 90),
        ("Lang4", 0x93, None, 0x77, ScanPrefix::None, 91),
    ] {
        let hid = HidUsage::keyboard(usage);
        assert_eq!(code_to_hid(code), Some(hid));
        assert_eq!(hid_to_macos(hid), mac, "{code}");
        assert_eq!(
            hid_to_windows_scan(hid),
            Some(WindowsScanCode { code: scan, prefix }),
            "{code}"
        );
        assert_eq!(hid_to_evdev(hid), Some(evdev), "{code}");
    }
    assert_eq!(code_to_hid("Lang5"), Some(HidUsage::keyboard(0x94)));
    assert_eq!(hid_to_evdev(HidUsage::keyboard(0x94)), Some(85));
    assert_eq!(code_to_hid("NumpadStar"), Some(HidUsage::new(0x0b, 0xba)));
    assert_eq!(code_to_hid("NumpadHash"), Some(HidUsage::new(0x0b, 0xbb)));
    assert_ne!(code_to_hid("NumpadStar"), code_to_hid("NumpadMultiply"));
}

#[test]
fn modifiers_and_extended_key_pairs_stay_distinct() {
    let names = [
        "ControlLeft",
        "ShiftLeft",
        "AltLeft",
        "MetaLeft",
        "ControlRight",
        "ShiftRight",
        "AltRight",
        "MetaRight",
    ];
    for (index, name) in names.iter().enumerate() {
        let hid = HidUsage::keyboard(0xe0 + index as u16);
        assert_eq!(code_to_hid(name), Some(hid));
        assert!(hid.is_modifier());
    }
    assert!(!HidUsage::keyboard(0x39).is_modifier());
    for (normal, extended) in [
        ("Enter", "NumpadEnter"),
        ("ControlLeft", "ControlRight"),
        ("AltLeft", "AltRight"),
    ] {
        let a = hid_to_windows_scan(code_to_hid(normal).expect("key")).expect("scan");
        let b = hid_to_windows_scan(code_to_hid(extended).expect("key")).expect("scan");
        assert_eq!(a.code, b.code);
        assert_eq!(a.prefix, ScanPrefix::None);
        assert_eq!(b.prefix, ScanPrefix::E0);
    }
    let pause = hid_to_windows_scan(HidUsage::keyboard(0x48)).expect("pause");
    let numlock = hid_to_windows_scan(HidUsage::keyboard(0x53)).expect("numlock");
    assert_eq!(pause.prefix, ScanPrefix::E1);
    assert_eq!(numlock.prefix, ScanPrefix::E0);
}
