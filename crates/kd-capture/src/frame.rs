use crate::{CaptureError, Rect, Result};
use bytes::Bytes;
use std::time::Instant;

/// Pixel layout. YUV formats use video-range BT.709 and 4:2:0 chroma subsampling.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PixelFormat {
    /// Four bytes per pixel, blue, green, red, alpha.
    Bgra,
    /// Y plane followed by interleaved UV; both planes have `Frame::stride`.
    Nv12,
    /// Y, U, V planes; chroma stride is ceil(`Frame::stride` / 2).
    I420,
}

/// Owned top-to-bottom pixels, independent of a platform buffer's lifetime.
#[derive(Clone, Debug)]
pub struct Frame {
    /// Physical pixel width.
    pub width: u32,
    /// Physical pixel height.
    pub height: u32,
    /// Bytes per BGRA row or per Y row. See PixelFormat for chroma layout.
    pub stride: usize,
    /// Actual buffer format, which may differ from the requested preference.
    pub format: PixelFormat,
    /// Contiguous planes including row padding. Chroma height is ceil(height / 2).
    pub data: Bytes,
    /// Monotonic local observation time; no wall-clock adjustments.
    pub timestamp: Instant,
    /// Display-local pixel rectangles changed since the preceding delivered frame.
    /// None means unknown/full refresh; an empty list means unchanged pixels.
    pub dirty_rects: Option<Vec<Rect>>,
}

fn invalid(message: &str) -> CaptureError {
    CaptureError::InvalidInput(message.into())
}

fn product(a: usize, b: usize) -> Result<usize> {
    a.checked_mul(b)
        .ok_or_else(|| invalid("pixel layout overflows address space"))
}

impl Frame {
    /// Validates an externally supplied pixel layout before accessing its bytes.
    pub fn validate(&self) -> Result<()> {
        if self.width == 0 || self.height == 0 {
            return Err(invalid("empty frame"));
        }
        let width = self.width as usize;
        let minimum = match self.format {
            PixelFormat::Bgra => product(width, 4)?,
            PixelFormat::Nv12 => product(width.div_ceil(2), 2)?,
            PixelFormat::I420 => width,
        };
        if self.stride < minimum {
            return Err(invalid("stride is shorter than a pixel row"));
        }
        if self.data.len() < self.buffer_len()? {
            return Err(invalid("pixel buffer is truncated"));
        }
        Ok(())
    }

    fn buffer_len(&self) -> Result<usize> {
        let y = product(self.stride, self.height as usize)?;
        let chroma_height = (self.height as usize).div_ceil(2);
        let extra = match self.format {
            PixelFormat::Bgra => 0,
            PixelFormat::Nv12 => product(self.stride, chroma_height)?,
            PixelFormat::I420 => product(product(self.stride.div_ceil(2), chroma_height)?, 2)?,
        };
        y.checked_add(extra)
            .ok_or_else(|| invalid("pixel layout overflows address space"))
    }

    fn uv(&self, x: usize, y: usize) -> (u8, u8) {
        let base = self.stride * self.height as usize;
        match self.format {
            PixelFormat::Nv12 => {
                let offset = base + (y / 2) * self.stride + (x / 2) * 2;
                (self.data[offset], self.data[offset + 1])
            }
            PixelFormat::I420 => {
                let stride = self.stride.div_ceil(2);
                let offset = (y / 2) * stride + x / 2;
                (
                    self.data[base + offset],
                    self.data[base + stride * (self.height as usize).div_ceil(2) + offset],
                )
            }
            PixelFormat::Bgra => unreachable!("UV access is only used for YUV frames"),
        }
    }

    /// Converts to tightly packed straight-alpha RGBA, suitable for PNG encoding.
    pub fn to_rgba(&self) -> Result<Bytes> {
        self.validate()?;
        let mut rgba = vec![0; product(product(self.width as usize, self.height as usize)?, 4)?];
        for y in 0..self.height as usize {
            for x in 0..self.width as usize {
                let out = (y * self.width as usize + x) * 4;
                if self.format == PixelFormat::Bgra {
                    let input = y * self.stride + x * 4;
                    rgba[out..out + 4].copy_from_slice(&[
                        self.data[input + 2],
                        self.data[input + 1],
                        self.data[input],
                        self.data[input + 3],
                    ]);
                } else {
                    let luma = (f64::from(self.data[y * self.stride + x]) - 16.0) * 255.0 / 219.0;
                    let (u, v) = self.uv(x, y);
                    let u = (f64::from(u) - 128.0) * 255.0 / 224.0;
                    let v = (f64::from(v) - 128.0) * 255.0 / 224.0;
                    rgba[out..out + 4].copy_from_slice(&[
                        byte(luma + 1.5748 * v),
                        byte(luma - 0.187324 * u - 0.468124 * v),
                        byte(luma + 1.8556 * u),
                        255,
                    ]);
                }
            }
        }
        Ok(rgba.into())
    }

    /// Converts layouts. NV12/I420 repacking preserves YUV samples exactly.
    pub fn converted(&self, format: PixelFormat) -> Result<Self> {
        self.validate()?;
        if self.format == format {
            return Ok(self.clone());
        }
        let width = self.width as usize;
        let height = self.height as usize;
        let stride = match format {
            PixelFormat::Bgra => product(width, 4)?,
            PixelFormat::Nv12 => width.div_ceil(2) * 2,
            PixelFormat::I420 => width,
        };
        let mut result = Self {
            stride,
            format,
            data: Bytes::new(),
            ..self.clone()
        };
        if format == PixelFormat::Bgra {
            let mut data = self.to_rgba()?.to_vec();
            for pixel in data.chunks_exact_mut(4) {
                pixel.swap(0, 2);
            }
            result.data = data.into();
            return Ok(result);
        }
        let mut data = vec![0; result.buffer_len()?];
        let rgba = (self.format == PixelFormat::Bgra)
            .then(|| self.to_rgba())
            .transpose()?;
        for y in 0..height {
            for x in 0..width {
                data[y * stride + x] = if let Some(rgba) = &rgba {
                    let offset = (y * width + x) * 4;
                    byte(
                        16.0 + (0.2126 * f64::from(rgba[offset])
                            + 0.7152 * f64::from(rgba[offset + 1])
                            + 0.0722 * f64::from(rgba[offset + 2]))
                            * 219.0
                            / 255.0,
                    )
                } else {
                    self.data[y * self.stride + x]
                };
            }
        }
        for cy in 0..height.div_ceil(2) {
            for cx in 0..width.div_ceil(2) {
                let (u, v) = if let Some(rgba) = &rgba {
                    let (mut r, mut g, mut b, mut count) = (0.0, 0.0, 0.0, 0.0);
                    for y in cy * 2..(cy * 2 + 2).min(height) {
                        for x in cx * 2..(cx * 2 + 2).min(width) {
                            let offset = (y * width + x) * 4;
                            r += f64::from(rgba[offset]);
                            g += f64::from(rgba[offset + 1]);
                            b += f64::from(rgba[offset + 2]);
                            count += 1.0;
                        }
                    }
                    (
                        byte(
                            128.0
                                + (-0.114572 * r - 0.385428 * g + 0.5 * b) / count * 224.0 / 255.0,
                        ),
                        byte(
                            128.0 + (0.5 * r - 0.454153 * g - 0.045847 * b) / count * 224.0 / 255.0,
                        ),
                    )
                } else {
                    self.uv(cx * 2, cy * 2)
                };
                let base = stride * height;
                match format {
                    PixelFormat::Nv12 => {
                        let offset = base + cy * stride + cx * 2;
                        data[offset] = u;
                        data[offset + 1] = v;
                    }
                    PixelFormat::I420 => {
                        let chroma_stride = stride.div_ceil(2);
                        let offset = base + cy * chroma_stride + cx;
                        data[offset] = u;
                        data[offset + chroma_stride * height.div_ceil(2)] = v;
                    }
                    PixelFormat::Bgra => unreachable!(),
                }
            }
        }
        result.data = data.into();
        Ok(result)
    }
}

fn byte(value: f64) -> u8 {
    value.round().clamp(0.0, 255.0) as u8
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(width: u32, height: u32, stride: usize, format: PixelFormat, data: Vec<u8>) -> Frame {
        Frame {
            width,
            height,
            stride,
            format,
            data: data.into(),
            timestamp: Instant::now(),
            dirty_rects: None,
        }
    }

    #[test]
    fn padded_bgra_rows_convert_without_copying_padding() {
        let image = frame(
            1,
            2,
            8,
            PixelFormat::Bgra,
            vec![3, 2, 1, 255, 99, 99, 99, 99, 6, 5, 4, 128, 88, 88, 88, 88],
        );
        assert_eq!(
            image.to_rgba().unwrap().as_ref(),
            [1, 2, 3, 255, 4, 5, 6, 128]
        );
    }

    #[test]
    fn odd_sized_yuv_repacking_preserves_samples_and_honors_padding() {
        let image = frame(
            3,
            3,
            4,
            PixelFormat::Nv12,
            vec![
                16, 81, 235, 99, 16, 81, 235, 99, 16, 81, 235, 99, 128, 128, 90, 240, 128, 128, 90,
                240,
            ],
        );
        let planar = image.converted(PixelFormat::I420).unwrap();
        assert_eq!(planar.stride, 3);
        assert_eq!(planar.data.len(), 17);
        let repacked = planar.converted(PixelFormat::Nv12).unwrap();
        assert_eq!(image.to_rgba().unwrap(), repacked.to_rgba().unwrap());
        assert_eq!(&image.to_rgba().unwrap()[..4], [0, 0, 0, 255]);
    }

    #[test]
    fn neutral_black_and_white_round_trip_through_both_yuv_formats() {
        for value in [0, 255] {
            let image = frame(
                3,
                1,
                12,
                PixelFormat::Bgra,
                [value, value, value, 255].repeat(3),
            );
            for format in [PixelFormat::Nv12, PixelFormat::I420] {
                let converted = image.converted(format).unwrap();
                assert_eq!(converted.to_rgba().unwrap(), image.to_rgba().unwrap());
            }
        }
    }

    #[test]
    fn malformed_external_buffers_fail_before_indexing() {
        assert!(
            frame(3, 3, 3, PixelFormat::Nv12, vec![0; 30])
                .to_rgba()
                .is_err()
        );
        assert!(
            frame(3, 3, 3, PixelFormat::I420, vec![0; 16])
                .to_rgba()
                .is_err()
        );
        assert!(
            frame(1, 2, usize::MAX, PixelFormat::Bgra, vec![])
                .validate()
                .is_err()
        );
        assert!(
            frame(0, 1, 0, PixelFormat::Bgra, vec![])
                .validate()
                .is_err()
        );
    }
}
