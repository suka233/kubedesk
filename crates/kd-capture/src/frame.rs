use crate::{CaptureError, Rect, Result};
use bytes::Bytes;
#[cfg(all(feature = "native", target_os = "macos"))]
use std::sync::{Arc, Mutex};
use std::{
    ops::{Deref, DerefMut},
    time::Instant,
};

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

/// A retained native display buffer that can cross from capture to the encoder worker.
#[derive(Clone, Debug)]
pub enum NativeFrame {
    /// An owned texture reference. The texture's `GetDevice` supplies the owning device.
    #[cfg(all(feature = "native", target_os = "windows"))]
    D3d11(windows::Win32::Graphics::Direct3D11::ID3D11Texture2D),
    /// A retained, read-only-for-consumers Core Video buffer.
    #[cfg(all(feature = "native", target_os = "macos"))]
    Macos(MacPixelBuffer),
}

/// Retains a Core Video pixel buffer until every frame consumer releases it.
#[cfg(all(feature = "native", target_os = "macos"))]
#[derive(Clone, Debug)]
pub struct MacPixelBuffer(Arc<Mutex<RetainedPixelBuffer>>);

#[cfg(all(feature = "native", target_os = "macos"))]
#[derive(Debug)]
struct RetainedPixelBuffer {
    buffer: objc2_core_foundation::CFRetained<objc2_core_video::CVPixelBuffer>,
    surface: Option<objc2_core_foundation::CFRetained<objc2_io_surface::IOSurfaceRef>>,
    _capture_slot: Option<tokio::sync::OwnedSemaphorePermit>,
}

#[cfg(all(feature = "native", target_os = "macos"))]
// SAFETY: Core Video retains and IOSurface use counts can be released on any
// thread. The lease mutex serializes access to the buffer.
unsafe impl Send for RetainedPixelBuffer {}

#[cfg(all(feature = "native", target_os = "macos"))]
impl Drop for RetainedPixelBuffer {
    fn drop(&mut self) {
        if let Some(surface) = &self.surface {
            surface.decrement_use_count();
        }
    }
}

#[cfg(all(feature = "native", target_os = "macos"))]
impl MacPixelBuffer {
    /// Takes ownership of a retained pixel buffer for read-only use by capture consumers.
    ///
    /// # Safety
    /// While this lease or any clone exists, the producer may not access or reuse the
    /// buffer's storage. Core Video retain and release may run on different threads.
    pub unsafe fn new(
        buffer: objc2_core_foundation::CFRetained<objc2_core_video::CVPixelBuffer>,
    ) -> Self {
        let surface = objc2_core_video::CVPixelBufferGetIOSurface(Some(&buffer));
        Self::retain(buffer, surface, None)
    }

    pub(crate) unsafe fn with_capture_slot(
        buffer: objc2_core_foundation::CFRetained<objc2_core_video::CVPixelBuffer>,
        surface: objc2_core_foundation::CFRetained<objc2_io_surface::IOSurfaceRef>,
        slot: tokio::sync::OwnedSemaphorePermit,
    ) -> Self {
        Self::retain(buffer, Some(surface), Some(slot))
    }

    fn retain(
        buffer: objc2_core_foundation::CFRetained<objc2_core_video::CVPixelBuffer>,
        surface: Option<objc2_core_foundation::CFRetained<objc2_io_surface::IOSurfaceRef>>,
        slot: Option<tokio::sync::OwnedSemaphorePermit>,
    ) -> Self {
        // Hold the backing surface in use across the producer and consumer processes.
        if let Some(surface) = &surface {
            surface.increment_use_count();
        }
        Self(Arc::new(Mutex::new(RetainedPixelBuffer {
            buffer,
            surface,
            _capture_slot: slot,
        })))
    }

    /// Lends the buffer for read-only use for one call, serializing Rust borrows of it.
    /// The callback must not re-enter this lease.
    pub fn with_pixel_buffer<Output>(
        &self,
        use_buffer: impl FnOnce(&objc2_core_video::CVPixelBuffer) -> Output,
    ) -> Output {
        let buffer = self.0.lock().expect("pixel buffer lease poisoned");
        use_buffer(&buffer.buffer)
    }
}

/// Owned top-to-bottom pixels or a retained native surface.
#[derive(Clone, Debug)]
pub struct Frame {
    /// Geometry, capture time, and optional CPU pixels. `cpu.data` may be empty for a native-only frame.
    pub cpu: CpuFrame,
    /// Optional native surface with the same geometry and format as this frame.
    pub native: Option<NativeFrame>,
}

/// CPU pixel planes and geometry, also used by cameras and desktop helpers.
#[derive(Clone, Debug)]
pub struct CpuFrame {
    /// Physical pixel width.
    pub width: u32,
    /// Physical pixel height.
    pub height: u32,
    /// Bytes per BGRA or Y row. See PixelFormat for chroma layout.
    pub stride: usize,
    /// Actual pixel format, which may differ from the requested preference.
    pub format: PixelFormat,
    /// Contiguous pixel planes, including padding.
    pub data: Bytes,
    /// Monotonic local observation time; no wall-clock adjustments.
    pub timestamp: Instant,
    /// Display-local pixel rectangles changed since the preceding delivered frame.
    /// None means unknown/full refresh; an empty list means unchanged pixels.
    pub dirty_rects: Option<Vec<Rect>>,
}

impl From<CpuFrame> for Frame {
    fn from(frame: CpuFrame) -> Self {
        Self {
            cpu: frame,
            native: None,
        }
    }
}

impl Deref for Frame {
    type Target = CpuFrame;

    fn deref(&self) -> &Self::Target {
        &self.cpu
    }
}

impl DerefMut for Frame {
    fn deref_mut(&mut self) -> &mut Self::Target {
        &mut self.cpu
    }
}

fn invalid(message: &str) -> CaptureError {
    CaptureError::InvalidInput(message.into())
}

fn product(a: usize, b: usize) -> Result<usize> {
    a.checked_mul(b)
        .ok_or_else(|| invalid("pixel layout overflows address space"))
}

fn validate_cpu(
    width: u32,
    height: u32,
    stride: usize,
    format: PixelFormat,
    len: usize,
) -> Result<()> {
    if width == 0 || height == 0 {
        return Err(invalid("empty frame"));
    }
    let width = width as usize;
    let minimum = match format {
        PixelFormat::Bgra => product(width, 4)?,
        PixelFormat::Nv12 => product(width.div_ceil(2), 2)?,
        PixelFormat::I420 => width,
    };
    if stride < minimum {
        return Err(invalid("stride is shorter than a pixel row"));
    }
    if len < buffer_len(height, stride, format)? {
        return Err(invalid("pixel buffer is truncated"));
    }
    Ok(())
}

fn buffer_len(height: u32, stride: usize, format: PixelFormat) -> Result<usize> {
    let luma = product(stride, height as usize)?;
    let chroma_height = (height as usize).div_ceil(2);
    let chroma = match format {
        PixelFormat::Bgra => 0,
        PixelFormat::Nv12 => product(stride, chroma_height)?,
        PixelFormat::I420 => product(product(stride.div_ceil(2), chroma_height)?, 2)?,
    };
    luma.checked_add(chroma)
        .ok_or_else(|| invalid("pixel layout overflows address space"))
}

impl Frame {
    /// Whether this frame has a native surface but no readable CPU pixels.
    pub fn is_native_only(&self) -> bool {
        self.native.is_some() && self.data.is_empty()
    }

    /// Converts CPU pixels and retains the native surface only if the format is unchanged.
    pub fn converted(&self, format: PixelFormat) -> Result<Self> {
        let cpu = self.cpu.converted(format)?;
        let native = if self.format == format {
            self.native.clone()
        } else {
            None
        };
        Ok(Self { cpu, native })
    }
}

impl CpuFrame {
    /// Validates the CPU pixel layout before accessing its bytes.
    pub fn validate(&self) -> Result<()> {
        validate_cpu(
            self.width,
            self.height,
            self.stride,
            self.format,
            self.data.len(),
        )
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
        let mut data = vec![0; buffer_len(result.height, result.stride, result.format)?];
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
        CpuFrame {
            width,
            height,
            stride,
            format,
            data: data.into(),
            timestamp: Instant::now(),
            dirty_rects: None,
        }
        .into()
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
