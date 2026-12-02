use crate::{Error, Result};

/// Supported 8-bit pixel layouts. YUV samples use BT.709 limited range.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PixelFormat {
    /// One plane with B, G, R, A bytes; alpha is ignored during encoding.
    Bgra,
    /// Luma followed by a plane of interleaved U, V bytes.
    Nv12,
    /// Separate Y, U, V planes with 4:2:0 chroma subsampling.
    I420,
}

/// A borrowed plane and its positive byte stride.
#[derive(Clone, Copy, Debug, Default)]
pub struct Plane<'a> {
    pub data: &'a [u8],
    pub stride: usize,
}

/// A borrowed frame, independent of any capture backend.
///
/// Plane order follows [`PixelFormat`]; unused entries are empty. Chroma width
/// and height round up for odd dimensions. The last row need not include padding.
#[derive(Clone, Copy, Debug)]
pub struct RawFrame<'a> {
    pub width: u32,
    pub height: u32,
    pub format: PixelFormat,
    pub planes: [Plane<'a>; 3],
    /// Presentation timestamp in microseconds.
    pub pts: i64,
}

impl RawFrame<'_> {
    /// Validate dimensions, strides, and plane lengths before conversion or FFI.
    pub fn validate(&self) -> Result<()> {
        validate_dimensions(self.width, self.height)?;
        let width = self.width as usize;
        let height = self.height as usize;
        let chroma_width = width.div_ceil(2);
        let chroma_height = height.div_ceil(2);
        let layouts: &[(usize, usize)] = match self.format {
            PixelFormat::Bgra => &[(width * 4, height)],
            PixelFormat::Nv12 => &[(width, height), (chroma_width * 2, chroma_height)],
            PixelFormat::I420 => &[
                (width, height),
                (chroma_width, chroma_height),
                (chroma_width, chroma_height),
            ],
        };
        for (plane, &(row_bytes, rows)) in self.planes.iter().zip(layouts) {
            if plane.stride < row_bytes || plane.stride > i32::MAX as usize {
                return Err(Error::InvalidFrame(
                    "stride is smaller than a row or exceeds i32",
                ));
            }
            let required = (rows - 1)
                .checked_mul(plane.stride)
                .and_then(|size| size.checked_add(row_bytes))
                .ok_or(Error::InvalidFrame("plane size overflows"))?;
            if plane.data.len() < required {
                return Err(Error::InvalidFrame("plane is shorter than its layout"));
            }
        }
        if self.planes[layouts.len()..]
            .iter()
            .any(|plane| !plane.data.is_empty())
        {
            return Err(Error::InvalidFrame("unused planes must be empty"));
        }
        Ok(())
    }
}

/// Owned I420 pixels with byte strides, also used as conversion output.
#[derive(Clone, Debug)]
pub struct DecodedFrame {
    pub width: u32,
    pub height: u32,
    /// Y, U, V planes, respectively.
    pub planes: [Vec<u8>; 3],
    pub strides: [usize; 3],
    /// Presentation timestamp in microseconds.
    pub pts: i64,
}

impl DecodedFrame {
    /// Allocate a tightly packed I420 frame.
    pub fn new(width: u32, height: u32, pts: i64) -> Result<Self> {
        validate_dimensions(width, height)?;
        let chroma_width = width.div_ceil(2) as usize;
        let chroma_height = height.div_ceil(2) as usize;
        Ok(Self {
            width,
            height,
            planes: [
                vec![0; width as usize * height as usize],
                vec![0; chroma_width * chroma_height],
                vec![0; chroma_width * chroma_height],
            ],
            strides: [width as usize, chroma_width, chroma_width],
            pts,
        })
    }

    /// Borrow the pixels as a raw I420 frame without copying.
    pub fn as_raw(&self) -> RawFrame<'_> {
        RawFrame {
            width: self.width,
            height: self.height,
            format: PixelFormat::I420,
            planes: std::array::from_fn(|index| Plane {
                data: &self.planes[index],
                stride: self.strides[index],
            }),
            pts: self.pts,
        }
    }
}

pub(crate) fn validate_dimensions(width: u32, height: u32) -> Result<()> {
    if !(1..=16383).contains(&width) || !(1..=16383).contains(&height) {
        return Err(Error::InvalidFrame("dimensions must be in 1..=16383"));
    }
    Ok(())
}
