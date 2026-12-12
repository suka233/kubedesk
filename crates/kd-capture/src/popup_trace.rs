//! Opt-in timing of the colored menu marker used by the application-view fixture.

use std::{sync::OnceLock, time::Instant};

use crate::{Frame, PixelFormat};

/// Enables pixel and timing probes only in fixture runs.
pub fn enabled() -> bool {
    static ENABLED: OnceLock<bool> = OnceLock::new();
    *ENABLED.get_or_init(|| {
        cfg!(target_os = "macos")
            && std::env::var_os("KD_APP_VIEW_POPUP_TRACE").is_some_and(|v| v == "1")
    })
}

/// Converts a local monotonic observation to the fixture's boot-relative clock.
pub fn uptime_us(at: Instant) -> u64 {
    #[cfg(target_os = "macos")]
    {
        unsafe extern "C" {
            fn clock_gettime_nsec_np(clock: std::ffi::c_uint) -> u64;
        }
        const CLOCK_UPTIME_RAW: std::ffi::c_uint = 8;
        static ANCHOR: OnceLock<(Instant, u64)> = OnceLock::new();
        let &(anchor, ns) = ANCHOR.get_or_init(|| {
            // Use the closest pair of clock reads even if a thread is preempted.
            (0..4)
                .map(|_| {
                    let before = Instant::now();
                    // SAFETY: This Darwin clock query takes only a clock identifier.
                    let ns = unsafe { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) };
                    let span = before.elapsed();
                    (span, before + span / 2, ns)
                })
                .min_by_key(|(span, _, _)| *span)
                .map(|(_, instant, ns)| (instant, ns))
                .expect("four clock samples")
        });
        let ns = if at >= anchor {
            ns + at.duration_since(anchor).as_nanos() as u64
        } else {
            ns.saturating_sub(anchor.duration_since(at).as_nanos() as u64)
        };
        ns / 1_000
    }
    #[cfg(not(target_os = "macos"))]
    {
        static START: OnceLock<Instant> = OnceLock::new();
        at.saturating_duration_since(*START.get_or_init(|| at))
            .as_micros() as u64
    }
}

/// Matches the adjacent magenta and green rectangles in a captured sample.
pub fn in_capture(frame: &Frame) -> bool {
    let width = frame.width.div_ceil(2) as usize;
    let height = frame.height.div_ceil(2) as usize;
    let stride = frame.stride;
    let chroma = stride * frame.height as usize;
    match frame.format {
        PixelFormat::Bgra => marker(width, height, |x, y| {
            let offset = 2 * y * stride + 8 * x;
            let (b, g, r) = (
                frame.data[offset],
                frame.data[offset + 1],
                frame.data[offset + 2],
            );
            (r > 170 && b > 170 && g < 95, g > 170 && r < 95 && b < 95)
        }),
        PixelFormat::Nv12 => marker(width, height, |x, y| {
            let offset = chroma + y * stride + 2 * x;
            colors(frame.data[offset], frame.data[offset + 1])
        }),
        PixelFormat::I420 => {
            let stride = stride.div_ceil(2);
            let (u, v) = frame.data[chroma..].split_at(stride * height);
            in_i420(width, u, v, stride, stride)
        }
    }
}

/// Matches the same marker in the chroma planes of decoded video.
pub fn in_i420(width: usize, u: &[u8], v: &[u8], u_stride: usize, v_stride: usize) -> bool {
    marker(
        width,
        (u.len() / u_stride).min(v.len() / v_stride),
        |x, y| colors(u[y * u_stride + x], v[y * v_stride + x]),
    )
}

fn colors(u: u8, v: u8) -> (bool, bool) {
    (u > 170 && v > 170, u < 95 && v < 80)
}

fn marker(width: usize, height: usize, pixel: impl Fn(usize, usize) -> (bool, bool)) -> bool {
    (0..height).step_by(2).any(|y| {
        (0..width.saturating_sub(16))
            .step_by(2)
            .any(|x| pixel(x, y).0 && pixel(x + 4, y).0 && pixel(x + 12, y).1 && pixel(x + 16, y).1)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::CpuFrame;

    #[test]
    fn matches_the_same_marker_in_capture_and_decoded_chroma() {
        let u = [
            200, 200, 200, 200, 200, 128, 128, 128, 128, 128, 128, 128, 28, 28, 28, 28, 28,
        ];
        let v = u;
        let mut nv12 = vec![0; 68];
        nv12.extend(u.into_iter().zip(v).flat_map(|(u, v)| [u, v]));
        let frame = CpuFrame {
            width: 34,
            height: 2,
            stride: 34,
            format: PixelFormat::Nv12,
            data: nv12.into(),
            timestamp: Instant::now(),
            dirty_rects: None,
        };
        assert!(in_capture(&frame.into()));
        assert!(in_i420(17, &u, &v, 17, 17));
        assert!(!in_i420(17, &u, &[128; 17], 17, 17));
    }
}
