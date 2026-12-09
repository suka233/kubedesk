//! Pure format conversions shared by the native adapters.
use crate::{Error, Result};
use image::{DynamicImage, ImageDecoder, ImageFormat, ImageReader, Limits, RgbaImage};
use std::io::Cursor;

fn decode(bytes: &[u8], format: ImageFormat) -> Result<RgbaImage> {
    let mut limits = Limits::default();
    limits.max_image_width = Some(16384);
    limits.max_image_height = Some(16384);
    limits.max_alloc = Some(256 * 1024 * 1024);
    let mut reader = ImageReader::with_format(Cursor::new(bytes), format);
    reader.limits(limits);
    let decoder = reader.into_decoder()?;
    let (width, height) = decoder.dimensions();
    if u64::from(width) * u64::from(height) * 4 > 256 * 1024 * 1024 {
        return Err(Error::Invalid(
            "image exceeds decoded RGBA size limit".into(),
        ));
    }
    Ok(DynamicImage::from_decoder(decoder)?.into_rgba8())
}

fn png(image: RgbaImage) -> Result<Vec<u8>> {
    let mut output = Cursor::new(Vec::new());
    DynamicImage::ImageRgba8(image).write_to(&mut output, ImageFormat::Png)?;
    Ok(output.into_inner())
}

/// Checks that bytes contain a decodable PNG within the image size limits.
pub fn validate_png(bytes: &[u8]) -> Result<()> {
    decode(bytes, ImageFormat::Png).map(|_| ())
}

/// Converts a TIFF clipboard representation into PNG bytes.
pub fn tiff_to_png(bytes: &[u8]) -> Result<Vec<u8>> {
    png(decode(bytes, ImageFormat::Tiff)?)
}

#[cfg(any(target_os = "windows", test))]
pub(crate) fn file_group_descriptor(entries: &[crate::FileDescriptor]) -> Result<Vec<u8>> {
    crate::files::validate(entries)?;
    let mut bytes = vec![0; 4 + entries.len() * 592];
    bytes[..4].copy_from_slice(&(entries.len() as u32).to_le_bytes());
    for (index, entry) in entries.iter().enumerate() {
        let descriptor = &mut bytes[4 + index * 592..4 + (index + 1) * 592];
        let mut flags = 0x80000004u32; // FD_UNICODE | FD_ATTRIBUTES
        let attributes: u32 = if entry.is_directory {
            0x10
        } else {
            flags |= 0x40;
            0x80
        };
        descriptor[36..40].copy_from_slice(&attributes.to_le_bytes());
        if let Some(ms) = entry.modified_unix_ms {
            let ticks = ms
                .checked_mul(10_000)
                .and_then(|ticks| ticks.checked_add(116_444_736_000_000_000))
                .ok_or_else(|| Error::Invalid("file time out of range".into()))?;
            descriptor[56..64].copy_from_slice(&ticks.to_le_bytes());
            flags |= 0x20;
        }
        descriptor[..4].copy_from_slice(&flags.to_le_bytes());
        descriptor[64..68].copy_from_slice(&((entry.size >> 32) as u32).to_le_bytes());
        descriptor[68..72].copy_from_slice(&(entry.size as u32).to_le_bytes());
        for (index, unit) in entry.path.replace('/', "\\").encode_utf16().enumerate() {
            descriptor[72 + index * 2..74 + index * 2].copy_from_slice(&unit.to_le_bytes());
        }
    }
    Ok(bytes)
}

/// Encodes a CF_HTML payload with byte offsets, including a plain HTML envelope.
pub fn encode_html(fragment: &str) -> Vec<u8> {
    let header = |a, b, c, d| {
        format!(
            "Version:1.0\r\nStartHTML:{a:010}\r\nEndHTML:{b:010}\r\nStartFragment:{c:010}\r\nEndFragment:{d:010}\r\n"
        )
    };
    let prefix = "<html><body><!--StartFragment-->";
    let suffix = "<!--EndFragment--></body></html>";
    let start = header(0, 0, 0, 0).len();
    let fragment_start = start + prefix.len();
    let fragment_end = fragment_start + fragment.len();
    format!(
        "{}{prefix}{fragment}{suffix}",
        header(
            start,
            fragment_end + suffix.len(),
            fragment_start,
            fragment_end
        )
    )
    .into_bytes()
}

/// Parses CF_HTML byte offsets; `-1` offsets can use standard fragment markers.
pub fn decode_html(bytes: &[u8]) -> Result<String> {
    let invalid = || Error::Invalid("invalid HTML Format offsets or UTF-8".into());
    let field = |name: &str| -> Option<i64> {
        // Headers are ASCII and short; never interpret arbitrary HTML as headers.
        bytes[..bytes.len().min(1024)]
            .split(|&b| b == b'\n' || b == b'\r')
            .find_map(|line| {
                std::str::from_utf8(line)
                    .ok()?
                    .strip_prefix(name)
                    .and_then(|value| value.trim().parse().ok())
            })
    };
    let start = field("StartFragment:").ok_or_else(invalid)?;
    let end = field("EndFragment:").ok_or_else(invalid)?;
    let fragment = if start >= 0 && end >= start {
        let start = usize::try_from(start).map_err(|_| invalid())?;
        let end = usize::try_from(end).map_err(|_| invalid())?;
        if let (Some(html_start), Some(html_end)) = (field("StartHTML:"), field("EndHTML:"))
            && html_start >= 0
            && (start < html_start as usize
                || html_end < end as i64
                || html_end as u64 > bytes.len() as u64)
        {
            return Err(invalid());
        }
        bytes.get(start..end).ok_or_else(invalid)?
    } else if start == -1 && end == -1 {
        let all = std::str::from_utf8(bytes).map_err(|_| invalid())?;
        let a =
            all.find("<!--StartFragment-->").ok_or_else(invalid)? + "<!--StartFragment-->".len();
        let b = all[a..].find("<!--EndFragment-->").ok_or_else(invalid)? + a;
        &bytes[a..b]
    } else {
        return Err(invalid());
    };
    Ok(std::str::from_utf8(fragment).map_err(|_| invalid())?.into())
}

fn u32_at(bytes: &[u8], offset: usize) -> Result<u32> {
    let data = bytes
        .get(offset..offset + 4)
        .ok_or_else(|| Error::Invalid("truncated DIB".into()))?;
    Ok(u32::from_le_bytes(
        data.try_into()
            .map_err(|_| Error::Invalid("truncated DIB".into()))?,
    ))
}

/// Encodes a bottom-up 32-bit CF_DIBV5 with explicit RGBA masks and sRGB space.
pub fn png_to_dib(png_bytes: &[u8]) -> Result<Vec<u8>> {
    let image = decode(png_bytes, ImageFormat::Png)?;
    let (width, height) = image.dimensions();
    let mut result = vec![0; 124];
    for (offset, value) in [
        (0, 124),
        (4, width),
        (8, height),
        (16, 3),
        (20, width * height * 4),
        (40, 0x00ff0000),
        (44, 0x0000ff00),
        (48, 0x000000ff),
        (52, 0xff000000),
        (56, 0x73524742),
        (108, 4),
    ] {
        result[offset..offset + 4].copy_from_slice(&value.to_le_bytes());
    }
    result[12..14].copy_from_slice(&1u16.to_le_bytes());
    result[14..16].copy_from_slice(&32u16.to_le_bytes());
    for y in (0..height).rev() {
        for x in 0..width {
            let [r, g, b, a] = image.get_pixel(x, y).0;
            result.extend_from_slice(&[b, g, r, a]);
        }
    }
    Ok(result)
}

// A 32-bit BI_RGB DIB lets consumers that only ask for CF_DIB paste the image.
#[cfg(any(target_os = "windows", test))]
pub(crate) fn legacy_dib(dib_v5: &[u8]) -> Vec<u8> {
    let mut result = dib_v5[..40].to_vec();
    result[0..4].copy_from_slice(&40u32.to_le_bytes());
    result[16..20].copy_from_slice(&0u32.to_le_bytes());
    result.extend_from_slice(&dib_v5[124..]);
    result
}

/// Decodes 24/32-bit BI_RGB or 32-bit BI_BITFIELDS DIBs, top-down or bottom-up.
pub fn dib_to_png(bytes: &[u8]) -> Result<Vec<u8>> {
    let header = u32_at(bytes, 0)? as usize;
    if !matches!(header, 40 | 108 | 124) || bytes.len() < header {
        return Err(Error::Invalid("unsupported DIB header".into()));
    }
    let width = u32_at(bytes, 4)? as i32;
    let height = u32_at(bytes, 8)? as i32;
    let planes_bpp = u32_at(bytes, 12)?;
    let bpp = planes_bpp >> 16;
    let compression = u32_at(bytes, 16)?;
    if width <= 0
        || width > 16384
        || height == 0
        || height.unsigned_abs() > 16384
        || planes_bpp & 0xffff != 1
        || !(bpp == 24 || bpp == 32)
        || !(compression == 0 || compression == 3 && bpp == 32)
    {
        return Err(Error::Invalid(
            "unsupported DIB dimensions or pixel format".into(),
        ));
    }
    let (width, rows) = (width as usize, height.unsigned_abs() as usize);
    let stride = (width * bpp as usize).div_ceil(32) * 4;
    let offset = header
        + if header == 40 && compression == 3 {
            12
        } else {
            0
        };
    if width * rows * 4 > 256 * 1024 * 1024 || bytes.get(offset..offset + stride * rows).is_none() {
        return Err(Error::Invalid("truncated or oversized DIB pixels".into()));
    }
    let masks = if compression == 3 {
        [
            u32_at(bytes, 40)?,
            u32_at(bytes, 44)?,
            u32_at(bytes, 48)?,
            if header >= 108 { u32_at(bytes, 52)? } else { 0 },
        ]
    } else {
        [0xff0000, 0xff00, 0xff, 0]
    };
    let mut occupied = 0;
    for (i, &mask) in masks.iter().enumerate() {
        if mask == 0 && i == 3 {
            continue;
        }
        if mask == 0
            || occupied & mask != 0
            || (mask >> mask.trailing_zeros()).count_ones()
                != (mask >> mask.trailing_zeros()).trailing_ones()
        {
            return Err(Error::Invalid("invalid DIB channel masks".into()));
        }
        occupied |= mask;
    }
    let channel = |value: u32, mask: u32, absent: u8| -> u8 {
        if mask == 0 {
            absent
        } else {
            (((value & mask) >> mask.trailing_zeros()) as u64 * 255
                / (mask >> mask.trailing_zeros()) as u64) as u8
        }
    };
    let mut image = RgbaImage::new(width as u32, rows as u32);
    for y in 0..rows {
        let source = if height < 0 { y } else { rows - 1 - y };
        for x in 0..width {
            let pos = offset + source * stride + x * (bpp as usize / 8);
            let value = if bpp == 32 {
                u32_at(bytes, pos)?
            } else {
                u32::from_le_bytes([bytes[pos], bytes[pos + 1], bytes[pos + 2], 0])
            };
            image.put_pixel(
                x as u32,
                y as u32,
                image::Rgba([
                    channel(value, masks[0], 0),
                    channel(value, masks[1], 0),
                    channel(value, masks[2], 0),
                    channel(value, masks[3], 255),
                ]),
            );
        }
    }
    png(image)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn file_descriptors_include_unicode_directories_and_large_sizes() {
        let entries = [
            crate::FileDescriptor {
                path: "目录".into(),
                size: 0,
                modified_unix_ms: None,
                is_directory: true,
            },
            crate::FileDescriptor {
                path: "目录/文件.txt".into(),
                size: (1u64 << 33) + 7,
                modified_unix_ms: Some(0),
                is_directory: false,
            },
        ];
        let bytes = file_group_descriptor(&entries).unwrap();
        assert_eq!(u32_at(&bytes, 0).unwrap(), 2);
        assert_eq!(u32_at(&bytes, 4 + 36).unwrap(), 0x10);
        let file = &bytes[4 + 592..];
        assert_eq!(u32_at(file, 0).unwrap() & 0x64, 0x64);
        assert_eq!(u32_at(file, 64).unwrap(), 2);
        assert_eq!(u32_at(file, 68).unwrap(), 7);
        let name: Vec<_> = file[72..]
            .chunks_exact(2)
            .map(|b| u16::from_le_bytes([b[0], b[1]]))
            .take_while(|&u| u != 0)
            .collect();
        assert_eq!(String::from_utf16(&name).unwrap(), "目录\\文件.txt");
        assert_eq!(
            u64::from_le_bytes(file[56..64].try_into().unwrap()),
            116_444_736_000_000_000
        );
    }
    fn sample() -> RgbaImage {
        RgbaImage::from_raw(
            2,
            2,
            vec![
                255, 0, 0, 128, 0, 255, 0, 255, 0, 0, 255, 0, 123, 45, 67, 255,
            ],
        )
        .unwrap()
    }
    #[test]
    fn html_offsets_count_utf8_bytes() {
        assert_eq!(
            decode_html(b"StartFragment:0000000048\rEndFragment:0000000050\rok").unwrap(),
            "ok"
        );
        let fragment = "<p>中文 &amp; 🦀</p>";
        assert_eq!(decode_html(&encode_html(fragment)).unwrap(), fragment);
        assert!(decode_html(b"StartFragment:99\r\nEndFragment:999").is_err());
        assert_eq!(
            decode_html(
                b"StartFragment:-1\r\nEndFragment:-1\r\n<!--StartFragment-->ok<!--EndFragment-->"
            )
            .unwrap(),
            "ok"
        );
        for len in 0..100 {
            assert!(decode_html(&encode_html(fragment)[..len]).is_err());
        }
    }
    #[test]
    fn tiff_and_dib_preserve_pixels() {
        let image = sample();
        let bytes = png(image.clone()).unwrap();
        let dib = png_to_dib(&bytes).unwrap();
        assert_eq!(
            decode(&dib_to_png(&dib).unwrap(), ImageFormat::Png).unwrap(),
            image
        );
        let legacy = legacy_dib(&dib);
        let opaque = image::RgbaImage::from_fn(image.width(), image.height(), |x, y| {
            let [r, g, b, _] = image.get_pixel(x, y).0;
            image::Rgba([r, g, b, 255])
        });
        assert_eq!(
            decode(&dib_to_png(&legacy).unwrap(), ImageFormat::Png).unwrap(),
            opaque
        );
        let mut tiff = Cursor::new(Vec::new());
        DynamicImage::ImageRgba8(image.clone())
            .write_to(&mut tiff, ImageFormat::Tiff)
            .unwrap();
        assert_eq!(
            decode(&tiff_to_png(tiff.get_ref()).unwrap(), ImageFormat::Png).unwrap(),
            image
        );
        for len in 0..dib.len() {
            assert!(dib_to_png(&dib[..len]).is_err());
        }
    }
    #[test]
    fn dib_accepts_top_down_rgb_with_row_padding() {
        let mut dib = vec![0u8; 44];
        for (offset, value) in [(0, 40u32), (4, 1), (8, (-1i32) as u32), (12, 1 | 24 << 16)] {
            dib[offset..offset + 4].copy_from_slice(&value.to_le_bytes());
        }
        dib[40..44].copy_from_slice(&[10, 20, 30, 0]);
        assert_eq!(
            decode(&dib_to_png(&dib).unwrap(), ImageFormat::Png)
                .unwrap()
                .get_pixel(0, 0)
                .0,
            [30, 20, 10, 255]
        );
    }
}
