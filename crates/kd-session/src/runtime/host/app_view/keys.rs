use std::collections::HashSet;

use kd_input::{HidUsage, InputInjector};
use kd_proto::v1::{KeyEvent, KeyMode};

use super::{Error, Result, down};

const MODIFIER_FIRST: u16 = 0xe0;
const MODIFIER_LAST: u16 = 0xe7;
const TAB: u16 = 0x2b;
const C: u16 = 0x06;
const V: u16 = 0x19;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub(in crate::runtime::host) enum Key {
    Physical(HidUsage),
    Character(char),
}

impl Key {
    pub(in crate::runtime::host) fn parse(event: &KeyEvent) -> Result<Option<(Self, bool)>> {
        if event.modifiers > 255 {
            return Err(Error::Protocol("invalid modifier mask"));
        }
        let key = match event.mode() {
            KeyMode::Mapped => {
                let hid = u16::try_from(event.usage_code)
                    .map_or(HidUsage(event.usage_code), HidUsage::keyboard);
                if kd_input::mapping::mapping_from_hid(hid).is_none() {
                    tracing::debug!(usage = event.usage_code, "unmapped key dropped");
                    return Ok(None);
                }
                Self::Physical(hid)
            }
            KeyMode::Translated => {
                let mut chars = event
                    .character
                    .as_deref()
                    .ok_or(Error::Protocol("translated key has no character"))?
                    .chars();
                let ch = chars
                    .next()
                    .ok_or(Error::Protocol("empty translated key"))?;
                if chars.next().is_some() {
                    return Err(Error::Protocol("translated key is not one scalar"));
                }
                Self::Character(ch)
            }
            KeyMode::Unspecified => return Err(Error::Protocol("invalid key mode")),
        };
        Ok(Some((key, down(event.state)?)))
    }

    pub(in crate::runtime::host) fn inject(
        self,
        injector: &mut dyn InputInjector,
        down: bool,
    ) -> kd_input::Result<()> {
        match self {
            Self::Physical(hid) => injector.key(hid, down),
            Self::Character(ch) => injector.key_char(ch, down),
        }
    }

    fn usage(self) -> Option<u16> {
        match self {
            Self::Physical(hid) if hid.page() == 0x07 => Some(hid.usage()),
            _ => None,
        }
    }

    fn is_tab(self) -> bool {
        self.usage() == Some(TAB) || self == Self::Character('\t')
    }

    fn is_clipboard(self) -> bool {
        matches!(self.usage(), Some(C | V))
            || matches!(self, Self::Character('c' | 'C' | 'v' | 'V'))
    }
}

#[derive(Clone, Copy)]
struct Modifier {
    usage: u16,
    output: Option<u16>,
}

fn is_control(usage: u16) -> bool {
    matches!(usage, 0xe0 | 0xe4)
}
fn is_shift(usage: u16) -> bool {
    matches!(usage, 0xe1 | 0xe5)
}

#[derive(Default)]
pub(super) struct Keys {
    pressed: HashSet<Key>,
    suppressed: HashSet<Key>,
    modifiers: Vec<Modifier>,
    emitted: Vec<u16>,
    clipboard: HashSet<Key>,
}

impl Keys {
    pub(super) fn forget(&mut self) {
        self.suppressed.extend(self.pressed.drain());
        self.modifiers.clear();
        self.emitted.clear();
        self.clipboard.clear();
    }

    pub(super) fn suppress(&mut self, key: Key, down: bool) {
        if down {
            self.suppressed.insert(key);
        } else {
            self.suppressed.remove(&key);
        }
    }

    pub(super) fn skip_edge(&mut self, key: Key, down: bool) -> bool {
        let suppressed = self.suppressed.remove(&key);
        suppressed && !down
    }

    pub(super) fn edge(
        &mut self,
        key: Key,
        down: bool,
        mapping: Option<bool>,
        mut emit: impl FnMut(Key, bool) -> kd_input::Result<()>,
    ) -> kd_input::Result<()> {
        if self.skip_edge(key, down) {
            return Ok(());
        }
        let first = if down {
            self.pressed.insert(key)
        } else {
            if !self.pressed.remove(&key) {
                return Ok(());
            }
            false
        };
        let Some(enabled) = mapping else {
            return emit(key, down);
        };
        if let Some(usage @ MODIFIER_FIRST..=MODIFIER_LAST) = key.usage() {
            if first {
                let output = match usage {
                    0xe0 | 0xe4 => None,
                    0xe3 | 0xe7 if enabled => Some(usage - 3),
                    _ => Some(usage),
                };
                self.modifiers.push(Modifier { usage, output });
            } else if !down {
                self.modifiers.retain(|modifier| modifier.usage != usage);
            }
            return self.sync(emit);
        }
        if down {
            let clipboard = !enabled
                && key.is_clipboard()
                && self
                    .modifiers
                    .iter()
                    .any(|modifier| is_control(modifier.usage))
                && self
                    .modifiers
                    .iter()
                    .any(|modifier| is_shift(modifier.usage));
            if clipboard {
                self.clipboard.insert(key);
            }
            self.choose_control(clipboard || (enabled && !key.is_tab()));
            self.sync(&mut emit)?;
        }
        emit(key, down)?;
        if !down && self.clipboard.remove(&key) {
            self.sync(emit)?;
        }
        Ok(())
    }

    pub(super) fn click(
        &mut self,
        enabled: bool,
        emit: impl FnMut(Key, bool) -> kd_input::Result<()>,
    ) -> kd_input::Result<()> {
        self.choose_control(enabled);
        self.sync(emit)
    }

    fn choose_control(&mut self, command: bool) {
        for modifier in &mut self.modifiers {
            if is_control(modifier.usage) {
                modifier.output = Some(modifier.usage + if command { 3 } else { 0 });
            }
        }
    }

    fn sync(
        &mut self,
        mut emit: impl FnMut(Key, bool) -> kd_input::Result<()>,
    ) -> kd_input::Result<()> {
        let desired = self
            .modifiers
            .iter()
            .filter(|modifier| self.clipboard.is_empty() || !is_shift(modifier.usage))
            .filter_map(|modifier| modifier.output);
        for index in (0..self.emitted.len()).rev() {
            let usage = self.emitted[index];
            if !desired.clone().any(|output| output == usage) {
                emit(Key::Physical(HidUsage::keyboard(usage)), false)?;
                self.emitted.remove(index);
            }
        }
        for usage in desired {
            if !self.emitted.contains(&usage) {
                emit(Key::Physical(HidUsage::keyboard(usage)), true)?;
                self.emitted.push(usage);
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const CTRL: u16 = 0xe0;
    const SHIFT: u16 = 0xe1;
    const ALT: u16 = 0xe2;
    const CMD: u16 = 0xe3;
    const A: u16 = 0x04;

    #[derive(Default)]
    struct Trace {
        keys: Keys,
        sent: Vec<(Key, bool)>,
    }

    impl Trace {
        fn stroke(&mut self, mapping: Option<bool>, edges: &[(u16, bool)]) {
            for &(usage, down) in edges {
                self.edge(physical(usage), down, mapping);
            }
        }

        fn edge(&mut self, key: Key, down: bool, mapping: Option<bool>) {
            self.keys
                .edge(key, down, mapping, |key, down| {
                    self.sent.push((key, down));
                    Ok(())
                })
                .unwrap();
        }

        fn click(&mut self, enabled: bool) {
            self.keys
                .click(enabled, |key, down| {
                    self.sent.push((key, down));
                    Ok(())
                })
                .unwrap();
        }

        fn assert_sent(&self, expected: &[(u16, bool)]) {
            assert_eq!(
                self.sent,
                expected
                    .iter()
                    .map(|&(usage, down)| (physical(usage), down))
                    .collect::<Vec<_>>()
            );
        }
    }

    fn physical(usage: u16) -> Key {
        Key::Physical(HidUsage::keyboard(usage))
    }

    #[test]
    fn delays_both_control_keys_and_maps_letters_numbers_punctuation_and_arrows() {
        for ctrl in [CTRL, 0xe4] {
            for key in [A, 0x1e, 0x33, 0x4f] {
                for release_ctrl_first in [false, true] {
                    let mut trace = Trace::default();
                    trace.stroke(Some(true), &[(ctrl, true)]);
                    assert!(trace.sent.is_empty());
                    trace.stroke(Some(true), &[(key, true)]);
                    let mut release = [(key, false), (ctrl, false)];
                    let mut mapped_release = [(key, false), (ctrl + 3, false)];
                    if release_ctrl_first {
                        release.reverse();
                        mapped_release.reverse();
                    }
                    trace.stroke(Some(true), &release);
                    trace.assert_sent(&[
                        (ctrl + 3, true),
                        (key, true),
                        mapped_release[0],
                        mapped_release[1],
                    ]);
                }
            }
            let mut trace = Trace::default();
            trace.stroke(Some(true), &[(ctrl, true), (ctrl, false)]);
            assert!(trace.sent.is_empty());
        }
    }

    #[test]
    fn tab_and_shift_tab_keep_control_then_the_next_chord_can_use_command() {
        for shift_first in [false, true] {
            let mut trace = Trace::default();
            let mut press = [(CTRL, true), (SHIFT, true)];
            if shift_first {
                press.reverse();
            }
            trace.stroke(Some(true), &press);
            trace.stroke(
                Some(true),
                &[
                    (TAB, true),
                    (TAB, false),
                    (SHIFT, false),
                    (A, true),
                    (A, false),
                    (CTRL, false),
                ],
            );
            trace.assert_sent(&[
                (SHIFT, true),
                (CTRL, true),
                (TAB, true),
                (TAB, false),
                (SHIFT, false),
                (CTRL, false),
                (CMD, true),
                (A, true),
                (A, false),
                (CMD, false),
            ]);
        }
        let mut trace = Trace::default();
        trace.stroke(
            Some(true),
            &[(CTRL, true), (TAB, true), (CTRL, false), (TAB, false)],
        );
        trace.assert_sent(&[(CTRL, true), (TAB, true), (CTRL, false), (TAB, false)]);
    }

    #[test]
    fn click_commits_control_as_command_only_with_mapping_enabled() {
        for enabled in [false, true] {
            let mut trace = Trace::default();
            trace.stroke(Some(enabled), &[(CTRL, true)]);
            assert!(trace.sent.is_empty());
            trace.click(enabled);
            trace.stroke(Some(enabled), &[(CTRL, false)]);
            let output = if enabled { CMD } else { CTRL };
            trace.assert_sent(&[(output, true), (output, false)]);
        }
    }

    #[test]
    fn alt_keeps_option_and_either_windows_key_sends_real_control() {
        for enabled in [false, true] {
            for windows in [CMD, 0xe7] {
                let mut trace = Trace::default();
                trace.stroke(
                    Some(enabled),
                    &[
                        (ALT, true),
                        (windows, true),
                        (C, true),
                        (windows, false),
                        (C, false),
                        (ALT, false),
                    ],
                );
                let output = if enabled { windows - 3 } else { windows };
                trace.assert_sent(&[
                    (ALT, true),
                    (output, true),
                    (C, true),
                    (output, false),
                    (C, false),
                    (ALT, false),
                ]);
            }
        }
    }

    #[test]
    fn disabled_mapping_only_replaces_control_shift_copy_and_paste() {
        for key in [C, V] {
            let mut trace = Trace::default();
            trace.stroke(
                Some(false),
                &[
                    (CTRL, true),
                    (SHIFT, true),
                    (key, true),
                    (key, false),
                    (A, true),
                    (A, false),
                    (CTRL, false),
                    (SHIFT, false),
                ],
            );
            trace.assert_sent(&[
                (SHIFT, true),
                (SHIFT, false),
                (CMD, true),
                (key, true),
                (key, false),
                (SHIFT, true),
                (CMD, false),
                (CTRL, true),
                (A, true),
                (A, false),
                (CTRL, false),
                (SHIFT, false),
            ]);
            let mut trace = Trace::default();
            trace.stroke(
                Some(false),
                &[(CTRL, true), (key, true), (key, false), (CTRL, false)],
            );
            trace.assert_sent(&[(CTRL, true), (key, true), (key, false), (CTRL, false)]);

            let mut trace = Trace::default();
            trace.stroke(
                Some(false),
                &[
                    (0xe5, true),
                    (0xe4, true),
                    (key, true),
                    (0xe4, false),
                    (0xe5, false),
                    (key, false),
                ],
            );
            trace.assert_sent(&[
                (0xe5, true),
                (0xe5, false),
                (0xe7, true),
                (key, true),
                (0xe7, false),
                (key, false),
            ]);
        }
    }

    #[test]
    fn simultaneous_inputs_sharing_command_do_not_release_it_early() {
        let mut trace = Trace::default();
        trace.stroke(
            Some(false),
            &[
                (CMD, true),
                (SHIFT, true),
                (CTRL, true),
                (C, true),
                (CMD, false),
                (C, false),
                (CTRL, false),
                (SHIFT, false),
            ],
        );
        trace.assert_sent(&[
            (CMD, true),
            (SHIFT, true),
            (SHIFT, false),
            (C, true),
            (C, false),
            (SHIFT, true),
            (CMD, false),
            (SHIFT, false),
        ]);
    }

    #[test]
    fn translated_keys_and_disabled_platform_mapping_keep_their_original_key() {
        let mut trace = Trace::default();
        trace.stroke(Some(true), &[(CTRL, true)]);
        trace.edge(Key::Character('é'), true, Some(true));
        trace.edge(Key::Character('é'), false, Some(true));
        trace.stroke(Some(true), &[(CTRL, false)]);
        assert_eq!(
            trace.sent,
            [
                (physical(CMD), true),
                (Key::Character('é'), true),
                (Key::Character('é'), false),
                (physical(CMD), false)
            ]
        );

        let mut trace = Trace::default();
        let native = [
            (CTRL, true),
            (SHIFT, true),
            (C, true),
            (C, false),
            (CTRL, false),
            (SHIFT, false),
        ];
        trace.stroke(None, &native);
        trace.assert_sent(&native);
    }

    #[test]
    fn a_release_discards_pending_control_and_consumes_late_releases() {
        let mut trace = Trace::default();
        trace.stroke(Some(true), &[(CTRL, true), (ALT, true)]);
        trace.keys.forget();
        assert!(trace.keys.skip_edge(physical(CTRL), false));
        assert!(trace.keys.skip_edge(physical(ALT), false));
        trace.stroke(Some(true), &[(C, true), (C, false)]);
        trace.assert_sent(&[(ALT, true), (C, true), (C, false)]);
    }
}
