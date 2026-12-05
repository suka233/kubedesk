//! Helpers for assertions on PTY output.

/// Strips terminal sequences and normalizes CR and CRLF to LF. ConPTY can use
/// cursor positioning in place of a newline after printing a command's output.
pub fn terminal_lines(output: &str) -> String {
    let mut text = String::new();
    let mut chars = output.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '\u{1b}' => match chars.next() {
                Some('[') => {
                    let end = chars.find(|c| ('@'..='~').contains(c));
                    if matches!(end, Some('B' | 'E' | 'H' | 'd' | 'f')) {
                        text.push('\n');
                    }
                }
                Some(']') => {
                    while let Some(c) = chars.next() {
                        if c == '\u{7}' || (c == '\u{1b}' && chars.next_if_eq(&'\\').is_some()) {
                            break;
                        }
                    }
                }
                Some('D' | 'E') => text.push('\n'),
                _ => {}
            },
            '\r' => {
                chars.next_if_eq(&'\n');
                text.push('\n');
            }
            c => text.push(c),
        }
    }
    text
}

#[cfg(test)]
mod tests {
    use super::terminal_lines;

    #[test]
    fn terminal_lines_handles_cursor_moves_from_newer_windows_consoles() {
        let output = "\u{1b}[?9001h\u{1b}[m\u{1b}]0;Command Prompt\u{7}\u{1b}[?25l\
                      Microsoft Windows\r\n\u{1b}[4;1HC:\\>echo hello\r\nhello\u{1b}[7;1HC:\\>exit\r\n";
        let lines = terminal_lines(output);
        assert!(lines.split_inclusive('\n').any(|line| line == "hello\n"));
        assert!(!lines.contains('\u{1b}'));
        assert!(!lines.contains('\r'));
    }

    #[test]
    fn terminal_lines_preserves_text_around_non_positioning_sequences() {
        let output = "echo \u{1b}[32mhello\u{1b}[m\r\nhe\u{1b}]0;Example\u{1b}\\llo\r";
        assert_eq!(terminal_lines(output), "echo hello\nhello\n");
    }
}
