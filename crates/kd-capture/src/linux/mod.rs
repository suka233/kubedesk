use crate::{Point, *};
use std::{
    ptr::NonNull,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};
use x11rb::{
    connection::Connection,
    protocol::{
        Event,
        damage::{self, ConnectionExt as _},
        randr::{self, ConnectionExt as _},
        shm::ConnectionExt as _,
        xfixes::{self, ConnectionExt as _},
        xproto::*,
    },
    rust_connection::RustConnection,
};

fn platform(error: impl std::fmt::Display) -> CaptureError {
    CaptureError::Platform(error.to_string())
}

fn connect() -> Result<(RustConnection, usize)> {
    x11rb::connect(None).map_err(platform)
}

fn scale_from_resources(resources: &[u8]) -> f64 {
    String::from_utf8_lossy(resources)
        .lines()
        .rev()
        .filter_map(|line| line.split_once(':'))
        .find(|(name, _)| name.trim() == "Xft.dpi")
        .and_then(|(_, value)| value.trim().parse::<f64>().ok())
        .map(|dpi| dpi / 96.0)
        .filter(|&scale| (scale as f32).is_normal() && scale > 0.0)
        .unwrap_or(1.0)
}

fn enumerate(conn: &RustConnection, screen: usize) -> Result<Vec<DisplayInfo>> {
    let root = conn.setup().roots[screen].root;
    let scale_factor = conn
        .get_property(
            false,
            conn.setup().roots[0].root,
            AtomEnum::RESOURCE_MANAGER,
            AtomEnum::STRING,
            0,
            u32::MAX,
        )
        .ok()
        .and_then(|cookie| cookie.reply().ok())
        .map_or(1.0, |reply| scale_from_resources(&reply.value));
    let version = conn
        .randr_query_version(1, 3)
        .map_err(platform)?
        .reply()
        .map_err(platform)?;
    if (version.major_version, version.minor_version) < (1, 3) {
        return Err(platform("RandR 1.3 is required"));
    }
    let resources = conn
        .randr_get_screen_resources_current(root)
        .map_err(platform)?
        .reply()
        .map_err(platform)?;
    let primary = conn
        .randr_get_output_primary(root)
        .map_err(platform)?
        .reply()
        .map_err(platform)?
        .output;
    let mut displays = Vec::new();
    for output in resources.outputs {
        let info = conn
            .randr_get_output_info(output, resources.config_timestamp)
            .map_err(platform)?
            .reply()
            .map_err(platform)?;
        if info.status != randr::SetConfig::SUCCESS {
            return Err(platform("display layout changed during enumeration; retry"));
        }
        if info.connection != randr::Connection::CONNECTED || info.crtc == x11rb::NONE {
            continue;
        }
        let crtc = conn
            .randr_get_crtc_info(info.crtc, resources.config_timestamp)
            .map_err(platform)?
            .reply()
            .map_err(platform)?;
        if crtc.status != randr::SetConfig::SUCCESS {
            return Err(platform("display layout changed during enumeration; retry"));
        }
        if crtc.mode == x11rb::NONE || crtc.width == 0 || crtc.height == 0 {
            continue;
        }
        let position_pixels = Point {
            x: i32::from(crtc.x),
            y: i32::from(crtc.y),
        };
        displays.push(DisplayInfo {
            id: format!("x11:{root}:{output}"),
            name: String::from_utf8_lossy(&info.name).into_owned(),
            width: u32::from(crtc.width),
            height: u32::from(crtc.height),
            scale_factor,
            position_pixels,
            position_points: LogicalPoint {
                x: f64::from(crtc.x) / scale_factor,
                y: f64::from(crtc.y) / scale_factor,
            },
            is_primary: output == primary,
            is_virtual: false,
        });
    }
    // Servers such as Xvfb can leave the primary output unset.
    if primary == x11rb::NONE
        && let Some(display) = displays.first_mut()
    {
        display.is_primary = true;
    }
    Ok(displays)
}

struct Worker {
    stop: Arc<AtomicBool>,
    handle: JoinHandle<()>,
}

#[derive(Default)]
pub(crate) struct X11Capturer {
    worker: Option<Worker>,
}

impl Capturer for X11Capturer {
    fn independent_display_capturer(&self) -> Option<Box<dyn Capturer>> {
        Some(Box::<Self>::default())
    }

    fn display_capture_factory(&self) -> Option<crate::DisplayCaptureFactory> {
        Some(Box::new(|| Box::<Self>::default()))
    }

    fn display_inventory_factory(&self) -> Option<crate::DisplayCaptureFactory> {
        self.display_capture_factory()
    }

    fn displays(&self) -> Result<Vec<DisplayInfo>> {
        let (conn, screen) = connect()?;
        enumerate(&conn, screen)
    }

    fn start(&mut self, display_id: &str, options: CaptureOptions) -> Result<FrameReceiver> {
        options.validate()?;
        self.stop()?;
        let id = display_id.to_owned();
        let stop = Arc::new(AtomicBool::new(false));
        let stopped = stop.clone();
        let (sender, receiver) = frame_channel();
        let (ready, started) = std::sync::mpsc::sync_channel(1);
        let handle = thread::Builder::new()
            .name("capture-x11".into())
            .spawn(move || {
                let mut grabber = match Grabber::new(&id, options.show_cursor) {
                    Ok(grabber) => grabber,
                    Err(error) => {
                        let _ = ready.send(Err(error));
                        return;
                    }
                };
                let _ = ready.send(Ok(()));
                let interval = Duration::from_secs_f64(1.0 / f64::from(options.target_fps));
                while !stopped.load(Ordering::Acquire) && !sender.is_closed() {
                    let time = Instant::now();
                    match grabber
                        .frame(options.show_cursor)
                        .and_then(|frame| frame.converted(options.preferred_format))
                    {
                        Ok(frame) => {
                            sender.send(frame);
                        }
                        Err(error) => {
                            tracing::error!(%error, "X11 capture stopped");
                            break;
                        }
                    }
                    thread::park_timeout(interval.saturating_sub(time.elapsed()));
                }
            })
            .map_err(platform)?;
        self.worker = Some(Worker { stop, handle });
        match started.recv().map_err(platform)? {
            Ok(()) => Ok(receiver),
            Err(error) => {
                self.stop()?;
                Err(error)
            }
        }
    }

    fn stop(&mut self) -> Result<()> {
        if let Some(worker) = self.worker.take() {
            worker.stop.store(true, Ordering::Release);
            worker.handle.thread().unpark();
            worker
                .handle
                .join()
                .map_err(|_| platform("capture worker panicked"))?;
        }
        Ok(())
    }
}

impl Drop for X11Capturer {
    fn drop(&mut self) {
        let _ = self.stop();
    }
}

struct SharedImage {
    segment: u32,
    address: NonNull<u8>,
    length: usize,
}

impl SharedImage {
    fn new(conn: &RustConnection, length: usize) -> Result<Self> {
        conn.shm_query_version()
            .map_err(platform)?
            .reply()
            .map_err(platform)?;
        let segment = conn.generate_id().map_err(platform)?;
        // SAFETY: A private segment with owner-only access and a checked image size.
        let id = unsafe { libc::shmget(libc::IPC_PRIVATE, length, libc::IPC_CREAT | 0o600) };
        if id < 0 {
            return Err(platform(std::io::Error::last_os_error()));
        }
        // SAFETY: Attach the new live segment at an OS-selected address.
        let pointer = unsafe { libc::shmat(id, std::ptr::null(), 0) };
        if pointer == (-1_isize) as *mut libc::c_void {
            // SAFETY: The newly created segment has no attachments.
            unsafe {
                libc::shmctl(id, libc::IPC_RMID, std::ptr::null_mut());
            }
            return Err(platform(std::io::Error::last_os_error()));
        }
        let attach = conn
            .shm_attach(segment, id as u32, false)
            .map_err(platform)
            .and_then(|cookie| cookie.check().map_err(platform));
        // SAFETY: Mark for removal after the X server has attached; both mappings
        // keep it alive, including when the connection is dropped unexpectedly.
        unsafe {
            libc::shmctl(id, libc::IPC_RMID, std::ptr::null_mut());
        }
        if let Err(error) = attach {
            // SAFETY: This is our one successful local attachment.
            unsafe {
                libc::shmdt(pointer);
            }
            return Err(error);
        }
        Ok(Self {
            segment,
            address: NonNull::new(pointer.cast())
                .ok_or_else(|| platform("null shared memory address"))?,
            length,
        })
    }
}

impl Drop for SharedImage {
    fn drop(&mut self) {
        // SAFETY: The server is detached by Grabber before this local mapping is
        // removed. No Rust slices into the mapping survive a frame copy.
        unsafe {
            libc::shmdt(self.address.as_ptr().cast());
        }
    }
}

struct Layout {
    bytes_per_pixel: usize,
    stride: usize,
    masks: [u32; 3],
    little: bool,
}

impl Layout {
    fn decode(&self, input: &[u8], width: u32, height: u32) -> Result<Vec<u8>> {
        if input.len() < self.stride * height as usize {
            return Err(platform("truncated X11 image"));
        }
        let mut bgra = vec![0; width as usize * height as usize * 4];
        for y in 0..height as usize {
            for x in 0..width as usize {
                let source =
                    &input[y * self.stride + x * self.bytes_per_pixel..][..self.bytes_per_pixel];
                let mut value = 0u32;
                for (i, byte) in source.iter().enumerate() {
                    value |= u32::from(*byte)
                        << (8 * if self.little {
                            i
                        } else {
                            self.bytes_per_pixel - i - 1
                        });
                }
                let offset = (y * width as usize + x) * 4;
                for (channel, mask) in self.masks.iter().rev().enumerate() {
                    let maximum = mask >> mask.trailing_zeros();
                    let component = (value & mask) >> mask.trailing_zeros();
                    bgra[offset + channel] = ((u64::from(component) * 255 + u64::from(maximum) / 2)
                        / u64::from(maximum)) as u8;
                }
                bgra[offset + 3] = 255;
            }
        }
        Ok(bgra)
    }
}

struct Grabber {
    conn: RustConnection,
    root: Window,
    display: DisplayInfo,
    layout: Layout,
    shared: Option<SharedImage>,
    damage: Option<u32>,
    first: bool,
}

impl Grabber {
    fn new(id: &str, show_cursor: bool) -> Result<Self> {
        let (conn, screen) = connect()?;
        let display = enumerate(&conn, screen)?
            .into_iter()
            .find(|info| info.id == id)
            .ok_or_else(|| CaptureError::DisplayNotFound(id.into()))?;
        let setup = conn.setup();
        let screen = &setup.roots[screen];
        let visual = screen
            .allowed_depths
            .iter()
            .flat_map(|depth| &depth.visuals)
            .find(|visual| visual.visual_id == screen.root_visual)
            .ok_or_else(|| platform("root visual unavailable"))?;
        let format = setup
            .pixmap_formats
            .iter()
            .find(|format| format.depth == screen.root_depth)
            .ok_or_else(|| platform("root pixel format unavailable"))?;
        if visual.class != VisualClass::TRUE_COLOR
            || ![16, 24, 32].contains(&format.bits_per_pixel)
            || ![8, 16, 32].contains(&format.scanline_pad)
            || [visual.red_mask, visual.green_mask, visual.blue_mask].contains(&0)
        {
            return Err(platform("unsupported X11 root visual"));
        }
        let root = screen.root;
        let stride = (display.width as usize * usize::from(format.bits_per_pixel))
            .div_ceil(usize::from(format.scanline_pad))
            * usize::from(format.scanline_pad)
            / 8;
        let layout = Layout {
            bytes_per_pixel: usize::from(format.bits_per_pixel / 8),
            stride,
            masks: [visual.red_mask, visual.green_mask, visual.blue_mask],
            little: setup.image_byte_order == ImageOrder::LSB_FIRST,
        };
        let shared = match SharedImage::new(&conn, stride * display.height as usize) {
            Ok(shared) => Some(shared),
            Err(error) => {
                tracing::debug!(%error, "MIT-SHM unavailable; using GetImage");
                None
            }
        };
        let damage = (|| -> Result<_> {
            conn.damage_query_version(1, 1)
                .map_err(platform)?
                .reply()
                .map_err(platform)?;
            let id = conn.generate_id().map_err(platform)?;
            conn.damage_create(id, root, damage::ReportLevel::RAW_RECTANGLES)
                .map_err(platform)?
                .check()
                .map_err(platform)?;
            Ok(id)
        })()
        .ok();
        conn.randr_select_input(
            root,
            randr::NotifyMask::SCREEN_CHANGE
                | randr::NotifyMask::CRTC_CHANGE
                | randr::NotifyMask::OUTPUT_CHANGE,
        )
        .map_err(platform)?
        .check()
        .map_err(platform)?;
        if show_cursor {
            conn.xfixes_query_version(2, 0)
                .map_err(platform)?
                .reply()
                .map_err(platform)?;
        }
        Ok(Self {
            conn,
            root,
            display,
            layout,
            shared,
            damage,
            first: true,
        })
    }

    fn frame(&mut self, show_cursor: bool) -> Result<Frame> {
        let info = &self.display;
        let (x, y) = (info.position_pixels.x as i16, info.position_pixels.y as i16);
        let (width, height) = (info.width as u16, info.height as u16);
        if let Some(damage) = self.damage {
            self.conn
                .damage_subtract(damage, x11rb::NONE, x11rb::NONE)
                .map_err(platform)?
                .check()
                .map_err(platform)?;
        }
        let shared_pixels = self.shared.as_ref().map(|shared| -> Result<_> {
            let reply = self
                .conn
                .shm_get_image(
                    self.root,
                    x,
                    y,
                    width,
                    height,
                    !0,
                    u8::from(ImageFormat::Z_PIXMAP),
                    shared.segment,
                    0,
                )
                .map_err(platform)?
                .reply()
                .map_err(platform)?;
            if reply.size as usize != shared.length {
                return Err(platform("unexpected MIT-SHM image size"));
            }
            // SAFETY: The matching reply confirms the X server finished writing;
            // the mapping is at least length bytes and remains live for decoding.
            self.layout.decode(
                unsafe { std::slice::from_raw_parts(shared.address.as_ptr(), shared.length) },
                info.width,
                info.height,
            )
        });
        let mut pixels = match shared_pixels {
            Some(Ok(pixels)) => pixels,
            result => {
                if let Some(Err(error)) = result {
                    tracing::debug!(%error, "MIT-SHM failed; switching to GetImage");
                    if let Some(shared) = self.shared.take() {
                        let _ = self
                            .conn
                            .shm_detach(shared.segment)
                            .map(|cookie| cookie.check());
                    }
                }
                let image = self
                    .conn
                    .get_image(ImageFormat::Z_PIXMAP, self.root, x, y, width, height, !0)
                    .map_err(platform)?
                    .reply()
                    .map_err(platform)?;
                self.layout.decode(&image.data, info.width, info.height)?
            }
        };
        let mut dirty = Vec::new();
        // All drawing events preceding the image reply are now queued. Raw
        // rectangles also include changes accumulated before this frame request.
        while let Some(event) = self.conn.poll_for_event().map_err(platform)? {
            match event {
                Event::DamageNotify(event) if Some(event.damage) == self.damage => {
                    dirty.push(Rect {
                        x: i32::from(event.area.x) - info.position_pixels.x,
                        y: i32::from(event.area.y) - info.position_pixels.y,
                        width: u32::from(event.area.width),
                        height: u32::from(event.area.height),
                    })
                }
                Event::RandrNotify(_) | Event::RandrScreenChangeNotify(_) => {
                    return Err(platform("display layout changed; restart capture"));
                }
                _ => {}
            }
        }
        if show_cursor {
            let cursor = cursor_image(&self.conn)?;
            blend(&mut pixels, info, &cursor);
        }
        let dirty_rects = if self.first || self.damage.is_none() || show_cursor || dirty.len() > 256
        {
            None
        } else {
            Some(merge_dirty_rects(dirty, info.width, info.height))
        };
        self.first = false;
        Ok(CpuFrame {
            width: info.width,
            height: info.height,
            stride: info.width as usize * 4,
            format: PixelFormat::Bgra,
            data: pixels.into(),
            timestamp: Instant::now(),
            dirty_rects,
        }
        .into())
    }
}

impl Drop for Grabber {
    fn drop(&mut self) {
        if let Some(shared) = &self.shared {
            let _ = self
                .conn
                .shm_detach(shared.segment)
                .map(|cookie| cookie.check());
        }
        if let Some(damage) = self.damage {
            let _ = self.conn.damage_destroy(damage);
        }
    }
}

fn straight_rgba(argb: &[u32]) -> Vec<u8> {
    argb.iter()
        .flat_map(|pixel| {
            let alpha = pixel >> 24;
            let component = |shift: u32| {
                if alpha == 0 {
                    0
                } else {
                    ((((pixel >> shift) & 255) * 255 + alpha / 2) / alpha).min(255) as u8
                }
            };
            [component(16), component(8), component(0), alpha as u8]
        })
        .collect()
}

fn cursor_image(conn: &RustConnection) -> Result<CursorState> {
    let cursor = conn
        .xfixes_get_cursor_image()
        .map_err(platform)?
        .reply()
        .map_err(platform)?;
    decode_cursor_image(cursor)
}

fn decode_cursor_image(cursor: xfixes::GetCursorImageReply) -> Result<CursorState> {
    if cursor.cursor_image.len() != usize::from(cursor.width) * usize::from(cursor.height) {
        return Err(platform("truncated cursor image"));
    }
    let rgba = straight_rgba(&cursor.cursor_image);
    let visible = rgba.chunks_exact(4).any(|pixel| pixel[3] != 0);
    // GTK can hide the pointer with a transparent 1x1 XFixes cursor whose
    // hotspot is (1, 1). Keep the hidden shape valid for the cursor channel.
    let shape = if visible {
        CursorShape::new(
            u32::from(cursor.width),
            u32::from(cursor.height),
            Point {
                x: i32::from(cursor.xhot.min(cursor.width - 1)),
                y: i32::from(cursor.yhot.min(cursor.height - 1)),
            },
            rgba.into(),
        )
    } else {
        CursorShape::new(1, 1, Point { x: 0, y: 0 }, Bytes::from_static(&[0; 4]))
    };
    Ok(CursorState {
        shape,
        position_pixels: Point {
            x: i32::from(cursor.x),
            y: i32::from(cursor.y),
        },
        position_points: LogicalPoint {
            x: f64::from(cursor.x),
            y: f64::from(cursor.y),
        },
        display_id: None,
        visible,
    })
}

fn blend(pixels: &mut [u8], info: &DisplayInfo, cursor: &CursorState) {
    let left = cursor.position_pixels.x - info.position_pixels.x - cursor.shape.hotspot.x;
    let top = cursor.position_pixels.y - info.position_pixels.y - cursor.shape.hotspot.y;
    for sy in 0..cursor.shape.height as i32 {
        for sx in 0..cursor.shape.width as i32 {
            let (x, y) = (left + sx, top + sy);
            if x < 0 || y < 0 || x >= info.width as i32 || y >= info.height as i32 {
                continue;
            }
            let source = (sy as usize * cursor.shape.width as usize + sx as usize) * 4;
            let dest = (y as usize * info.width as usize + x as usize) * 4;
            let a = u32::from(cursor.shape.rgba[source + 3]);
            for channel in 0..3 {
                pixels[dest + channel] = ((u32::from(cursor.shape.rgba[source + 2 - channel]) * a
                    + u32::from(pixels[dest + channel]) * (255 - a)
                    + 127)
                    / 255) as u8;
            }
        }
    }
}

pub(crate) struct X11CursorSource {
    conn: RustConnection,
    screen: usize,
    image: Option<(u32, CursorState)>,
    cursor_serial: Option<u32>,
    displays: Option<Vec<DisplayInfo>>,
}

impl X11CursorSource {
    pub(crate) fn new() -> Result<Self> {
        let (conn, screen) = connect()?;
        conn.xfixes_query_version(2, 0)
            .map_err(platform)?
            .reply()
            .map_err(platform)?;
        let root = conn.setup().roots[screen].root;
        conn.xfixes_select_cursor_input(root, xfixes::CursorNotifyMask::DISPLAY_CURSOR)
            .map_err(platform)?
            .check()
            .map_err(platform)?;
        conn.randr_select_input(
            root,
            randr::NotifyMask::SCREEN_CHANGE
                | randr::NotifyMask::CRTC_CHANGE
                | randr::NotifyMask::OUTPUT_CHANGE,
        )
        .map_err(platform)?
        .check()
        .map_err(platform)?;
        Ok(Self {
            conn,
            screen,
            image: None,
            cursor_serial: None,
            displays: None,
        })
    }
}

impl CursorSource for X11CursorSource {
    fn poll(&mut self) -> Result<CursorState> {
        let root = self.conn.setup().roots[self.screen].root;
        let pointer = self
            .conn
            .query_pointer(root)
            .map_err(platform)?
            .reply()
            .map_err(platform)?;
        // The reply orders cursor changes that precede this position query.
        while let Some(event) = self.conn.poll_for_event().map_err(platform)? {
            match event {
                Event::XfixesCursorNotify(event) => self.cursor_serial = Some(event.cursor_serial),
                Event::RandrNotify(_) | Event::RandrScreenChangeNotify(_) => self.displays = None,
                _ => {}
            }
        }
        if self
            .image
            .as_ref()
            .is_none_or(|(serial, _)| Some(*serial) != self.cursor_serial)
        {
            let image = self
                .conn
                .xfixes_get_cursor_image()
                .map_err(platform)?
                .reply()
                .map_err(platform)?;
            let serial = image.cursor_serial;
            self.image = Some((serial, decode_cursor_image(image)?));
            self.cursor_serial = Some(serial);
        }
        if self.displays.is_none() {
            self.displays = Some(enumerate(&self.conn, self.screen)?);
        }
        let mut state = self
            .image
            .as_ref()
            .expect("cursor image was read")
            .1
            .clone();
        state.position_pixels = Point {
            x: i32::from(pointer.root_x),
            y: i32::from(pointer.root_y),
        };
        state.position_points = LogicalPoint {
            x: f64::from(pointer.root_x),
            y: f64::from(pointer.root_y),
        };
        state.display_id = self
            .displays
            .iter()
            .flatten()
            .find(|info| pointer.same_screen && info.contains_pixel(state.position_pixels))
            .map(|info| info.id.clone());
        Ok(state)
    }
}

pub(super) fn shared_cursor() -> CursorReader {
    CursorReader::polling(|| {
        let mut source = None;
        move || {
            if source.is_none() {
                source = Some(X11CursorSource::new()?);
            }
            let result = source.as_mut().expect("connected cursor source").poll();
            if result.is_err() {
                source = None;
            }
            result.map(Some)
        }
    })
}

#[cfg(test)]
mod tests;
