use crate::{Error, Result};
use std::{
    ffi::{CStr, c_char, c_int},
    sync::OnceLock,
};

unsafe extern "C" {
    fn kd_alsa_load(library: *const c_char, error: *mut c_char, error_size: usize) -> c_int;
}

pub(super) fn ensure_loaded() -> Result<()> {
    static LOADED: OnceLock<std::result::Result<(), String>> = OnceLock::new();
    match LOADED.get_or_init(|| load(c"libasound.so.2")) {
        Ok(()) => Ok(()),
        Err(error) => Err(Error::Platform(format!("ALSA unavailable: {error}"))),
    }
}

fn load(library: &CStr) -> std::result::Result<(), String> {
    let mut error = [0; 512];
    // SAFETY: The library name is NUL-terminated and the C loader writes at
    // most error.len() bytes, including a terminator on failure.
    if unsafe { kd_alsa_load(library.as_ptr(), error.as_mut_ptr(), error.len()) } == 0 {
        return Ok(());
    }
    // SAFETY: The error buffer is NUL-terminated.
    Err(unsafe { CStr::from_ptr(error.as_ptr()) }
        .to_string_lossy()
        .into_owned())
}

#[cfg(test)]
mod tests {
    use super::*;
    use alsa::{
        Direction, ValueOr,
        pcm::{Access, Format, HwParams, PCM},
    };

    #[test]
    fn reports_a_missing_library_or_symbol() {
        let name = "libmissing-alsa-test.so.2";
        let error = load(c"libmissing-alsa-test.so.2").unwrap_err();
        assert!(
            error
                .strip_prefix(name)
                .is_some_and(|reason| reason.len() > 2),
            "{error}"
        );

        let error = load(c"libc.so.6").unwrap_err();
        assert!(
            error.starts_with("libc.so.6: missing symbol snd_"),
            "{error}"
        );
    }

    #[test]
    fn loads_alsa_and_writes_a_pcm_frame() {
        ensure_loaded().unwrap();
        let pcm = PCM::new("null", Direction::Playback, false).unwrap();
        {
            let params = HwParams::any(&pcm).unwrap();
            params.set_access(Access::RWInterleaved).unwrap();
            params.set_format(Format::s16()).unwrap();
            params.set_channels(2).unwrap();
            params.set_rate(48_000, ValueOr::Nearest).unwrap();
            pcm.hw_params(&params).unwrap();
        }
        pcm.prepare().unwrap();
        assert_eq!(pcm.io_i16().unwrap().writei(&[0, 0]).unwrap(), 1);
    }
}
