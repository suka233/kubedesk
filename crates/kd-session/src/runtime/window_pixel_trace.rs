use std::sync::OnceLock;

use kd_proto::v1::Codec;

pub(super) fn enabled() -> bool {
    static ENABLED: OnceLock<bool> = OnceLock::new();
    *ENABLED.get_or_init(|| std::env::var_os("KD_APP_VIEW_PIXEL_TRACE").is_some_and(|v| v == "1"))
}

#[cfg(target_os = "macos")]
pub(super) fn encoder_input(display_id: u64, codec: Codec, pts_us: i64, frame: &kd_capture::Frame) {
    match frame.converted(kd_capture::PixelFormat::Bgra) {
        Ok(frame) => log_bgra(
            "encoder_input",
            display_id,
            codec,
            pts_us,
            (frame.width, frame.height),
            frame.stride,
            &frame.data,
        ),
        Err(error) => {
            tracing::info!(display_id, ?codec, pts_us, %error, "could not inspect app view encoder input")
        }
    }
}

#[cfg(target_os = "windows")]
pub(super) fn decoder_output(frame: &super::PresentationFrame, codec: Codec) {
    let super::PresentationFrame {
        display_id,
        pts_us,
        width,
        height,
        ..
    } = *frame;
    match frame.bgra() {
        Ok(bgra) => log_bgra(
            if frame.native().is_some() {
                "dxgi_decoder_output"
            } else {
                "cpu_decoder_output"
            },
            display_id,
            codec,
            pts_us,
            (width, height),
            width as usize * 4,
            &bgra,
        ),
        Err(error) => {
            tracing::info!(display_id, ?codec, pts_us, %error, "could not inspect app view decoder output")
        }
    }
}

fn log_bgra(
    stage: &str,
    display_id: u64,
    codec: Codec,
    pts_us: i64,
    (width, height): (u32, u32),
    stride: usize,
    bgra: &[u8],
) {
    let (non_dark_pixels, rgb_max, alpha_min, alpha_max) =
        summarize_bgra((width, height), stride, bgra);
    tracing::info!(
        stage,
        display_id,
        ?codec,
        pts_us,
        width,
        height,
        non_dark_pixels,
        rgb_max,
        alpha_min,
        alpha_max,
        "app view first frame pixel summary"
    );
}

fn summarize_bgra((width, height): (u32, u32), stride: usize, bgra: &[u8]) -> (usize, u8, u8, u8) {
    let row_bytes = width as usize * 4;
    let mut non_dark = 0;
    let mut rgb_max = 0;
    let mut alpha_min = u8::MAX;
    let mut alpha_max = 0;
    for row in bgra.chunks_exact(stride).take(height as usize) {
        for pixel in row[..row_bytes].chunks_exact(4) {
            let brightest = pixel[0].max(pixel[1]).max(pixel[2]);
            non_dark += usize::from(brightest > 16);
            rgb_max = rgb_max.max(brightest);
            alpha_min = alpha_min.min(pixel[3]);
            alpha_max = alpha_max.max(pixel[3]);
        }
    }
    (non_dark, rgb_max, alpha_min, alpha_max)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reports_visible_pixels_and_alpha_without_counting_stride_padding() {
        let bgra = [
            0, 0, 0, 255, 16, 0, 0, 0, 255, 255, 255, 255, 0, 0, 17, 0, 32, 0, 0, 255, 255, 255,
            255, 255,
        ];
        assert_eq!(summarize_bgra((2, 2), 12, &bgra), (2, 32, 0, 255));
    }
}
