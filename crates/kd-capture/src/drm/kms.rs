use std::{
    collections::HashMap,
    fs::{self, File, OpenOptions},
    io,
    num::NonZeroU32,
    os::{
        fd::{AsFd, AsRawFd, BorrowedFd, OwnedFd},
        unix::fs::{FileTypeExt, MetadataExt, OpenOptionsExt},
    },
    path::{Path, PathBuf},
    sync::Arc,
};

use ::drm::{
    ClientCapability, Device as _,
    buffer::{self, DrmFourcc},
    control::{
        self, Device as _, FbCmd2Flags, PlaneType, PropertyValueSet, connector, crtc, framebuffer,
        plane, property,
    },
};

use crate::{DisplayInfo, LogicalPoint, Point, Result};

use super::{
    pixels::{self, Area, Layout, Rows},
    platform,
};

const DEVICE_DIR: &str = "/dev/dri";
const SYSFS_DIR: &str = "/sys/class/drm";

fn numbered_node(name: &str, prefix: &str) -> bool {
    name.strip_prefix(prefix).is_some_and(|suffix| {
        !suffix.is_empty() && suffix.bytes().all(|byte| byte.is_ascii_digit())
    })
}

fn open_node(path: &Path) -> io::Result<File> {
    let file = OpenOptions::new()
        .read(true)
        .write(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)?;
    if !file.metadata()?.file_type().is_char_device() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "not a DRM device node",
        ));
    }
    Ok(file)
}

pub(super) struct Card {
    file: File,
    node: PathBuf,
    id: String,
    primary_planes: Vec<Plane>,
    pub cursor_planes: Vec<Plane>,
}

impl AsFd for Card {
    fn as_fd(&self) -> BorrowedFd<'_> {
        self.file.as_fd()
    }
}

impl ::drm::Device for Card {}
impl control::Device for Card {}

impl Card {
    fn open(node: PathBuf) -> io::Result<Self> {
        let file = open_node(&node)?;
        let name = node.file_name().expect("DRM card basename");
        let device = Path::new(SYSFS_DIR).join(name).join("device");
        let id = fs::canonicalize(device)
            .ok()
            .map(|path| path.to_string_lossy().into_owned())
            .unwrap_or_else(|| name.to_string_lossy().into_owned());
        let mut card = Self {
            file,
            node,
            id,
            primary_planes: Vec::new(),
            cursor_planes: Vec::new(),
        };
        // Opening a primary node can implicitly acquire master if there is no
        // other master. Drop it immediately so display managers can start.
        let _ = card.release_master_lock();
        if card
            .set_client_capability(ClientCapability::Atomic, true)
            .is_ok()
        {
            // Some virtual GPUs expose cursor planes only to clients aware of hotspots.
            let _ = card.set_client_capability(ClientCapability::CursorPlaneHotspot, true);
        } else {
            let _ = card.set_client_capability(ClientCapability::UniversalPlanes, true);
        }
        if let Ok(handles) = card.plane_handles() {
            for handle in handles {
                let (kind, plane) = Plane::new(&card, handle)?;
                if kind == Some(PlaneType::Primary as u64) {
                    card.primary_planes.push(plane);
                } else if kind == Some(PlaneType::Cursor as u64) {
                    card.cursor_planes.push(plane);
                }
            }
        }
        Ok(card)
    }

    pub fn render_file(&self) -> io::Result<File> {
        let device = Path::new(SYSFS_DIR)
            .join(self.node.file_name().expect("DRM card basename"))
            .join("device/drm");
        if let Ok(entries) = fs::read_dir(device) {
            for entry in entries.flatten() {
                let name = entry.file_name();
                if name
                    .to_str()
                    .is_some_and(|name| numbered_node(name, "renderD"))
                    && let Ok(file) = open_node(&Path::new(DEVICE_DIR).join(name))
                {
                    return Ok(file);
                }
            }
        }
        self.file.try_clone()
    }

    fn outputs(self: &Arc<Self>) -> io::Result<Vec<Output>> {
        let resources = self.resource_handles()?;
        let mut outputs = Vec::new();
        for &handle in resources.connectors() {
            // Do not force a connector probe while the compositor owns KMS.
            let connector = self.get_connector(handle, false)?;
            if connector.state() != connector::State::Connected {
                continue;
            }
            let Some(encoder) = connector.current_encoder() else {
                continue;
            };
            let Some(crtc) = self.get_encoder(encoder)?.crtc() else {
                continue;
            };
            let crtc_info = self.get_crtc(crtc)?;
            let Some(mode) = crtc_info
                .mode()
                .filter(|_| crtc_info.framebuffer().is_some())
            else {
                continue;
            };
            if !self.crtc_active(crtc)? {
                continue;
            }
            let (width, height) = mode.size();
            let (x, y) = crtc_info.position();
            let name = connector.to_string();
            outputs.push(Output {
                card: self.clone(),
                crtc,
                info: DisplayInfo {
                    id: format!("drm:{}/{name}", self.id),
                    name,
                    width: u32::from(width),
                    height: u32::from(height),
                    scale_factor: 1.0,
                    position_pixels: Point {
                        x: x as i32,
                        y: y as i32,
                    },
                    position_points: LogicalPoint {
                        x: f64::from(x),
                        y: f64::from(y),
                    },
                    is_primary: false,
                    is_virtual: false,
                },
            });
        }
        Ok(outputs)
    }

    fn crtc_active(&self, crtc: crtc::Handle) -> io::Result<bool> {
        for (&property, &value) in self.get_properties(crtc)?.iter() {
            if self.get_property(property)?.name().to_bytes() == b"ACTIVE" {
                return Ok(value != 0);
            }
        }
        // Legacy drivers expose the active mode through GETCRTC alone.
        Ok(true)
    }
}

#[derive(Clone)]
pub(super) struct Output {
    pub card: Arc<Card>,
    pub crtc: crtc::Handle,
    pub info: DisplayInfo,
}

impl Output {
    pub fn framebuffer(&self) -> Result<(framebuffer::Handle, Area)> {
        let crtc = self
            .card
            .get_crtc(self.crtc)
            .map_err(|_| super::restart())?;
        let (width, height) = (self.info.width, self.info.height);
        let (x, y) = crtc.position();
        let Some(mode) = crtc.mode() else {
            return Err(super::restart());
        };
        let size = mode.size();
        if (u32::from(size.0), u32::from(size.1)) != (width, height)
            || (x as i32, y as i32) != (self.info.position_pixels.x, self.info.position_pixels.y)
        {
            return Err(super::restart());
        }
        for plane in &self.card.primary_planes {
            let state = plane.state(&self.card)?;
            if !state.on_crtc(self.crtc) {
                continue;
            }
            let Some(fb) = state.framebuffer() else {
                return Err(super::restart());
            };
            let area = state.source()?;
            // A crop of a larger framebuffer is common. Rotation, scaling and
            // partial primary planes require compositor-specific composition.
            if state.get("rotation").is_some_and(|flags| flags != 1)
                || state.get("CRTC_X") != Some(0)
                || state.get("CRTC_Y") != Some(0)
                || state.get("CRTC_W") != Some(u64::from(width))
                || state.get("CRTC_H") != Some(u64::from(height))
                || (area.width, area.height) != (width, height)
            {
                return Err(platform(
                    "primary plane rotation, scaling or partial coverage is unsupported",
                ));
            }
            return Ok((fb, area));
        }
        let fb = crtc.framebuffer().ok_or_else(super::restart)?;
        Ok((
            fb,
            Area {
                x,
                y,
                width,
                height,
            },
        ))
    }
}

pub(super) fn outputs(previous: &[Output]) -> Result<Vec<Output>> {
    let mut nodes = fs::read_dir(DEVICE_DIR)
        .map_err(|error| platform(format_args!("{DEVICE_DIR}: {error}")))?
        .filter_map(std::result::Result::ok)
        .filter(|entry| {
            entry
                .file_name()
                .to_str()
                .is_some_and(|name| numbered_node(name, "card"))
        })
        .map(|entry| entry.path())
        .collect::<Vec<_>>();
    nodes.sort();

    let mut error = None;
    let mut outputs = Vec::new();
    for node in nodes {
        let Ok(metadata) = fs::symlink_metadata(&node) else {
            continue;
        };
        if !metadata.file_type().is_char_device() {
            continue;
        }
        let dev = metadata.rdev();
        // logind and libinput use seat0 when udev does not assign another seat.
        let database = format!("/run/udev/data/c{}:{}", libc::major(dev), libc::minor(dev));
        if fs::read_to_string(database).is_ok_and(|text| {
            text.lines()
                .filter_map(|line| line.strip_prefix("E:ID_SEAT="))
                .any(|seat| seat != "seat0")
        }) {
            continue;
        }
        let existing = previous.iter().find(|output| output.card.node == node);
        let card = existing
            .map(|output| Ok(output.card.clone()))
            .unwrap_or_else(|| Card::open(node.clone()).map(Arc::new));
        match card.and_then(|card| card.outputs()) {
            Ok(found) => outputs.extend(found),
            Err(cause) => {
                tracing::debug!(card = %node.display(), %cause, "could not inspect DRM card");
                error = Some(platform(format_args!("{}: {cause}", node.display())));
            }
        }
    }
    outputs.sort_by(|a, b| a.info.id.cmp(&b.info.id));
    let first = outputs.first_mut().ok_or_else(|| {
        error.unwrap_or_else(|| {
            platform("seat0 has no connected output with an active DRM framebuffer")
        })
    })?;
    first.info.is_primary = true;
    Ok(outputs)
}

pub(super) struct Plane {
    handle: plane::Handle,
    properties: HashMap<String, property::Handle>,
}

impl Plane {
    fn new(card: &Card, handle: plane::Handle) -> io::Result<(Option<u64>, Self)> {
        let mut properties = HashMap::new();
        let mut kind = None;
        for (&property, &value) in card.get_properties(handle)?.iter() {
            let info = card.get_property(property)?;
            let name = info.name().to_string_lossy();
            if name == "type" {
                kind = Some(value);
            }
            properties.insert(name.into_owned(), property);
        }
        Ok((kind, Self { handle, properties }))
    }

    pub fn state(&self, card: &Card) -> Result<PlaneState<'_>> {
        let values = card
            .get_properties(self.handle)
            .map_err(|error| platform(format_args!("query KMS plane: {error}")))?;
        Ok(PlaneState {
            plane: self,
            values,
        })
    }
}

pub(super) struct PlaneState<'a> {
    plane: &'a Plane,
    values: PropertyValueSet,
}

impl PlaneState<'_> {
    pub fn get(&self, property: &str) -> Option<u64> {
        let handle = self.plane.properties.get(property)?;
        self.values
            .iter()
            .find_map(|(key, &value)| (key == handle).then_some(value))
    }

    pub fn on_crtc(&self, crtc: crtc::Handle) -> bool {
        self.get("CRTC_ID") == Some(u64::from(u32::from(crtc)))
    }

    pub fn framebuffer(&self) -> Option<framebuffer::Handle> {
        control::from_u32(self.get("FB_ID")? as u32)
    }

    pub fn source(&self) -> Result<Area> {
        let pixel = |property| match self.get(property) {
            Some(value) if value & 0xffff == 0 => Ok((value >> 16) as u32),
            _ => Err(platform(
                "KMS plane has fractional or unavailable source coordinates",
            )),
        };
        Ok(Area {
            x: pixel("SRC_X")?,
            y: pixel("SRC_Y")?,
            width: pixel("SRC_W")?,
            height: pixel("SRC_H")?,
        })
    }
}

/// GetFB2 allocates fresh GEM handles even when a framebuffer was already read.
/// Close every distinct handle, including on invalid format or export failure.
struct GemHandles<'a> {
    card: &'a Card,
    handles: [u32; 4],
}

impl Drop for GemHandles<'_> {
    fn drop(&mut self) {
        for (i, &handle) in self.handles.iter().enumerate() {
            if handle != 0
                && !self.handles[..i].contains(&handle)
                && let Err(error) = drm_ffi::gem::close(self.card.as_fd(), handle)
            {
                tracing::warn!(%error, "could not close DRM framebuffer handle");
            }
        }
    }
}

pub(super) struct BufferPlane {
    pub fd: OwnedFd,
    pub pitch: u32,
    pub offset: u32,
}

pub(super) struct Buffer {
    pub size: (u32, u32),
    pub format: DrmFourcc,
    pub layout: Layout,
    pub planes: Vec<BufferPlane>,
}

impl Buffer {
    pub fn export(card: &Card, fb: framebuffer::Handle) -> io::Result<Self> {
        // Use the raw GetFB2 result so the handles are owned before converting
        // the pixel format, including fourcc values unknown to this DRM crate.
        let info = drm_ffi::mode::get_framebuffer2(card.as_fd(), fb.into())?;
        let handles = GemHandles {
            card,
            handles: info.handles,
        };
        if handles.handles[0] == 0 {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "GetFB2 returned no GEM handles (the helper needs CAP_SYS_ADMIN)",
            ));
        }
        let format = DrmFourcc::try_from(info.pixel_format).map_err(|_| {
            io::Error::new(
                io::ErrorKind::Unsupported,
                format!("unknown DRM fourcc {:#x}", info.pixel_format),
            )
        })?;
        let layout = pixels::layout(
            FbCmd2Flags::from_bits_truncate(info.flags)
                .contains(FbCmd2Flags::MODIFIERS)
                .then_some(info.modifier[0]),
        )
        .map_err(io::Error::other)?;
        let mut planes = Vec::new();
        for (i, &handle) in handles.handles.iter().enumerate() {
            let Some(handle) = NonZeroU32::new(handle) else {
                break;
            };
            planes.push(BufferPlane {
                fd: card.buffer_to_prime_fd(buffer::Handle::from(handle), ::drm::CLOEXEC)?,
                pitch: info.pitches[i],
                offset: info.offsets[i],
            });
        }
        Ok(Self {
            size: (info.width, info.height),
            format,
            layout,
            planes,
        })
    }

    pub fn linear_pixels(&self, area: Area) -> Result<Vec<u8>> {
        pixels::check_format(self.format)?;
        let [plane] = self.planes.as_slice() else {
            return Err(platform("linear RGB framebuffer must have one plane"));
        };
        let rows = Rows::new(area, self.size, plane.offset, plane.pitch)?;
        let mapping = Mapping::new(&plane.fd, rows.end)?;
        sync(&plane.fd, DMA_READ)?;
        let pixels = rows.copy_bgra(mapping.bytes(), self.format, area);
        let end = sync(&plane.fd, DMA_READ | DMA_END);
        let pixels = pixels?;
        end?;
        Ok(pixels)
    }
}

const DMA_READ: u64 = 1;
const DMA_END: u64 = 4;
nix::ioctl_write_ptr!(dma_buf_sync, b'b', 0, u64);

fn sync(fd: &OwnedFd, flags: u64) -> Result<()> {
    loop {
        // SAFETY: DMA_BUF_IOCTL_SYNC reads one u64 during the call.
        match unsafe { dma_buf_sync(fd.as_raw_fd(), &flags) } {
            Ok(_) => return Ok(()),
            Err(nix::errno::Errno::EINTR | nix::errno::Errno::EAGAIN) => continue,
            Err(error) => return Err(platform(format_args!("synchronize dma-buf: {error}"))),
        }
    }
}

struct Mapping {
    address: *mut libc::c_void,
    len: usize,
}

impl Mapping {
    fn new(fd: &OwnedFd, len: usize) -> Result<Self> {
        let fd = fd.as_raw_fd();
        // SAFETY: the fd is the exported dma-buf. SEEK_END and SEEK_SET at
        // offset 0 are the dma-buf size-query interface.
        let size = unsafe { libc::lseek(fd, 0, libc::SEEK_END) };
        if size < 0 {
            return Err(platform(format_args!(
                "query dma-buf size: {}",
                io::Error::last_os_error()
            )));
        }
        if (size as u64) < len as u64 {
            return Err(platform("framebuffer extent exceeds its dma-buf"));
        }
        // SAFETY: len was checked against the backing object. The map is read-only
        // and lives until after the DMA_BUF_IOCTL_SYNC read section.
        let address = unsafe {
            libc::mmap(
                std::ptr::null_mut(),
                len,
                libc::PROT_READ,
                libc::MAP_SHARED,
                fd,
                0,
            )
        };
        if address == libc::MAP_FAILED {
            return Err(platform(format_args!(
                "mmap linear dma-buf: {}",
                io::Error::last_os_error()
            )));
        }
        Ok(Self { address, len })
    }

    fn bytes(&self) -> &[u8] {
        // SAFETY: this live mapping contains len readable bytes.
        unsafe { std::slice::from_raw_parts(self.address.cast(), self.len) }
    }
}

impl Drop for Mapping {
    fn drop(&mut self) {
        // SAFETY: this is the address and length returned by mmap above.
        unsafe { libc::munmap(self.address, self.len) };
    }
}
