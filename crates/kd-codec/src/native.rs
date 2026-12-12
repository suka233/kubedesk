use crate::{EncoderConfig, Error, RawFrame, Result, to_i420};

pub(crate) struct EncoderState {
    pub config: EncoderConfig,
    pub requested: bool,
    pub first_pts: Option<i64>,
    last_pts: Option<i64>,
    since_keyframe: u32,
}

impl EncoderState {
    pub fn new(config: EncoderConfig) -> Result<Self> {
        config.validate()?;
        if !config.width.is_multiple_of(2) || !config.height.is_multiple_of(2) {
            return Err(Error::InvalidConfig(
                "platform codecs require even dimensions",
            ));
        }
        Ok(Self {
            config,
            requested: false,
            first_pts: None,
            last_pts: None,
            since_keyframe: 0,
        })
    }

    pub fn prepare(&self, frame: &RawFrame<'_>, force: bool) -> Result<(i64, bool)> {
        frame.validate()?;
        self.prepare_input(frame.width, frame.height, frame.pts, force)
    }

    pub fn prepare_input(
        &self,
        width: u32,
        height: u32,
        pts: i64,
        force: bool,
    ) -> Result<(i64, bool)> {
        if (width, height) != (self.config.width, self.config.height) {
            return Err(Error::InvalidFrame(
                "dimensions differ from encoder configuration",
            ));
        }
        if self.last_pts.is_some_and(|last| pts <= last) {
            return Err(Error::InvalidFrame("timestamps must strictly increase"));
        }
        let relative = pts
            .checked_sub(self.first_pts.unwrap_or(pts))
            .filter(|value| *value <= i64::MAX / 10 - 1_000_000)
            .ok_or(Error::InvalidFrame(
                "timestamp span exceeds the codec clock",
            ))?;
        Ok((
            relative,
            force
                || self.requested
                || self.last_pts.is_none()
                || self.since_keyframe >= self.config.keyframe_interval,
        ))
    }

    pub fn submitted(&mut self, pts: i64, keyframe: bool) {
        self.first_pts.get_or_insert(pts);
        self.last_pts = Some(pts);
        self.requested = false;
        self.since_keyframe = if keyframe {
            1
        } else {
            self.since_keyframe.saturating_add(1)
        };
    }
}

/// Pack positive-stride inputs into NV12 for platform codec submission.
pub(crate) fn nv12(frame: &RawFrame<'_>) -> Result<Vec<u8>> {
    let i420 = to_i420(frame)?;
    let mut bytes = Vec::with_capacity(i420.planes.iter().map(Vec::len).sum());
    bytes.extend_from_slice(&i420.planes[0]);
    for (&u, &v) in i420.planes[1].iter().zip(&i420.planes[2]) {
        bytes.extend_from_slice(&[u, v]);
    }
    Ok(bytes)
}

#[cfg(any(target_os = "windows", test))]
pub(crate) fn visible_nv12(
    bytes: &[u8],
    canvas: (u32, u32),
    stride: usize,
    rect: (u32, u32, u32, u32),
    pts: i64,
) -> Result<crate::DecodedFrame> {
    let (canvas_width, canvas_height) = canvas;
    crate::frame::validate_dimensions(canvas_width, canvas_height)?;
    let (x, y, width, height) = rect;
    crate::frame::validate_dimensions(width, height)?;
    if !x.is_multiple_of(2)
        || !y.is_multiple_of(2)
        || x.checked_add(width).is_none_or(|end| end > canvas_width)
        || y.checked_add(height).is_none_or(|end| end > canvas_height)
    {
        return Err(Error::InvalidFrame("invalid NV12 display aperture"));
    }
    let y_size = stride
        .checked_mul(canvas_height as usize)
        .ok_or(Error::InvalidFrame("NV12 size overflow"))?;
    let y_data = bytes
        .get(..y_size)
        .ok_or(Error::InvalidFrame("truncated NV12 luma"))?;
    let uv_data = &bytes[y_size..];
    let full = RawFrame {
        width: canvas_width,
        height: canvas_height,
        format: crate::PixelFormat::Nv12,
        planes: [
            crate::Plane {
                data: y_data,
                stride,
            },
            crate::Plane {
                data: uv_data,
                stride,
            },
            crate::Plane::default(),
        ],
        pts,
    };
    full.validate()?;
    let y_start = y as usize * stride + x as usize;
    let uv_start = y as usize / 2 * stride + x as usize;
    to_i420(&RawFrame {
        width,
        height,
        planes: [
            crate::Plane {
                data: &y_data[y_start..],
                stride,
            },
            crate::Plane {
                data: &uv_data[uv_start..],
                stride,
            },
            crate::Plane::default(),
        ],
        ..full
    })
}

pub(crate) fn nal_type(kind: crate::CodecKind, nal: &[u8]) -> u8 {
    match kind {
        crate::CodecKind::H264 => nal[0] & 31,
        crate::CodecKind::H265 => (nal[0] >> 1) & 63,
        _ => 0,
    }
}

/// Locate a sequence OBU without interpreting its codec header payload.
pub(crate) fn av1_sequence(bytes: &[u8]) -> Result<Option<&[u8]>> {
    let mut offset = 0;
    while offset < bytes.len() {
        let start = offset;
        let header = bytes[offset];
        offset += 1 + usize::from(header & 4 != 0);
        if header & 2 == 0 {
            return Err(Error::InvalidPacket("AV1 OBU size required"));
        }
        let mut length = 0u64;
        let mut terminated = false;
        for shift in (0..56).step_by(7) {
            let byte = *bytes
                .get(offset)
                .ok_or(Error::InvalidPacket("truncated OBU size"))?;
            offset += 1;
            length |= u64::from(byte & 127) << shift;
            if byte & 128 == 0 {
                terminated = true;
                break;
            }
        }
        if !terminated {
            return Err(Error::InvalidPacket("invalid OBU size"));
        }
        let length =
            usize::try_from(length).map_err(|_| Error::InvalidPacket("OBU length overflow"))?;
        offset = offset
            .checked_add(length)
            .filter(|&end| end <= bytes.len())
            .ok_or(Error::InvalidPacket("truncated OBU"))?;
        if (header >> 3) & 15 == 1 {
            return Ok(Some(&bytes[start..offset]));
        }
    }
    Ok(None)
}

/// Split complete Annex B access units, rejecting missing or empty NAL units.
pub(crate) fn annex_b(data: &[u8]) -> Result<Vec<&[u8]>> {
    crate::annex_b::nal_ranges(data)?
        .map(|range| {
            if range.is_empty() {
                Err(Error::InvalidPacket("empty NAL unit"))
            } else {
                Ok(&data[range])
            }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn annex_b_boundaries_and_truncation() {
        let data = [0, 0, 0, 1, 0x67, 2, 0, 0, 1, 0x68, 3, 0, 0];
        assert_eq!(
            annex_b(&data).expect("NAL units"),
            [&[0x67, 2][..], &[0x68, 3][..]]
        );
        for data in [
            &[][..],
            &[1, 2, 3],
            &[0, 0, 1],
            &[9, 0, 0, 1, 2],
            &[0, 0, 1, 0, 0, 1, 2],
        ] {
            assert!(annex_b(data).is_err(), "{data:?}");
        }
    }

    #[test]
    fn obu_sizes_and_sequence_boundaries() {
        assert_eq!(
            av1_sequence(&[0x12, 0, 0x0a, 2, 7, 8]).expect("OBUs"),
            Some(&[0x0a, 2, 7, 8][..])
        );
        assert_eq!(av1_sequence(&[0x12, 0]).expect("temporal delimiter"), None);
        for bytes in [
            &[0x0a][..],
            &[0x0a, 4, 1],
            &[0x0a, 0x80],
            &[0x08, 0],
            &[0x0e],
        ] {
            assert!(av1_sequence(bytes).is_err(), "{bytes:?}");
        }
    }

    #[test]
    fn nv12_aperture_removes_coded_padding_and_checks_bounds() {
        let mut bytes = vec![0xee; 12 * 6 * 3 / 2];
        for row in 0..6 {
            for x in 0..8 {
                bytes[row * 12 + x] = (row * 10 + x) as u8;
            }
        }
        for row in 0..3 {
            for x in 0..4 {
                bytes[72 + row * 12 + x * 2] = (100 + row * 10 + x) as u8;
                bytes[73 + row * 12 + x * 2] = (150 + row * 10 + x) as u8;
            }
        }
        let frame = visible_nv12(&bytes, (8, 6), 12, (2, 2, 4, 2), 42).expect("cropped NV12");
        assert_eq!(
            frame.planes,
            [
                vec![22, 23, 24, 25, 32, 33, 34, 35],
                vec![111, 112],
                vec![161, 162]
            ]
        );
        assert_eq!((frame.width, frame.height, frame.pts), (4, 2, 42));
        for rect in [
            (1, 2, 4, 2),
            (2, 1, 4, 2),
            (6, 2, 4, 2),
            (2, 4, 4, 4),
            (2, 2, 0, 2),
            (2, 6, 4, 0),
        ] {
            assert!(visible_nv12(&bytes, (8, 6), 12, rect, 0).is_err());
        }
        assert!(visible_nv12(&bytes[..80], (8, 6), 12, (0, 0, 8, 6), 0).is_err());
    }
}
