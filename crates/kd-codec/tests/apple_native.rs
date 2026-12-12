#![cfg(all(target_os = "macos", feature = "platform"))]

use std::{
    ptr::{self, NonNull},
    slice,
    time::Duration,
};

use kd_codec::{
    CodecKind, EncoderConfig, Error, NativeFrame, NativeSurface, PixelFormat, available_decoders,
    available_encoders, create_decoder_with_info, create_encoder_with_info, i420_to_bgra,
};
use objc2_core_foundation::{CFDictionary, CFRetained, CFString, CFType};
use objc2_core_video::*;

const WIDTH: usize = 384;
const HEIGHT: usize = 128;
const BAR_WIDTH: usize = 64;

const COLORS: [([u8; 3], [u8; 3]); 6] = [
    ([16, 128, 128], [0, 0, 0]),
    ([235, 128, 128], [255, 255, 255]),
    ([126, 128, 128], [128, 128, 128]),
    ([63, 102, 240], [0, 0, 255]),
    ([173, 42, 26], [0, 255, 0]),
    ([32, 240, 118], [255, 0, 0]),
];

fn image() -> CFRetained<CVPixelBuffer> {
    let mut image = ptr::null_mut();
    // SAFETY: The IOSurface key takes a dictionary and Create writes an owned image to image.
    unsafe {
        let surface = CFDictionary::<CFString, CFType>::empty();
        let attributes = CFDictionary::<CFString, CFType>::from_slices(
            &[kCVPixelBufferIOSurfacePropertiesKey],
            &[surface.as_ref()],
        );
        assert_eq!(
            CVPixelBufferCreate(
                None,
                WIDTH,
                HEIGHT,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                Some(attributes.as_opaque()),
                NonNull::from(&mut image),
            ),
            kCVReturnSuccess
        );
    }
    // SAFETY: On success Core Video transfers one reference to the buffer.
    let image = unsafe { CFRetained::from_raw(NonNull::new(image).expect("pixel buffer")) };
    let flags = CVPixelBufferLockFlags(0);
    // SAFETY: The test owns and exclusively accesses this buffer until it is unlocked.
    unsafe {
        assert_eq!(
            CVPixelBufferLockBaseAddress(&image, flags),
            kCVReturnSuccess
        );
        for (plane, rows) in [(0, HEIGHT), (1, HEIGHT / 2)] {
            let base = CVPixelBufferGetBaseAddressOfPlane(&image, plane).cast::<u8>();
            let pitch = CVPixelBufferGetBytesPerRowOfPlane(&image, plane);
            assert!(!base.is_null() && pitch >= WIDTH);
            for row in slice::from_raw_parts_mut(base, pitch * rows).chunks_exact_mut(pitch) {
                for (bar, (yuv, _)) in row[..WIDTH].chunks_exact_mut(BAR_WIDTH).zip(COLORS) {
                    if plane == 0 {
                        bar.fill(yuv[0]);
                    } else {
                        for uv in bar.chunks_exact_mut(2) {
                            uv.copy_from_slice(&yuv[1..]);
                        }
                    }
                }
            }
        }
        assert_eq!(
            CVPixelBufferUnlockBaseAddress(&image, flags),
            kCVReturnSuccess
        );
        for (key, value) in [
            (
                kCVImageBufferColorPrimariesKey,
                kCVImageBufferColorPrimaries_ITU_R_709_2,
            ),
            (
                kCVImageBufferTransferFunctionKey,
                kCVImageBufferTransferFunction_ITU_R_709_2,
            ),
            (
                kCVImageBufferYCbCrMatrixKey,
                kCVImageBufferYCbCrMatrix_ITU_R_709_2,
            ),
        ] {
            image.set_attachment(key, value.as_ref(), CVAttachmentMode::ShouldPropagate);
        }
    }
    image
}

#[test]
fn iosurface_bt709_video_range_roundtrip() -> kd_codec::Result<()> {
    let image = image();
    let encoders = available_encoders();
    let decoders = available_decoders();
    for kind in [CodecKind::H264, CodecKind::H265] {
        let (Some(&send), Some(&receive)) = (
            encoders
                .iter()
                .find(|codec| codec.kind == kind && codec.hardware),
            decoders
                .iter()
                .find(|codec| codec.kind == kind && codec.hardware),
        ) else {
            println!("SKIP {kind:?}: hardware encoder and decoder required");
            continue;
        };
        let config = EncoderConfig {
            width: WIDTH as u32,
            height: HEIGHT as u32,
            framerate: 120,
            bitrate_kbps: 30_000,
            ..EncoderConfig::default()
        };
        let mut encoder = create_encoder_with_info(send, config)?;
        let mut decoder = create_decoder_with_info(receive)?;
        assert!(encoder.supports_native_frames());
        let mut input = NativeFrame {
            surface: NativeSurface::Macos(&image),
            width: WIDTH as u32,
            height: HEIGHT as u32,
            format: PixelFormat::Bgra,
            pts: 1_000_000,
        };
        assert!(matches!(
            encoder.encode_native(&input, false),
            Err(Error::UnsupportedNativeFrame)
        ));
        input.format = PixelFormat::Nv12;
        for (index, game_mode) in [false, true, false].into_iter().enumerate() {
            encoder.set_game_mode(game_mode)?;
            if index > 0 {
                assert!(matches!(
                    encoder.encode_native(&input, false),
                    Err(Error::InvalidFrame(_))
                ));
                input.pts += 8_333;
            }
            let (packets, timing) = encoder.encode_native(&input, false)?;
            let [packet] = packets.as_slice() else {
                panic!("expected one compressed frame")
            };
            assert_eq!(packet.pts, input.pts);
            assert!(
                packet.keyframe,
                "{kind:?} profile change must produce a keyframe"
            );
            let timing = timing.expect("native stage timings");
            assert_eq!(timing.color_conversion, Duration::ZERO);
            assert_eq!(timing.input_sample, Duration::ZERO);
            let decoded = decoder.decode(packet)?.expect("decoded color bars");
            let bgra = i420_to_bgra(&decoded.as_raw())?;
            let mut yuv_error = 0;
            let mut bgr_error = 0;
            for (bar, (yuv, bgr)) in COLORS.into_iter().enumerate() {
                let x = bar * BAR_WIDTH + BAR_WIDTH / 2;
                let y = HEIGHT / 2;
                for (plane, expected) in yuv.into_iter().enumerate() {
                    let scale = if plane == 0 { 1 } else { 2 };
                    let sample =
                        decoded.planes[plane][(y / scale) * decoded.strides[plane] + x / scale];
                    yuv_error = yuv_error.max(sample.abs_diff(expected));
                }
                let offset = (y * WIDTH + x) * 4;
                for (&actual, expected) in bgra[offset..offset + 3].iter().zip(bgr) {
                    bgr_error = bgr_error.max(actual.abs_diff(expected));
                }
            }
            println!(
                "{kind:?}, game={game_mode}: max YUV error {yuv_error}, max BGR error {bgr_error}"
            );
            assert!(
                yuv_error <= 4 && bgr_error <= 8,
                "{kind:?}: native color roundtrip"
            );
        }
    }
    Ok(())
}
