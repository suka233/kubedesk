use yuv::{
    BufferStoreMut, YuvConversionMode, YuvPlanarImage, YuvPlanarImageMut, YuvRange,
    YuvStandardMatrix,
};

use crate::{DecodedFrame, Error, PixelFormat, RawFrame, Result};

/// Convert BGRA or NV12 to packed I420, or copy an I420 frame without padding.
/// Color conversion uses BT.709 limited range and ignores BGRA alpha.
pub fn to_i420(frame: &RawFrame<'_>) -> Result<DecodedFrame> {
    frame.validate()?;
    let mut output = DecodedFrame::new(frame.width, frame.height, frame.pts)?;
    let width = frame.width as usize;
    let height = frame.height as usize;
    let chroma_width = width.div_ceil(2);
    let chroma_height = height.div_ceil(2);
    match frame.format {
        PixelFormat::Bgra => {
            let [y, u, v] = &mut output.planes;
            let mut image = YuvPlanarImageMut {
                y_plane: BufferStoreMut::Borrowed(y),
                y_stride: output.strides[0] as u32,
                u_plane: BufferStoreMut::Borrowed(u),
                u_stride: output.strides[1] as u32,
                v_plane: BufferStoreMut::Borrowed(v),
                v_stride: output.strides[2] as u32,
                width: frame.width,
                height: frame.height,
            };
            yuv::bgra_to_yuv420(
                &mut image,
                frame.planes[0].data,
                frame.planes[0].stride as u32,
                YuvRange::Limited,
                YuvStandardMatrix::Bt709,
                YuvConversionMode::Balanced,
            )?;
        }
        PixelFormat::Nv12 => {
            copy_plane(
                frame.planes[0].data,
                frame.planes[0].stride,
                &mut output.planes[0],
                width,
                height,
            );
            let [_, u, v] = &mut output.planes;
            for row in 0..chroma_height {
                let source =
                    &frame.planes[1].data[row * frame.planes[1].stride..][..chroma_width * 2];
                let u_row = &mut u[row * chroma_width..][..chroma_width];
                let v_row = &mut v[row * chroma_width..][..chroma_width];
                for ((uv, u), v) in source.chunks_exact(2).zip(u_row).zip(v_row) {
                    *u = uv[0];
                    *v = uv[1];
                }
            }
        }
        PixelFormat::I420 => {
            for (index, &(row_bytes, rows)) in [
                (width, height),
                (chroma_width, chroma_height),
                (chroma_width, chroma_height),
            ]
            .iter()
            .enumerate()
            {
                copy_plane(
                    frame.planes[index].data,
                    frame.planes[index].stride,
                    &mut output.planes[index],
                    row_bytes,
                    rows,
                );
            }
        }
    }
    Ok(output)
}

/// Convert I420 to tightly packed BGRA for display, with opaque alpha.
pub fn i420_to_bgra(frame: &RawFrame<'_>) -> Result<Vec<u8>> {
    frame.validate()?;
    if frame.format != PixelFormat::I420 {
        return Err(Error::InvalidFrame("expected I420 pixels"));
    }
    let image = YuvPlanarImage {
        y_plane: frame.planes[0].data,
        y_stride: frame.planes[0].stride as u32,
        u_plane: frame.planes[1].data,
        u_stride: frame.planes[1].stride as u32,
        v_plane: frame.planes[2].data,
        v_stride: frame.planes[2].stride as u32,
        width: frame.width,
        height: frame.height,
    };
    let mut output = vec![0; frame.width as usize * frame.height as usize * 4];
    yuv::yuv420_to_bgra(
        &image,
        &mut output,
        frame.width * 4,
        YuvRange::Limited,
        YuvStandardMatrix::Bt709,
    )?;
    Ok(output)
}

fn copy_plane(source: &[u8], stride: usize, output: &mut [u8], row_bytes: usize, rows: usize) {
    for row in 0..rows {
        output[row * row_bytes..][..row_bytes]
            .copy_from_slice(&source[row * stride..][..row_bytes]);
    }
}
