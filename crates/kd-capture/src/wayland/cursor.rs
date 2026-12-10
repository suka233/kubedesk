use libspa_sys as sys;

use crate::{
    CursorShape, CursorState, Frame, Point,
    cursor::{blend_cursor, unpremultiply},
};

use super::{Desktop, stream::copy_pixels};

pub(super) fn metadata(buffer: &sys::spa_buffer) -> Option<&[u8]> {
    if buffer.metas.is_null() || buffer.n_metas > 64 {
        return None;
    }
    // SAFETY: PipeWire owns the metadata array for the dequeued buffer. Its
    // entries and payloads remain valid until the process callback queues it.
    let metas = unsafe { std::slice::from_raw_parts(buffer.metas, buffer.n_metas as usize) };
    let meta = metas
        .iter()
        .find(|meta| meta.type_ == sys::SPA_META_Cursor)?;
    if meta.data.is_null() || meta.size > 2 * 1024 * 1024 {
        return None;
    }
    // SAFETY: the cursor payload belongs to the same buffer and spans meta.size bytes.
    Some(unsafe { std::slice::from_raw_parts(meta.data.cast::<u8>(), meta.size as usize) })
}

#[derive(Default)]
pub(super) struct CursorUpdate {
    shape: Option<CursorShape>,
    position: Option<Point>,
}

impl CursorUpdate {
    pub(super) fn update(&mut self, data: &[u8], desktop: &Desktop, display_id: &str) {
        if data.len() < size_of::<sys::spa_meta_cursor>() {
            return;
        }
        // SAFETY: the header fits in the metadata payload. It contains integer fields.
        let cursor = unsafe {
            data.as_ptr()
                .cast::<sys::spa_meta_cursor>()
                .read_unaligned()
        };
        if cursor.id == 0 {
            self.position = None;
            desktop.hide_cursor(display_id);
            return;
        }
        if cursor.bitmap_offset != 0 {
            self.shape = bitmap(data, &cursor);
        }
        let position = Point {
            x: cursor.position.x,
            y: cursor.position.y,
        };
        let Some(display) = desktop
            .display_info()
            .into_iter()
            .find(|display| display.id == display_id)
        else {
            return;
        };
        let shape = self.shape.clone().filter(|_| {
            position.x >= 0
                && position.y >= 0
                && (position.x as u32) < display.width
                && (position.y as u32) < display.height
        });
        if let Some(shape) = shape {
            self.position = Some(position);
            *desktop.cursor.lock().unwrap() = CursorState {
                shape,
                position_pixels: Point {
                    x: display.position_pixels.x.saturating_add(position.x),
                    y: display.position_pixels.y.saturating_add(position.y),
                },
                position_points: display.local_pixel_to_point(position),
                display_id: Some(display.id),
                visible: true,
            };
        } else {
            self.position = None;
            desktop.hide_cursor(display_id);
        }
    }

    pub(super) fn composite(&self, frame: &mut Frame) {
        let (Some(shape), Some(position)) = (&self.shape, self.position) else {
            return;
        };
        let mut pixels = std::mem::take(&mut frame.data)
            .try_into_mut()
            .unwrap_or_else(|data| bytes::BytesMut::from(&data[..]));
        blend_cursor(
            &mut pixels,
            frame.width,
            frame.height,
            shape,
            position.x - shape.hotspot.x,
            position.y - shape.hotspot.y,
        );
        frame.data = pixels.freeze();
    }
}

fn bitmap(data: &[u8], cursor: &sys::spa_meta_cursor) -> Option<CursorShape> {
    let offset = cursor.bitmap_offset as usize;
    if offset < size_of::<sys::spa_meta_cursor>() {
        return None;
    }
    let bitmap = data.get(offset..)?;
    if bitmap.len() < size_of::<sys::spa_meta_bitmap>() {
        return None;
    }
    // SAFETY: the bitmap header fits in the metadata payload and has only integer fields.
    let header = unsafe {
        bitmap
            .as_ptr()
            .cast::<sys::spa_meta_bitmap>()
            .read_unaligned()
    };
    if (header.offset as usize) < size_of::<sys::spa_meta_bitmap>()
        || header.size.width > 512
        || header.size.height > 512
        || !(-512..=512).contains(&cursor.hotspot.x)
        || !(-512..=512).contains(&cursor.hotspot.y)
    {
        return None;
    }
    let mut pixels = copy_pixels(
        header.format,
        header.size.width,
        header.size.height,
        bitmap.get(header.offset as usize..)?,
        header.stride,
        true,
    )?;
    // The compositor supplies premultiplied cursor pixels, whereas the wire cursor uses straight alpha.
    for pixel in pixels.chunks_exact_mut(4) {
        let alpha = pixel[3];
        for channel in &mut pixel[..3] {
            *channel = unpremultiply(*channel, alpha);
        }
    }
    Some(CursorShape::new(
        header.size.width,
        header.size.height,
        Point {
            x: cursor.hotspot.x,
            y: cursor.hotspot.y,
        },
        pixels.into(),
    ))
}
