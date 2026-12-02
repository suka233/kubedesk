use kd_codec::{DecodedFrame, Error, PixelFormat, Plane, RawFrame, i420_to_bgra, to_i420};

fn bgra_frame(width: u32, height: u32, stride: usize, pixels: &[u8]) -> RawFrame<'_> {
    RawFrame {
        width,
        height,
        format: PixelFormat::Bgra,
        planes: [
            Plane {
                data: pixels,
                stride,
            },
            Plane::default(),
            Plane::default(),
        ],
        pts: 123_456,
    }
}

#[test]
fn bt709_limited_reference_colors() -> kd_codec::Result<()> {
    for (bgra, expected) in [
        ([0, 0, 0, 0], [16, 128, 128]),
        ([255, 255, 255, 255], [235, 128, 128]),
        ([0, 0, 255, 127], [63, 102, 240]),
        ([0, 255, 0, 255], [173, 42, 26]),
        ([255, 0, 0, 255], [32, 240, 118]),
    ] {
        let pixels = bgra.repeat(4);
        let frame = to_i420(&bgra_frame(2, 2, 8, &pixels))?;
        for (plane, value) in frame.planes.iter().zip(expected) {
            assert!(
                plane.iter().all(|&sample| sample.abs_diff(value) <= 1),
                "{bgra:?}: {plane:?} vs {value}"
            );
        }
        let restored = i420_to_bgra(&frame.as_raw())?;
        for pixel in restored.chunks_exact(4) {
            assert_eq!(pixel[3], 255);
            for channel in 0..3 {
                assert!(
                    pixel[channel].abs_diff(bgra[channel]) <= 3,
                    "{pixel:?} vs {bgra:?}"
                );
            }
        }
    }
    Ok(())
}

#[test]
fn odd_dimensions_and_padded_bgra_round_trip() -> kd_codec::Result<()> {
    let palette = [[32, 100, 210, 8], [210, 50, 35, 128], [80, 150, 70, 255]];
    for (width, height) in [(1, 1), (1, 5), (7, 1), (3, 5), (1366, 767)] {
        let row_bytes = width as usize * 4;
        let stride = row_bytes + 17;
        let mut pixels = vec![0xa5; stride * (height as usize - 1) + row_bytes];
        for y in 0..height as usize {
            for x in 0..width as usize {
                pixels[y * stride + x * 4..][..4]
                    .copy_from_slice(&palette[(x / 2 + y / 2) % palette.len()]);
            }
        }
        let frame = to_i420(&bgra_frame(width, height, stride, &pixels))?;
        assert_eq!(frame.pts, 123_456);
        assert_eq!(
            frame.planes[1].len(),
            width.div_ceil(2) as usize * height.div_ceil(2) as usize
        );
        let restored = i420_to_bgra(&frame.as_raw())?;
        let mut squared_error = 0u64;
        let mut max_error = 0u8;
        for y in 0..height as usize {
            for x in 0..width as usize {
                for channel in 0..3 {
                    let error = pixels[y * stride + x * 4 + channel]
                        .abs_diff(restored[(y * width as usize + x) * 4 + channel]);
                    max_error = max_error.max(error);
                    squared_error += u64::from(error).pow(2);
                }
            }
        }
        let mse = squared_error as f64 / (f64::from(width) * f64::from(height) * 3.0);
        assert!(
            mse <= 4.0 && max_error <= 4,
            "{width}x{height}: MSE {mse}, max error {max_error}"
        );
    }
    Ok(())
}

#[test]
fn nv12_deinterleaving_and_i420_copy_respect_odd_strides() -> kd_codec::Result<()> {
    for (width, height) in [(1, 1), (3, 5), (1366, 767)] {
        let width = width as usize;
        let height = height as usize;
        let cw = width.div_ceil(2);
        let ch = height.div_ceil(2);
        let y_stride = width + 13;
        let uv_stride = cw * 2 + 9;
        let mut y = vec![0xee; y_stride * (height - 1) + width];
        let mut uv = vec![0xee; uv_stride * (ch - 1) + cw * 2];
        for row in 0..height {
            for col in 0..width {
                y[row * y_stride + col] = 16 + ((row + col) % 220) as u8;
            }
        }
        for row in 0..ch {
            for col in 0..cw {
                uv[row * uv_stride + col * 2] = 40 + ((row + col) % 90) as u8;
                uv[row * uv_stride + col * 2 + 1] = 150 + ((row + col) % 90) as u8;
            }
        }
        let raw = RawFrame {
            width: width as u32,
            height: height as u32,
            format: PixelFormat::Nv12,
            planes: [
                Plane {
                    data: &y,
                    stride: y_stride,
                },
                Plane {
                    data: &uv,
                    stride: uv_stride,
                },
                Plane::default(),
            ],
            pts: 42,
        };
        let packed = to_i420(&raw)?;
        for row in 0..height {
            assert_eq!(
                &packed.planes[0][row * width..][..width],
                &y[row * y_stride..][..width]
            );
        }
        for row in 0..ch {
            for col in 0..cw {
                assert_eq!(
                    packed.planes[1][row * cw + col],
                    uv[row * uv_stride + col * 2]
                );
                assert_eq!(
                    packed.planes[2][row * cw + col],
                    uv[row * uv_stride + col * 2 + 1]
                );
            }
        }
        let strides = [width + 3, cw + 5, cw + 7];
        let mut padded = DecodedFrame {
            width: width as u32,
            height: height as u32,
            planes: std::array::from_fn(|i| {
                vec![0xdd; strides[i] * (if i == 0 { height } else { ch })]
            }),
            strides,
            pts: 42,
        };
        for (i, &stride) in strides.iter().enumerate() {
            let row_bytes = packed.strides[i];
            for (row, source) in packed.planes[i].chunks_exact(row_bytes).enumerate() {
                padded.planes[i][row * stride..][..row_bytes].copy_from_slice(source);
            }
            let rows = if i == 0 { height } else { ch };
            padded.planes[i].truncate(stride * (rows - 1) + row_bytes);
        }
        let copied = to_i420(&padded.as_raw())?;
        assert_eq!(copied.planes, packed.planes);
        assert_eq!(
            i420_to_bgra(&padded.as_raw())?,
            i420_to_bgra(&packed.as_raw())?
        );
    }
    Ok(())
}

#[test]
fn malformed_layouts_return_errors() -> kd_codec::Result<()> {
    let pixels = vec![0u8; 4 * 3 * 5];
    let good = bgra_frame(3, 5, 12, &pixels);
    good.validate()?;
    let mut bad = good;
    bad.planes[0].data = &pixels[..pixels.len() - 1];
    assert!(matches!(to_i420(&bad), Err(Error::InvalidFrame(_))));
    bad = good;
    bad.planes[0].stride = 11;
    assert!(to_i420(&bad).is_err());
    bad = good;
    bad.planes[0].stride = usize::MAX;
    assert!(to_i420(&bad).is_err());
    bad = good;
    bad.width = 0;
    assert!(to_i420(&bad).is_err());
    bad = good;
    bad.width = u32::MAX;
    assert!(to_i420(&bad).is_err());
    bad = good;
    bad.planes[2] = Plane {
        data: &[1],
        stride: 1,
    };
    assert!(to_i420(&bad).is_err());
    assert!(i420_to_bgra(&good).is_err());
    let mut i420 = DecodedFrame::new(3, 5, 0)?;
    i420.planes[2].pop();
    assert!(to_i420(&i420.as_raw()).is_err());
    let nv12 = RawFrame {
        format: PixelFormat::Nv12,
        ..good
    };
    assert!(to_i420(&nv12).is_err());
    Ok(())
}
