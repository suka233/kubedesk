use crate::Rect;

#[derive(Clone, Copy, Debug)]
pub(crate) enum Rotation {
    Identity,
    Clockwise90,
    Clockwise180,
    Clockwise270,
}

impl Rotation {
    pub(crate) fn dimensions(self, width: u32, height: u32) -> (u32, u32) {
        match self {
            Self::Identity | Self::Clockwise180 => (width, height),
            _ => (height, width),
        }
    }

    pub(crate) fn rect(self, rect: Rect, width: u32, height: u32) -> Rect {
        let right = rect.x + rect.width as i32;
        let bottom = rect.y + rect.height as i32;
        match self {
            Self::Identity => rect,
            Self::Clockwise90 => Rect {
                x: height as i32 - bottom,
                y: rect.x,
                width: rect.height,
                height: rect.width,
            },
            Self::Clockwise180 => Rect {
                x: width as i32 - right,
                y: height as i32 - bottom,
                ..rect
            },
            Self::Clockwise270 => Rect {
                x: rect.y,
                y: width as i32 - right,
                width: rect.height,
                height: rect.width,
            },
        }
    }

    pub(crate) fn pixels(self, source: Vec<u8>, width: u32, height: u32) -> Vec<u8> {
        if matches!(self, Self::Identity) {
            return source;
        }
        let (out_width, _) = self.dimensions(width, height);
        let mut output = vec![0; source.len()];
        for y in 0..height {
            for x in 0..width {
                let rect = self.rect(
                    Rect {
                        x: x as i32,
                        y: y as i32,
                        width: 1,
                        height: 1,
                    },
                    width,
                    height,
                );
                let input = (y as usize * width as usize + x as usize) * 4;
                let out = (rect.y as usize * out_width as usize + rect.x as usize) * 4;
                output[out..out + 4].copy_from_slice(&source[input..input + 4]);
            }
        }
        output
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn desktop_rotations_transform_pixels_and_dirty_regions_together() {
        let input: Vec<u8> = (1..=6).flat_map(|value| [value, 0, 0, 255]).collect();
        for (rotation, expected) in [
            (Rotation::Identity, [1, 2, 3, 4, 5, 6]),
            (Rotation::Clockwise90, [5, 3, 1, 6, 4, 2]),
            (Rotation::Clockwise180, [6, 5, 4, 3, 2, 1]),
            (Rotation::Clockwise270, [2, 4, 6, 1, 3, 5]),
        ] {
            let pixels = rotation.pixels(input.clone(), 2, 3);
            assert_eq!(
                pixels
                    .chunks_exact(4)
                    .map(|pixel| pixel[0])
                    .collect::<Vec<_>>(),
                expected
            );
            let region = rotation.rect(
                Rect {
                    x: 0,
                    y: 0,
                    width: 2,
                    height: 1,
                },
                2,
                3,
            );
            let (width, _) = rotation.dimensions(2, 3);
            for y in region.y..region.y + region.height as i32 {
                for x in region.x..region.x + region.width as i32 {
                    assert!(
                        [1, 2].contains(&pixels[(y as usize * width as usize + x as usize) * 4])
                    );
                }
            }
        }
    }
}
