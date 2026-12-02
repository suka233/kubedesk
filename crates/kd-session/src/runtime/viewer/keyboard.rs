use std::collections::HashMap;

use kd_proto::v1::{InputMethodMode, KeyMode, KeyState, Platform, session_message::Payload};

#[derive(Clone, Copy)]
pub(super) struct Settings {
    pub(super) mac_shortcut_mapping: bool,
    pub(super) input_method_mode: InputMethodMode,
    pub(super) view_only: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            mac_shortcut_mapping: true,
            input_method_mode: InputMethodMode::Local,
            view_only: false,
        }
    }
}

pub(super) enum Change {
    MacShortcutMapping(bool),
    InputMethodMode(InputMethodMode),
    ViewOnly(bool),
}

impl Settings {
    pub(super) fn apply(mut self, change: Change) -> Self {
        match change {
            Change::MacShortcutMapping(enabled) => self.mac_shortcut_mapping = enabled,
            Change::InputMethodMode(mode) => self.input_method_mode = mode,
            Change::ViewOnly(enabled) => self.view_only = enabled,
        }
        self
    }
}

pub(super) struct Keyboard {
    mac_shortcuts: bool,
    // False marks a physical key already released by InputRelease.
    pressed: HashMap<u32, bool>,
}

impl Keyboard {
    pub(super) fn new(local: Platform, peer: Platform) -> Self {
        Self {
            mac_shortcuts: local != Platform::Macos && peer == Platform::Macos,
            pressed: HashMap::new(),
        }
    }

    pub(super) fn release_all(&mut self) {
        self.pressed.values_mut().for_each(|held| *held = false);
    }

    pub(super) fn input(&mut self, settings: Settings, mut event: Payload) -> Option<Payload> {
        match &mut event {
            Payload::TextInput(_) if settings.input_method_mode == InputMethodMode::Remote => {
                return None;
            }
            Payload::InputRelease(_) => self.release_all(),
            Payload::KeyEvent(key) if self.mac_shortcuts && key.mode() == KeyMode::Mapped => {
                let usage = key.usage_code;
                match key.state() {
                    KeyState::Down => {
                        self.pressed.insert(usage, true);
                    }
                    KeyState::Up if self.pressed.remove(&usage) == Some(false) => return None,
                    _ => {}
                }
                if settings.mac_shortcut_mapping {
                    key.usage_code = match usage {
                        0xe0 | 0x700e0 | 0xe4 | 0x700e4 => usage + 3,
                        0xe3 | 0x700e3 | 0xe7 | 0x700e7 => usage - 3,
                        _ => usage,
                    };
                }
            }
            _ => {}
        }
        Some(event)
    }
}

#[cfg(test)]
mod tests {
    use kd_proto::v1::{KeyEvent, TextInput};

    use super::*;

    fn key(usage_code: u32, state: KeyState) -> Payload {
        Payload::KeyEvent(KeyEvent {
            usage_code,
            state: state as i32,
            mode: KeyMode::Mapped as i32,
            ..Default::default()
        })
    }

    #[test]
    fn maps_both_edges_of_each_modifier_only_from_non_mac_to_mac() {
        for local in [
            Platform::Windows,
            Platform::Linux,
            Platform::Android,
            Platform::Ios,
            Platform::Macos,
        ] {
            for peer in [
                Platform::Macos,
                Platform::Windows,
                Platform::Linux,
                Platform::Unspecified,
            ] {
                let mut keyboard = Keyboard::new(local, peer);
                for (physical, mapped) in [
                    (0x700e0, 0x700e3),
                    (0x700e4, 0x700e7),
                    (0x700e3, 0x700e0),
                    (0x700e7, 0x700e4),
                    (0x700e1, 0x700e1),
                    (0x70006, 0x70006),
                ] {
                    let expected = if peer == Platform::Macos && local != Platform::Macos {
                        mapped
                    } else {
                        physical
                    };
                    for edge in [KeyState::Down, KeyState::Up] {
                        assert_eq!(
                            keyboard.input(Settings::default(), key(physical, edge)),
                            Some(key(expected, edge))
                        );
                    }
                }
            }
        }
    }

    #[test]
    fn release_before_toggling_suppresses_the_old_key_up() {
        let mut keyboard = Keyboard::new(Platform::Windows, Platform::Macos);
        let settings = Settings::default();
        assert_eq!(
            keyboard.input(settings, key(0x700e0, KeyState::Down)),
            Some(key(0x700e3, KeyState::Down))
        );
        assert!(
            keyboard
                .input(settings, key(0x70006, KeyState::Down))
                .is_some()
        );
        keyboard.release_all();
        let settings = settings.apply(Change::MacShortcutMapping(false));
        assert_eq!(keyboard.input(settings, key(0x700e0, KeyState::Up)), None);
        assert_eq!(keyboard.input(settings, key(0x70006, KeyState::Up)), None);
        for edge in [KeyState::Down, KeyState::Up] {
            assert_eq!(
                keyboard.input(settings, key(0x700e0, edge)),
                Some(key(0x700e0, edge))
            );
        }
    }

    #[test]
    fn remote_input_method_suppresses_committed_text_but_passes_physical_input() {
        let mut keyboard = Keyboard::new(Platform::Windows, Platform::Macos);
        let settings = Settings::default();
        let text = Payload::TextInput(TextInput {
            text: "你好".into(),
        });
        assert_eq!(keyboard.input(settings, text.clone()), Some(text.clone()));
        let settings = settings.apply(Change::InputMethodMode(InputMethodMode::Remote));
        assert_eq!(keyboard.input(settings, text), None);
        let press = key(0x70004, KeyState::Down);
        assert_eq!(keyboard.input(settings, press.clone()), Some(press));
    }
}
