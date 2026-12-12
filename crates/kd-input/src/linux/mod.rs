use crate::{
    DisplayGeometry, HidUsage, InputError, InputInjector, MouseButton, PermissionStatus, Result,
    ScrollUnit, mapping,
};
use std::{collections::HashMap, time::Duration};
use x11rb::{
    connection::Connection,
    protocol::{
        randr::{self, ConnectionExt as _},
        xproto::*,
        xtest::ConnectionExt as _,
    },
    rust_connection::RustConnection,
};

fn os(error: impl std::fmt::Display) -> InputError {
    InputError::Os {
        operation: "X11 input",
        source: std::io::Error::other(error.to_string()),
    }
}

fn with_server_grab<T>(conn: &RustConnection, operation: impl FnOnce() -> Result<T>) -> Result<T> {
    conn.grab_server().map_err(os)?.check().map_err(os)?;
    let result = operation();
    let ungrab = conn.ungrab_server().map_err(os)?.check().map_err(os);
    match (result, ungrab) {
        (Ok(value), Ok(())) => Ok(value),
        (Err(error), _) | (_, Err(error)) => Err(error),
    }
}

fn connection() -> Result<(RustConnection, usize)> {
    let (conn, screen) = x11rb::connect(None).map_err(os)?;
    conn.xtest_get_version(2, 2)
        .map_err(os)?
        .reply()
        .map_err(os)?;
    Ok((conn, screen))
}

pub(crate) fn permission_status() -> PermissionStatus {
    if connection().is_ok() {
        PermissionStatus::Granted
    } else {
        PermissionStatus::Unsupported
    }
}

pub(crate) fn display_geometries() -> Result<Vec<DisplayGeometry>> {
    let (conn, screen) = connection()?;
    let root = conn.setup().roots[screen].root;
    conn.randr_query_version(1, 3)
        .map_err(os)?
        .reply()
        .map_err(os)?;
    let resources = conn
        .randr_get_screen_resources_current(root)
        .map_err(os)?
        .reply()
        .map_err(os)?;
    let primary = conn
        .randr_get_output_primary(root)
        .map_err(os)?
        .reply()
        .map_err(os)?
        .output;
    let mut displays = Vec::new();
    for output in resources.outputs {
        let info = conn
            .randr_get_output_info(output, resources.config_timestamp)
            .map_err(os)?
            .reply()
            .map_err(os)?;
        if info.status != randr::SetConfig::SUCCESS {
            return Err(os("display layout changed; retry"));
        }
        if info.connection != randr::Connection::CONNECTED || info.crtc == x11rb::NONE {
            continue;
        }
        let crtc = conn
            .randr_get_crtc_info(info.crtc, resources.config_timestamp)
            .map_err(os)?
            .reply()
            .map_err(os)?;
        if crtc.status != randr::SetConfig::SUCCESS {
            return Err(os("display layout changed; retry"));
        }
        if crtc.mode == x11rb::NONE || crtc.width == 0 || crtc.height == 0 {
            continue;
        }
        let geometry = DisplayGeometry {
            id: u64::from(output),
            pixel_width: u32::from(crtc.width),
            pixel_height: u32::from(crtc.height),
            origin_x: f64::from(crtc.x),
            origin_y: f64::from(crtc.y),
            scale_factor: 1.0,
        };
        if output == primary {
            displays.insert(0, geometry);
        } else {
            displays.push(geometry);
        }
    }
    if displays.is_empty() {
        return Err(InputError::InvalidGeometry("no active displays"));
    }
    Ok(displays)
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Held {
    Key(HidUsage),
    Char(char),
    Button(MouseButton),
}

struct CharacterKey {
    code: u8,
    original: Vec<u32>,
    symbol: u32,
}

pub(crate) struct X11Injector {
    conn: RustConnection,
    root: Window,
    displays: Vec<DisplayGeometry>,
    held: Vec<Held>,
    characters: HashMap<char, CharacterKey>,
    wheel: [(f64, f64); 2],
}

impl X11Injector {
    pub(crate) fn new(displays: Vec<DisplayGeometry>) -> Result<Self> {
        if displays.is_empty() {
            return Err(InputError::InvalidGeometry("empty display list"));
        }
        for (index, display) in displays.iter().enumerate() {
            if display.pixel_width == 0
                || display.pixel_height == 0
                || !display.scale_factor.is_finite()
                || display.scale_factor <= 0.0
                || !display.origin_x.is_finite()
                || !display.origin_y.is_finite()
                || display.origin_x < f64::from(i16::MIN)
                || display.origin_y < f64::from(i16::MIN)
                || display.origin_x + f64::from(display.pixel_width - 1) > f64::from(i16::MAX)
                || display.origin_y + f64::from(display.pixel_height - 1) > f64::from(i16::MAX)
            {
                return Err(InputError::InvalidGeometry("invalid X11 display extent"));
            }
            if displays[..index].iter().any(|other| other.id == display.id) {
                return Err(InputError::InvalidGeometry("duplicate display identifier"));
            }
        }
        let (conn, screen) = connection()?;
        let root = conn.setup().roots[screen].root;
        Ok(Self {
            conn,
            root,
            displays,
            held: Vec::new(),
            characters: HashMap::new(),
            wheel: [(0.0, 0.0); 2],
        })
    }

    fn fake(&self, kind: u8, detail: u8, x: i16, y: i16) -> Result<()> {
        self.conn
            .xtest_fake_input(kind, detail, x11rb::CURRENT_TIME, self.root, x, y, 0)
            .map_err(os)?
            .check()
            .map_err(os)
    }

    fn physical(&self, hid: HidUsage) -> Result<u8> {
        let code = mapping::hid_to_evdev(hid)
            .and_then(|code| code.checked_add(8))
            .and_then(|code| u8::try_from(code).ok())
            .filter(|code| {
                *code >= self.conn.setup().min_keycode && *code <= self.conn.setup().max_keycode
            })
            .ok_or(InputError::UnsupportedKey(hid))?;
        if self.characters.values().any(|ch| ch.code == code) {
            return Err(os("physical key is reserved for a held character"));
        }
        Ok(code)
    }

    fn reserve_character(&self, ch: char) -> Result<Option<CharacterKey>> {
        // Only hold the server while selecting and remapping a free key. Other
        // clients must run normally while consuming the generated key events.
        with_server_grab(&self.conn, || {
            let setup = self.conn.setup();
            let map = self
                .conn
                .get_keyboard_mapping(setup.min_keycode, setup.max_keycode - setup.min_keycode + 1)
                .map_err(os)?
                .reply()
                .map_err(os)?;
            let modifiers = self
                .conn
                .get_modifier_mapping()
                .map_err(os)?
                .reply()
                .map_err(os)?;
            let pressed = self
                .conn
                .query_keymap()
                .map_err(os)?
                .reply()
                .map_err(os)?
                .keys;
            let width = usize::from(map.keysyms_per_keycode);
            if width == 0 {
                return Err(os("empty X11 keymap"));
            }
            let free =
                map.keysyms
                    .chunks_exact(width)
                    .enumerate()
                    .rev()
                    .find(|(index, symbols)| {
                        let code = setup.min_keycode + *index as u8;
                        symbols.iter().all(|symbol| *symbol == 0)
                            && !modifiers.keycodes.contains(&code)
                            && pressed[usize::from(code / 8)] & (1 << (code % 8)) == 0
                            && !self.characters.values().any(|entry| entry.code == code)
                    });
            let Some(free) = free else { return Ok(None) };
            let code = setup.min_keycode + free.0 as u8;
            let symbol = keysym(ch)?;
            let original = free.1.to_vec();
            self.conn
                .change_keyboard_mapping(1, code, map.keysyms_per_keycode, &vec![symbol; width])
                .map_err(os)?
                .check()
                .map_err(os)?;
            Ok(Some(CharacterKey {
                code,
                original,
                symbol,
            }))
        })
    }

    fn restore_character(&self, key: &CharacterKey) -> Result<()> {
        with_server_grab(&self.conn, || {
            let current = self
                .conn
                .get_keyboard_mapping(key.code, 1)
                .map_err(os)?
                .reply()
                .map_err(os)?;
            if current
                .keysyms
                .iter()
                .any(|symbol| *symbol != 0 && *symbol != key.symbol)
            {
                tracing::debug!(
                    keycode = key.code,
                    "keymap changed externally; retaining newer mapping"
                );
                return Ok(());
            }
            self.conn
                .change_keyboard_mapping(1, key.code, key.original.len() as u8, &key.original)
                .map_err(os)?
                .check()
                .map_err(os)
        })
    }

    fn release_character(&mut self, ch: char) -> Result<()> {
        let key = &self.characters[&ch];
        if self.held.contains(&Held::Char(ch)) {
            self.fake(KEY_RELEASE_EVENT, key.code, 0, 0)?;
            std::thread::sleep(Duration::from_millis(20));
        }
        self.restore_character(key)?;
        self.characters.remove(&ch);
        self.forget(Held::Char(ch));
        Ok(())
    }

    fn finish_text_batch(&mut self, batch: &mut Vec<char>) -> Result<()> {
        if batch.is_empty() {
            return Ok(());
        }
        // XSync only acknowledges the server. Keep every keysym assigned while
        // the focused client translates the queued key events for this batch.
        std::thread::sleep(Duration::from_millis(80));
        let mut first = None;
        for ch in batch.drain(..) {
            if let Err(error) = self.release_character(ch) {
                self.track(Held::Char(ch), true);
                first.get_or_insert(error);
            }
        }
        first.map_or(Ok(()), Err)
    }

    fn track(&mut self, input: Held, down: bool) {
        if down && !self.held.contains(&input) {
            self.held.push(input);
        }
    }

    fn forget(&mut self, input: Held) {
        self.held.retain(|held| *held != input);
    }

    fn release(&mut self, input: Held) -> Result<()> {
        match input {
            Held::Key(hid) => self.key(hid, false),
            Held::Char(ch) => self.key_char(ch, false),
            Held::Button(button) => self.mouse_button(button, false),
        }
    }
}

pub(crate) fn unicode_keysym(ch: char) -> Option<u32> {
    match ch {
        '\n' | '\r' => Some(0xff0d),
        '\t' => Some(0xff09),
        '\u{8}' => Some(0xff08),
        '\u{1b}' => Some(0xff1b),
        ch if ch.is_control() => None,
        ch if (ch as u32) <= 0xff => Some(ch as u32),
        ch => Some(0x01000000 | ch as u32),
    }
}

fn keysym(ch: char) -> Result<u32> {
    unicode_keysym(ch).ok_or_else(|| os("unsupported control character"))
}

impl InputInjector for X11Injector {
    fn mouse_move(&mut self, display: u64, x: f64, y: f64) -> Result<()> {
        let display = self
            .displays
            .iter()
            .find(|info| info.id == display)
            .ok_or(InputError::UnknownDisplay(display))?;
        if !x.is_finite()
            || !y.is_finite()
            || x < 0.0
            || y < 0.0
            || x >= f64::from(display.pixel_width)
            || y >= f64::from(display.pixel_height)
        {
            return Err(InputError::InvalidCoordinates);
        }
        self.fake(
            MOTION_NOTIFY_EVENT,
            0,
            (display.origin_x + x).floor() as i16,
            (display.origin_y + y).floor() as i16,
        )
    }

    fn supports_relative_mouse(&self) -> bool {
        true
    }

    fn mouse_move_relative(&mut self, _display: u64, dx: i32, dy: i32) -> Result<()> {
        let delta = |value: i32| value.clamp(i32::from(i16::MIN), i32::from(i16::MAX)) as i16;
        self.conn
            .xtest_fake_input(
                MOTION_NOTIFY_EVENT,
                1,
                x11rb::CURRENT_TIME,
                x11rb::NONE,
                delta(dx),
                delta(dy),
                0,
            )
            .map_err(os)?
            .check()
            .map_err(os)
    }

    fn mouse_button(&mut self, button: MouseButton, down: bool) -> Result<()> {
        let code = match button {
            MouseButton::Left => 1,
            MouseButton::Middle => 2,
            MouseButton::Right => 3,
            MouseButton::Back => 8,
            MouseButton::Forward => 9,
        };
        self.track(Held::Button(button), down);
        self.fake(
            if down {
                BUTTON_PRESS_EVENT
            } else {
                BUTTON_RELEASE_EVENT
            },
            code,
            0,
            0,
        )?;
        if !down {
            self.forget(Held::Button(button));
        }
        Ok(())
    }

    fn mouse_wheel(&mut self, dx: f64, dy: f64, unit: ScrollUnit) -> Result<()> {
        // XTest sends discrete buttons 4–7. Keep fractional steps per axis
        // and unit until a full step is available; there is no phase field.
        let (index, factor) = match unit {
            ScrollUnit::Line => (0, 1.0),
            ScrollUnit::Pixel => (1, 1.0 / 40.0),
        };
        let (x, y) = (
            self.wheel[index].0 + dx * factor,
            self.wheel[index].1 + dy * factor,
        );
        if !x.is_finite()
            || !y.is_finite()
            || x.abs() > f64::from(i16::MAX)
            || y.abs() > f64::from(i16::MAX)
        {
            return Err(InputError::InvalidScroll);
        }
        for (value, positive, negative) in [(x, 7, 6), (y, 4, 5)] {
            let button = if value > 0.0 { positive } else { negative };
            for _ in 0..value.abs().trunc() as usize {
                self.fake(BUTTON_PRESS_EVENT, button, 0, 0)?;
                self.fake(BUTTON_RELEASE_EVENT, button, 0, 0)?;
            }
        }
        self.wheel[index] = (x.fract(), y.fract());
        Ok(())
    }

    fn key(&mut self, hid: HidUsage, down: bool) -> Result<()> {
        let code = self.physical(hid)?;
        self.track(Held::Key(hid), down);
        self.fake(
            if down {
                KEY_PRESS_EVENT
            } else {
                KEY_RELEASE_EVENT
            },
            code,
            0,
            0,
        )?;
        if !down {
            self.forget(Held::Key(hid));
        }
        Ok(())
    }

    fn key_char(&mut self, ch: char, down: bool) -> Result<()> {
        if down && !self.characters.contains_key(&ch) {
            let key = self
                .reserve_character(ch)?
                .ok_or_else(|| os("no unused X11 keycode for Unicode input"))?;
            self.characters.insert(ch, key);
        }
        let Some(key) = self.characters.get(&ch) else {
            return Ok(());
        };
        if down {
            let code = key.code;
            self.track(Held::Char(ch), true);
            self.fake(KEY_PRESS_EVENT, code, 0, 0)?;
            std::thread::sleep(Duration::from_millis(20));
        } else {
            self.release_character(ch)?;
        }
        Ok(())
    }

    fn text(&mut self, text: &str) -> Result<()> {
        if text.chars().any(|ch| self.characters.contains_key(&ch)) {
            return Err(InputError::CharacterHeld);
        }
        let mut batch = Vec::new();
        let sent = (|| {
            for ch in text.chars() {
                if !self.characters.contains_key(&ch) {
                    let mut key = self.reserve_character(ch)?;
                    if key.is_none() && !batch.is_empty() {
                        self.finish_text_batch(&mut batch)?;
                        key = self.reserve_character(ch)?;
                    }
                    self.characters.insert(
                        ch,
                        key.ok_or_else(|| os("no unused X11 keycode for Unicode input"))?,
                    );
                    batch.push(ch);
                }
                self.key_char(ch, true)?;
                self.fake(KEY_RELEASE_EVENT, self.characters[&ch].code, 0, 0)?;
                self.forget(Held::Char(ch));
            }
            Ok(())
        })();
        let restored = self.finish_text_batch(&mut batch);
        sent.and(restored)
    }

    fn release_all(&mut self) -> Result<()> {
        let mut first = None;
        for input in self.held.clone().into_iter().rev() {
            if let Err(error) = self.release(input)
                && first.is_none()
            {
                first = Some(error);
            }
        }
        first.map_or(Ok(()), Err)
    }
}

impl Drop for X11Injector {
    fn drop(&mut self) {
        if let Err(error) = self.release_all() {
            tracing::warn!(%error, "failed to release X11 inputs");
        }
    }
}

#[cfg(test)]
mod tests;
