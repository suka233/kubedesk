use kd_codec::{PixelFormat, Plane, RawFrame};

pub struct Screen {
    pub width: u32,
    pub height: u32,
    pub pixels: Vec<u8>,
    pub pts: i64,
}

impl Screen {
    pub fn new(width: u32, height: u32, index: u32) -> Self {
        let mut pixels = vec![0u8; width as usize * height as usize * 4];
        for y in 0..height {
            for x in 0..width {
                let mut color = if y < height / 14 {
                    [48, 40, 32]
                } else {
                    [242, 242, 242]
                };
                // Thin glyph-like strokes, separators, and a moving caret.
                let glyph_x = x.saturating_sub(width / 12) % 12;
                let glyph_y = y.saturating_sub(height / 6) % 28;
                if x > width / 12
                    && x < width * 3 / 4
                    && y > height / 6
                    && y < height * 3 / 4
                    && glyph_x < 7
                    && glyph_y < 13
                    && (glyph_x == 0
                        || glyph_y == 0
                        || glyph_y == 6
                        || (glyph_x == 6 && glyph_y < 6))
                {
                    color = [24, 24, 24];
                }
                if y == height * 4 / 5 || (x == (index * 5) % width && y > height * 4 / 5) {
                    color = [32, 32, 32];
                }
                let block_x = (index * 8) % width.max(1);
                let block_y = height / 3;
                if x.abs_diff(block_x) < (width / 15).max(1)
                    && y.abs_diff(block_y) < (height / 12).max(1)
                {
                    color = [200, 100, 35];
                }
                let second_x = width - 1 - (index * 4) % width;
                if x.abs_diff(second_x) < (width / 20).max(1)
                    && y.abs_diff(height * 2 / 3) < (height / 15).max(1)
                {
                    color = [40, 150, 200];
                }
                let offset = (y as usize * width as usize + x as usize) * 4;
                pixels[offset..offset + 3].copy_from_slice(&color);
                pixels[offset + 3] = 255;
            }
        }
        Self {
            width,
            height,
            pixels,
            pts: 1_000_000 + i64::from(index) * 1_000_000 / 30,
        }
    }

    pub fn as_raw(&self) -> RawFrame<'_> {
        RawFrame {
            width: self.width,
            height: self.height,
            format: PixelFormat::Bgra,
            planes: [
                Plane {
                    data: &self.pixels,
                    stride: self.width as usize * 4,
                },
                Plane::default(),
                Plane::default(),
            ],
            pts: self.pts,
        }
    }
}
