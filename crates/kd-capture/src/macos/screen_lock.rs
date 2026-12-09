use objc2_core_foundation::{CFBoolean, CFDictionary, CFString, CFType};
use objc2_core_graphics::CGSessionCopyCurrentDictionary;

/// Reads the lock state of the calling process's Quartz login session.
pub fn macos_screen_locked() -> Option<bool> {
    let dictionary = CGSessionCopyCurrentDictionary()?;
    // SAFETY: Quartz returns a dictionary with CFString keys and CFType values.
    read_lock_state(unsafe { dictionary.cast_unchecked() })
}

fn read_lock_state(dictionary: &CFDictionary<CFString, CFType>) -> Option<bool> {
    let key = CFString::from_str("CGSSessionScreenIsLocked");
    match dictionary.get(&key) {
        None => Some(false),
        Some(value) => value
            .downcast::<CFBoolean>()
            .ok()
            .map(|value| value.as_bool()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn session_lock_key_can_be_absent_or_boolean() {
        let key = CFString::from_str("CGSSessionScreenIsLocked");
        let unlocked = CFDictionary::from_slices(&[], &[]);
        let locked = CFDictionary::from_slices(&[&*key], &[CFBoolean::new(true).as_ref()]);
        let invalid = CFDictionary::from_slices(&[&*key], &[key.as_ref()]);
        assert_eq!(read_lock_state(&unlocked), Some(false));
        assert_eq!(read_lock_state(&locked), Some(true));
        assert_eq!(read_lock_state(&invalid), None);
    }
}
