use crate::CursorShape;
#[cfg(any(target_os = "windows", test))]
use crate::Point;

pub(crate) fn unpremultiply(channel: u8, alpha: u8) -> u8 {
    if alpha == 0 {
        return 0;
    }
    ((u32::from(channel) * 255 + u32::from(alpha) / 2) / u32::from(alpha)).min(255) as u8
}

#[cfg(any(target_os = "windows", test))]
pub(crate) fn masked_shape(
    width: u32,
    height: u32,
    hotspot: Point,
    mask: &[u8],
    color: Option<&[u8]>,
) -> CursorShape {
    let pitch = (width as usize).div_ceil(32) * 4;
    let mut rgba = vec![0; width as usize * height as usize * 4];
    let mut xor = vec![0; width as usize * height as usize];
    let alpha = color.is_some_and(|color| color.chunks_exact(4).any(|pixel| pixel[3] != 0));
    for y in 0..height as usize {
        for x in 0..width as usize {
            let pixel = y * width as usize + x;
            let offset = pixel * 4;
            let bit = 0x80 >> (x % 8);
            let and = mask[y * pitch + x / 8] & bit != 0;
            let rgb = if let Some(color) = color {
                [color[offset + 2], color[offset + 1], color[offset]]
            } else {
                let white = mask[(y + height as usize) * pitch + x / 8] & bit != 0;
                [if white { 255 } else { 0 }; 3]
            };
            if alpha {
                let a = color.expect("alpha cursor has a color plane")[offset + 3];
                for channel in 0..3 {
                    rgba[offset + channel] = unpremultiply(rgb[channel], a);
                }
                rgba[offset + 3] = a;
            } else {
                rgba[offset..offset + 3].copy_from_slice(&rgb);
                rgba[offset + 3] = if and { 0 } else { 255 };
                xor[pixel] = u8::from(and && rgb != [0; 3]);
            }
        }
    }
    let has_xor = xor.iter().any(|value| *value != 0);
    CursorShape::with_xor(
        width,
        height,
        hotspot,
        rgba.into(),
        has_xor.then(|| xor.into()),
    )
}

pub(crate) fn blend_cursor(
    data: &mut [u8],
    width: u32,
    height: u32,
    shape: &CursorShape,
    left: i32,
    top: i32,
) {
    for sy in 0..shape.height as i32 {
        for sx in 0..shape.width as i32 {
            let (x, y) = (left + sx, top + sy);
            if x < 0 || y < 0 || x >= width as i32 || y >= height as i32 {
                continue;
            }
            let source = sy as usize * shape.width as usize + sx as usize;
            let destination = (y as usize * width as usize + x as usize) * 4;
            for channel in 0..3 {
                let value = shape.rgba[source * 4 + 2 - channel];
                if shape
                    .xor_mask
                    .as_ref()
                    .is_some_and(|mask| mask[source] != 0)
                {
                    data[destination + channel] ^= value;
                } else {
                    let a = u32::from(shape.rgba[source * 4 + 3]);
                    data[destination + channel] = ((u32::from(value) * a
                        + u32::from(data[destination + channel]) * (255 - a)
                        + 127)
                        / 255) as u8;
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn monochrome_truth_table_preserves_black_white_transparent_and_inversion() {
        let shape = masked_shape(
            4,
            1,
            Point::default(),
            &[0b00110000, 0, 0, 0, 0b01010000, 0, 0, 0],
            None,
        );
        let mut pixels = [30, 60, 90, 255].repeat(4);
        blend_cursor(&mut pixels, 4, 1, &shape, 0, 0);
        assert_eq!(
            pixels,
            [
                0, 0, 0, 255, 255, 255, 255, 255, 30, 60, 90, 255, 225, 195, 165, 255
            ]
        );
        assert_eq!(shape.xor_mask.unwrap().as_ref(), [0, 0, 0, 1]);
    }

    #[test]
    fn masked_color_cursor_retains_arbitrary_xor_values() {
        let color = [3, 5, 7, 0, 32, 64, 96, 0];
        let shape = masked_shape(2, 1, Point::default(), &[0b01000000, 0, 0, 0], Some(&color));
        let mut pixels = [16, 32, 48, 255].repeat(2);
        blend_cursor(&mut pixels, 2, 1, &shape, 0, 0);
        assert_eq!(pixels, [3, 5, 7, 255, 48, 96, 80, 255]);
    }

    #[test]
    fn alpha_cursor_is_unpremultiplied_and_clipped_when_drawn() {
        let color = [16, 32, 64, 128];
        let shape = masked_shape(1, 1, Point::default(), &[0; 4], Some(&color));
        assert_eq!(shape.rgba.as_ref(), [128, 64, 32, 128]);
        assert!(shape.xor_mask.is_none());
        let mut pixels = vec![0, 0, 0, 255];
        blend_cursor(&mut pixels, 1, 1, &shape, -1, 0);
        assert_eq!(pixels, [0, 0, 0, 255]);
        blend_cursor(&mut pixels, 1, 1, &shape, 0, 0);
        assert_eq!(pixels, [16, 32, 64, 255]);
    }
}
