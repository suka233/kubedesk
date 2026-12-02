use kd_sdk::{MouseButtonKind, Result};

use crate::invalid;

#[derive(Debug)]
pub(crate) enum Step {
    Wait(u64),
    Move(i32, i32),
    Click(MouseButtonKind),
    DoubleClick,
    Wheel(f64, f64),
    Key(String, bool),
    Combo(Vec<String>),
    Text(String),
    Snapshot(String),
    Chat(String),
    ChatRecv,
}

impl Step {
    pub(crate) fn name(&self) -> &'static str {
        match self {
            Self::Wait(_) => "wait_ms",
            Self::Move(..) => "move",
            Self::Click(_) => "click",
            Self::DoubleClick => "double_click",
            Self::Wheel(..) => "wheel",
            Self::Key(..) => "key",
            Self::Combo(_) => "combo",
            Self::Text(_) => "text",
            Self::Snapshot(_) => "snapshot",
            Self::Chat(_) => "chat",
            Self::ChatRecv => "chat_recv",
        }
    }
}

// Only the script's flat objects and scalar arrays are accepted. This restricted
// grammar preserves the executable's single SDK dependency.
pub(crate) fn parse(input: &str) -> Result<Vec<Step>> {
    let mut parser = Parser { input, at: 0 };
    let steps = parser.array(|p| p.step())?;
    parser.whitespace();
    if parser.at != input.len() {
        return Err(parser.error("unexpected trailing input"));
    }
    Ok(steps)
}

struct Parser<'a> {
    input: &'a str,
    at: usize,
}

impl Parser<'_> {
    fn error(&self, message: &str) -> kd_sdk::Error {
        invalid(format!("script byte {}: {message}", self.at))
    }

    fn whitespace(&mut self) {
        while matches!(self.peek(), Some(b' ' | b'\n' | b'\r' | b'\t')) {
            self.at += 1;
        }
    }

    fn peek(&self) -> Option<u8> {
        self.input.as_bytes().get(self.at).copied()
    }

    fn take(&mut self, byte: u8) -> bool {
        self.whitespace();
        if self.peek() == Some(byte) {
            self.at += 1;
            true
        } else {
            false
        }
    }

    fn expect(&mut self, byte: u8) -> Result<()> {
        if self.take(byte) {
            Ok(())
        } else {
            Err(self.error(&format!("expected '{}'", char::from(byte))))
        }
    }

    fn array<T>(&mut self, mut item: impl FnMut(&mut Self) -> Result<T>) -> Result<Vec<T>> {
        self.expect(b'[')?;
        let mut items = Vec::new();
        if self.take(b']') {
            return Ok(items);
        }
        loop {
            items.push(item(self)?);
            if self.take(b']') {
                return Ok(items);
            }
            self.expect(b',')?;
        }
    }

    fn string(&mut self) -> Result<String> {
        self.expect(b'"')?;
        let mut text = String::new();
        loop {
            let ch = self.input[self.at..]
                .chars()
                .next()
                .ok_or_else(|| self.error("unterminated string"))?;
            self.at += ch.len_utf8();
            match ch {
                '"' => return Ok(text),
                '\\' => {
                    let escaped = self.peek().ok_or_else(|| self.error("incomplete escape"))?;
                    self.at += 1;
                    text.push(match escaped {
                        b'"' => '"',
                        b'\\' => '\\',
                        b'/' => '/',
                        b'b' => '\u{08}',
                        b'f' => '\u{0c}',
                        b'n' => '\n',
                        b'r' => '\r',
                        b't' => '\t',
                        b'u' => {
                            let high = self.hex4()?;
                            let scalar = if (0xd800..=0xdbff).contains(&high) {
                                if !self.input[self.at..].starts_with("\\u") {
                                    return Err(self.error("missing low surrogate"));
                                }
                                self.at += 2;
                                let low = self.hex4()?;
                                if !(0xdc00..=0xdfff).contains(&low) {
                                    return Err(self.error("invalid low surrogate"));
                                }
                                0x10000 + ((high - 0xd800) << 10) + low - 0xdc00
                            } else {
                                high
                            };
                            char::from_u32(scalar)
                                .ok_or_else(|| self.error("invalid Unicode scalar"))?
                        }
                        _ => return Err(self.error("invalid string escape")),
                    });
                }
                ch if ch < ' ' => return Err(self.error("unescaped control character")),
                ch => text.push(ch),
            }
        }
    }

    fn hex4(&mut self) -> Result<u32> {
        let mut value = 0;
        for _ in 0..4 {
            let digit = self
                .peek()
                .and_then(|byte| char::from(byte).to_digit(16))
                .ok_or_else(|| self.error("expected four hexadecimal digits"))?;
            self.at += 1;
            value = value * 16 + digit;
        }
        Ok(value)
    }

    fn number<T: std::str::FromStr>(&mut self) -> Result<T> {
        self.whitespace();
        let start = self.at;
        if self.peek() == Some(b'-') {
            self.at += 1;
        }
        match self.peek() {
            Some(b'0') => self.at += 1,
            Some(b'1'..=b'9') => self.digits(),
            _ => return Err(self.error("expected a number")),
        }
        if self.peek() == Some(b'.') {
            self.at += 1;
            self.required_digits()?;
        }
        if matches!(self.peek(), Some(b'e' | b'E')) {
            self.at += 1;
            if matches!(self.peek(), Some(b'+' | b'-')) {
                self.at += 1;
            }
            self.required_digits()?;
        }
        self.input[start..self.at]
            .parse()
            .map_err(|_| self.error("number is outside the supported range or type"))
    }

    fn digits(&mut self) {
        while matches!(self.peek(), Some(b'0'..=b'9')) {
            self.at += 1;
        }
    }

    fn required_digits(&mut self) -> Result<()> {
        let start = self.at;
        self.digits();
        if start == self.at {
            return Err(self.error("expected digits"));
        }
        Ok(())
    }

    fn boolean(&mut self) -> Result<bool> {
        self.whitespace();
        for (literal, value) in [("true", true), ("false", false)] {
            if self.input[self.at..].starts_with(literal) {
                self.at += literal.len();
                return Ok(value);
            }
        }
        Err(self.error("expected a boolean"))
    }

    fn key(&mut self) -> Result<String> {
        let code = self.string()?;
        if !kd_sdk::is_physical_key_supported(&code) {
            return Err(self.error("unsupported W3C physical key code"));
        }
        Ok(code)
    }

    fn button(&mut self) -> Result<MouseButtonKind> {
        match self.string()?.as_str() {
            "left" => Ok(MouseButtonKind::Left),
            "right" => Ok(MouseButtonKind::Right),
            _ => Err(self.error("click requires left or right")),
        }
    }

    fn pair<T: std::str::FromStr>(&mut self) -> Result<(T, T)> {
        self.expect(b'[')?;
        let x = self.number()?;
        self.expect(b',')?;
        let y = self.number()?;
        self.expect(b']')?;
        Ok((x, y))
    }

    fn step(&mut self) -> Result<Step> {
        self.expect(b'{')?;
        let mut action = None;
        let mut down = None;
        loop {
            let field = self.string()?;
            self.expect(b':')?;
            if field == "down" {
                if down.replace(self.boolean()?).is_some() {
                    return Err(self.error("duplicate down field"));
                }
            } else {
                if action.is_some() {
                    return Err(self.error("each step must contain exactly one action"));
                }
                action = Some(match field.as_str() {
                    "wait_ms" => Step::Wait(self.number()?),
                    "move" => {
                        let (x, y) = self.pair()?;
                        Step::Move(x, y)
                    }
                    "click" => Step::Click(self.button()?),
                    "double_click" => {
                        if self.button()? != MouseButtonKind::Left {
                            return Err(self.error("double_click requires left"));
                        }
                        Step::DoubleClick
                    }
                    "wheel" => {
                        let (x, y): (f64, f64) = self.pair()?;
                        if !x.is_finite() || !y.is_finite() {
                            return Err(self.error("wheel deltas must be finite"));
                        }
                        Step::Wheel(x, y)
                    }
                    "key" => Step::Key(self.key()?, false),
                    "combo" => {
                        let codes = self.array(Self::key)?;
                        if codes.is_empty() {
                            return Err(self.error("combo must contain at least one key"));
                        }
                        Step::Combo(codes)
                    }
                    "text" => Step::Text(self.string()?),
                    "chat" => Step::Chat(self.string()?),
                    "chat_recv" => {
                        if !self.boolean()? {
                            return Err(self.error("chat_recv must be true"));
                        }
                        Step::ChatRecv
                    }
                    "snapshot" => {
                        let name = self.string()?;
                        let upper = name.to_ascii_uppercase();
                        if name.is_empty()
                            || !name
                                .chars()
                                .all(|ch| ch.is_alphanumeric() || "_-".contains(ch))
                            || matches!(upper.as_str(), "CON" | "PRN" | "AUX" | "NUL")
                            || ["COM", "LPT"].iter().any(|prefix| {
                                upper.strip_prefix(prefix).is_some_and(|suffix| {
                                    matches!(
                                        suffix,
                                        "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9"
                                    )
                                })
                            })
                        {
                            return Err(self.error("snapshot needs a portable filename stem (letters, numbers, _ or -)"));
                        }
                        Step::Snapshot(name)
                    }
                    _ => return Err(self.error("unknown action")),
                });
            }
            if self.take(b'}') {
                break;
            }
            self.expect(b',')?;
        }
        let mut action = action.ok_or_else(|| self.error("missing action"))?;
        if let Step::Key(_, state) = &mut action {
            *state = down.ok_or_else(|| self.error("key requires down"))?;
        } else if down.is_some() {
            return Err(self.error("down is only valid with key"));
        }
        Ok(action)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unicode_and_unordered_key_fields_are_accepted() {
        let steps = parse(r#"[{"text":"Hello 你好 \uD83D\uDE00\n"},{"down":true,"key":"KeyA"},{"wheel":[-1.5,2e1]}]"#).unwrap();
        assert!(matches!(&steps[0], Step::Text(text) if text == "Hello 你好 😀\n"));
        assert!(matches!(&steps[1], Step::Key(code, true) if code == "KeyA"));
        assert!(matches!(steps[2], Step::Wheel(-1.5, 20.0)));
    }

    #[test]
    fn malformed_or_unsafe_scripts_fail_before_connecting() {
        for input in [
            r#"[{"wait_ms":01}]"#,
            r#"[{"wait_ms":-1}]"#,
            r#"[{"wait_ms":1, "click":"left"}]"#,
            r#"[{"wheel":[0,1e999]}]"#,
            r#"[{"key":"KeyA"}]"#,
            r#"[{"key":"Unknown", "down":true}]"#,
            r#"[{"down":true, "text":"a"}]"#,
            r#"[{"key":"KeyA", "down":true, "down":false}]"#,
            r#"[{"snapshot":"../escape"}]"#,
            r#"[{"snapshot":"CON"}]"#,
            r#"[{"text":"\uD800"}]"#,
            r#"[{"text":"\uDC00"}]"#,
            r#"[{"combo":[]}]"#,
            r#"[{"wait_ms":1},]"#,
            "[] trailing",
        ] {
            assert!(parse(input).is_err(), "accepted {input}");
        }
    }
}
