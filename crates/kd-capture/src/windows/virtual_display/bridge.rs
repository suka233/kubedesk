//! The service reaches the existing SYSTEM capture helper through a local pipe.

use std::{
    fs::File,
    io::{self, Read, Write},
    os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle},
    sync::{Mutex, OnceLock},
    thread::JoinHandle,
    time::{Duration, Instant},
};

use windows::{
    Win32::{
        Foundation::{
            ERROR_FILE_NOT_FOUND, ERROR_PIPE_BUSY, ERROR_PIPE_CONNECTED, HANDLE, HLOCAL,
            INVALID_HANDLE_VALUE, LocalFree,
        },
        Security::{
            Authorization::{
                ConvertStringSecurityDescriptorToSecurityDescriptorW, GetSecurityInfo,
                SE_KERNEL_OBJECT,
            },
            GetTokenInformation, IsWellKnownSid, OWNER_SECURITY_INFORMATION, PSECURITY_DESCRIPTOR,
            PSID, SECURITY_ATTRIBUTES, TOKEN_QUERY, TOKEN_USER, TokenUser, WinLocalSystemSid,
        },
        Storage::FileSystem::{
            CreateFileW, FILE_FLAG_FIRST_PIPE_INSTANCE, FILE_FLAGS_AND_ATTRIBUTES,
            FILE_GENERIC_READ, FILE_GENERIC_WRITE, FILE_SHARE_MODE, OPEN_EXISTING,
            PIPE_ACCESS_DUPLEX, READ_CONTROL, SECURITY_IDENTIFICATION, SECURITY_SQOS_PRESENT,
        },
        System::{
            Pipes::{
                ConnectNamedPipe, CreateNamedPipeW, GetNamedPipeServerSessionId,
                PIPE_REJECT_REMOTE_CLIENTS, PIPE_UNLIMITED_INSTANCES,
            },
            RemoteDesktop::{ProcessIdToSessionId, WTSGetActiveConsoleSessionId},
            Threading::{GetCurrentProcess, OpenProcessToken},
        },
    },
    core::{HRESULT, PCWSTR, w},
};

use super::{
    LocalDisplay, Mode, Options, Placement,
    model::{VERSION, decode, encode},
};
use crate::{CaptureError, DisplayInfo, LogicalPoint, Point, Result};

const CREATE: u32 = 1;
const DISPLAY: u32 = 2;
const RESIZE: u32 = 3;
const RELEASE: u32 = 4;
const PLACE: u32 = 5;
const SCALE: u32 = 6;
const MAX_ID_BYTES: usize = 512;

fn operation(command: u32) -> &'static str {
    match command {
        CREATE => "create",
        DISPLAY => "read display",
        RESIZE => "resize",
        RELEASE => "release",
        PLACE => "place",
        SCALE => "set scale",
        _ => "unknown",
    }
}

fn pipe_name(session: u32) -> Vec<u16> {
    format!(r"\\.\pipe\KubeDesk.VirtualDisplay.1.{session}")
        .encode_utf16()
        .chain([0])
        .collect()
}

fn current_session() -> Option<u32> {
    let mut session = 0;
    // SAFETY: The returned session ID is written to the live output.
    unsafe { ProcessIdToSessionId(std::process::id(), &mut session) }.ok()?;
    Some(session)
}

fn console() -> Option<u32> {
    // SAFETY: This is an argument-free system query.
    let id = unsafe { WTSGetActiveConsoleSessionId() };
    (id != 0 && id != u32::MAX).then_some(id)
}

pub(super) fn in_console() -> bool {
    console().is_some_and(|session| current_session() == Some(session))
}

fn is_system() -> bool {
    let mut token = HANDLE::default();
    // SAFETY: The process pseudo-handle is valid and the successful call returns an owned token.
    if unsafe { OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) }.is_err() {
        return false;
    }
    // SAFETY: OpenProcessToken transferred ownership of this handle.
    let token = unsafe { OwnedHandle::from_raw_handle(token.0) };
    let mut data = [0usize; 16];
    let mut length = 0;
    // SAFETY: The buffer has pointer alignment and room for TOKEN_USER and the SYSTEM SID.
    unsafe {
        GetTokenInformation(
            HANDLE(token.as_raw_handle()),
            TokenUser,
            Some(data.as_mut_ptr().cast()),
            size_of_val(&data) as u32,
            &mut length,
        )
        .is_ok()
            && IsWellKnownSid(
                (*data.as_ptr().cast::<TOKEN_USER>()).User.Sid,
                WinLocalSystemSid,
            )
            .as_bool()
    }
}

fn create_pipe(name: &[u16], first: bool) -> windows::core::Result<File> {
    let mut descriptor = PSECURITY_DESCRIPTOR::default();
    // SAFETY: The descriptor result is allocated by Windows and freed below.
    unsafe {
        ConvertStringSecurityDescriptorToSecurityDescriptorW(
            w!("O:SYG:SYD:P(A;;GA;;;SY)"),
            1,
            &mut descriptor,
            None,
        )?;
    }
    let attrs = SECURITY_ATTRIBUTES {
        nLength: size_of::<SECURITY_ATTRIBUTES>() as u32,
        lpSecurityDescriptor: descriptor.0,
        bInheritHandle: false.into(),
    };
    let mode = PIPE_ACCESS_DUPLEX
        | if first {
            FILE_FLAG_FIRST_PIPE_INSTANCE
        } else {
            FILE_FLAGS_AND_ATTRIBUTES(0)
        };
    // SAFETY: The name is terminated, and the attributes remain live for pipe creation.
    unsafe {
        let handle = CreateNamedPipeW(
            PCWSTR(name.as_ptr()),
            mode,
            PIPE_REJECT_REMOTE_CLIENTS,
            PIPE_UNLIMITED_INSTANCES,
            1024,
            1024,
            0,
            Some(&attrs),
        );
        let result = if handle == INVALID_HANDLE_VALUE {
            Err(windows::core::Error::from_thread())
        } else {
            Ok(File::from_raw_handle(handle.0))
        };
        let _ = LocalFree(Some(HLOCAL(descriptor.0)));
        result
    }
}

fn verify_server(handle: HANDLE, session: u32) -> Result<()> {
    let mut actual = 0;
    let mut owner = PSID::default();
    let mut descriptor = PSECURITY_DESCRIPTOR::default();
    // SAFETY: The outputs are valid, and the descriptor owns the returned SID.
    let trusted = unsafe {
        GetNamedPipeServerSessionId(handle, &mut actual).is_ok()
            && actual == session
            && GetSecurityInfo(
                handle,
                SE_KERNEL_OBJECT,
                OWNER_SECURITY_INFORMATION,
                Some(&mut owner),
                None,
                None,
                None,
                Some(&mut descriptor),
            )
            .is_ok()
            && IsWellKnownSid(owner, WinLocalSystemSid).as_bool()
    };
    if !descriptor.0.is_null() {
        // SAFETY: GetSecurityInfo returned a LocalAlloc descriptor.
        unsafe {
            let _ = LocalFree(Some(HLOCAL(descriptor.0)));
        }
    }
    if trusted {
        Ok(())
    } else {
        Err(CaptureError::PermissionDenied)
    }
}

pub(super) fn start() {
    static SYSTEM: OnceLock<bool> = OnceLock::new();
    static LISTENER: Mutex<Option<JoinHandle<()>>> = Mutex::new(None);
    if !SYSTEM.get_or_init(is_system) || !in_console() {
        return;
    }
    let Ok(mut listener) = LISTENER.try_lock() else {
        return;
    };
    if listener
        .as_ref()
        .is_some_and(|worker| !worker.is_finished())
    {
        return;
    }
    let Some(session) = current_session() else {
        return;
    };
    let name = pipe_name(session);
    let result = create_pipe(&name, true)
        .map_err(io::Error::other)
        .and_then(|pipe| {
            std::thread::Builder::new()
                .name("virtual-display.console".into())
                .spawn(move || {
                    if let Err(error) = listen(pipe, &name) {
                        tracing::warn!(%error, "virtual display console pipe closed");
                    }
                })
        });
    match result {
        Ok(worker) => *listener = Some(worker),
        Err(error) => tracing::trace!(%error, "virtual display console pipe unavailable"),
    }
}

fn listen(mut pipe: File, name: &[u16]) -> io::Result<()> {
    loop {
        // SAFETY: Every instance belongs to this listener and uses synchronous I/O.
        match unsafe { ConnectNamedPipe(HANDLE(pipe.as_raw_handle()), None) } {
            Ok(()) => {}
            Err(error) if error.code() == HRESULT::from_win32(ERROR_PIPE_CONNECTED.0) => {}
            Err(error) => return Err(io::Error::other(error)),
        }
        let client = std::mem::replace(
            &mut pipe,
            create_pipe(name, false).map_err(io::Error::other)?,
        );
        std::thread::Builder::new()
            .name("virtual-display.lease".into())
            .spawn(move || {
                if let Err(error) = serve(client)
                    && !matches!(
                        error.kind(),
                        io::ErrorKind::BrokenPipe | io::ErrorKind::UnexpectedEof
                    )
                {
                    tracing::debug!(%error, "virtual display console client disconnected");
                }
            })?;
    }
}

fn mode(width: u32, height: u32, hz: u32) -> Mode {
    Mode { width, height, hz }
}

fn placement(value: u32) -> Result<Placement> {
    match value {
        0 => Ok(Placement::Right),
        1 => Ok(Placement::Left),
        2 => Ok(Placement::Top),
        3 => Ok(Placement::Bottom),
        _ => Err(invalid_request()),
    }
}

fn serve(mut file: File) -> io::Result<()> {
    let [version, command, slot, width, height, hz, flags] = read_words::<28, 7>(&mut file)?;
    if version != VERSION || command != CREATE || flags > 7 {
        return send(&mut file, command, Err(invalid_request()));
    }
    let options = Options {
        mode: mode(width, height, hz),
        slot: (slot != 0).then_some(slot),
        placement: placement(flags >> 1).expect("validated placement"),
        primary: flags & 1 != 0,
    };
    let mut display = match LocalDisplay::create(options) {
        Ok(display) => display,
        Err(error) => return send(&mut file, command, Err(error)),
    };
    send(&mut file, command, Ok(None))?;
    loop {
        let [version, command, _, width, height, hz, _] = read_words::<28, 7>(&mut file)?;
        if version != VERSION || !in_console() {
            return send(&mut file, command, Err(CaptureError::Unsupported));
        }
        let result = match command {
            DISPLAY => display.display().map(Some),
            RESIZE => mode(width, height, hz)
                .validate()
                .and_then(|()| display.resize(mode(width, height, hz)))
                .map(|()| None),
            PLACE => placement(width)
                .and_then(|side| display.place(side))
                .map(|()| None),
            SCALE if (25..=1600).contains(&width) => display.set_scale(width).map(|()| None),
            RELEASE => return send(&mut file, command, display.release().map(|()| None)),
            _ => return send(&mut file, command, Err(invalid_request())),
        };
        send(&mut file, command, result)?;
    }
}

fn invalid_request() -> CaptureError {
    CaptureError::InvalidInput("invalid virtual display console request".into())
}

fn read_words<const BYTES: usize, const WORDS: usize>(file: &mut File) -> io::Result<[u32; WORDS]> {
    let mut bytes = [0; BYTES];
    file.read_exact(&mut bytes)?;
    Ok(decode(bytes))
}

fn send(file: &mut File, command: u32, result: Result<Option<DisplayInfo>>) -> io::Result<()> {
    let mut fields = [0; 9];
    let mut names = String::new();
    match result {
        Ok(None) => {}
        Ok(Some(info)) => {
            names = info.id;
            names.push('\0');
            names.push_str(&info.name);
            let scale = info.scale_factor.to_bits();
            fields = [
                0,
                names.len() as u32,
                info.width,
                info.height,
                info.position_pixels.x as u32,
                info.position_pixels.y as u32,
                scale as u32,
                (scale >> 32) as u32,
                u32::from(info.is_primary),
            ];
        }
        Err(error) => {
            fields[0] = match error {
                CaptureError::Unsupported => 1,
                CaptureError::PermissionDenied => 2,
                CaptureError::VirtualDisplayLimit => 3,
                CaptureError::InvalidInput(_) => 4,
                _ => {
                    tracing::warn!(operation = operation(command), %error, "virtual display console operation failed");
                    5
                }
            };
        }
    }
    file.write_all(&encode::<9, 36>(fields))?;
    file.write_all(names.as_bytes())
}

pub(super) struct Client(File);

impl Client {
    pub(super) fn create(session: u32, options: Options) -> Result<Self> {
        if console() != Some(session) {
            return Err(CaptureError::Unsupported);
        }
        let name = pipe_name(session);
        let deadline = Instant::now() + Duration::from_secs(2);
        let file = loop {
            // SAFETY: The name is terminated and the client cannot be impersonated by the server.
            let handle = unsafe {
                CreateFileW(
                    PCWSTR(name.as_ptr()),
                    (FILE_GENERIC_READ | FILE_GENERIC_WRITE | READ_CONTROL).0,
                    FILE_SHARE_MODE(0),
                    None,
                    OPEN_EXISTING,
                    SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION,
                    None,
                )
            };
            match handle {
                Ok(handle) => {
                    // SAFETY: CreateFileW transferred ownership to the client.
                    let file = unsafe { File::from_raw_handle(handle.0) };
                    verify_server(handle, session)?;
                    break file;
                }
                Err(error)
                    if [ERROR_FILE_NOT_FOUND, ERROR_PIPE_BUSY]
                        .into_iter()
                        .any(|code| error.code() == HRESULT::from_win32(code.0))
                        && Instant::now() < deadline =>
                {
                    std::thread::sleep(Duration::from_millis(40));
                }
                Err(error) => {
                    return Err(CaptureError::Platform(format!(
                        "connecting to the virtual display console: {error}"
                    )));
                }
            }
        };
        let mut client = Self(file);
        let Mode { width, height, hz } = options.mode;
        client.request([
            VERSION,
            CREATE,
            options.slot.unwrap_or(0),
            width,
            height,
            hz,
            u32::from(options.primary) | ((options.placement as u32) << 1),
        ])?;
        Ok(client)
    }

    fn request(&mut self, request: [u32; 7]) -> Result<Option<DisplayInfo>> {
        let operation = operation(request[1]);
        let io_error = |error: io::Error| {
            CaptureError::Platform(format!(
                "virtual display console pipe ({operation}): {error}"
            ))
        };
        self.0
            .write_all(&encode::<7, 28>(request))
            .map_err(io_error)?;
        let [status, length, width, height, x, y, low, high, primary] =
            read_words::<36, 9>(&mut self.0).map_err(io_error)?;
        match status {
            0 => {}
            1 => return Err(CaptureError::Unsupported),
            2 => return Err(CaptureError::PermissionDenied),
            3 => return Err(CaptureError::VirtualDisplayLimit),
            4 => return Err(invalid_request()),
            _ => {
                return Err(CaptureError::Platform(format!(
                    "virtual display console operation failed ({operation})"
                )));
            }
        }
        if length == 0 {
            return Ok(None);
        }
        if length as usize > MAX_ID_BYTES {
            return Err(invalid_request());
        }
        let mut names = vec![0; length as usize];
        self.0.read_exact(&mut names).map_err(io_error)?;
        let scale = f64::from_bits(u64::from(low) | (u64::from(high) << 32));
        let names = std::str::from_utf8(&names).map_err(|_| invalid_request())?;
        let (id, name) = names.split_once('\0').ok_or_else(invalid_request)?;
        if !scale.is_finite() || scale <= 0.0 || id.is_empty() {
            return Err(invalid_request());
        }
        let position_pixels = Point {
            x: x as i32,
            y: y as i32,
        };
        Ok(Some(DisplayInfo {
            id: id.into(),
            name: name.into(),
            width,
            height,
            scale_factor: scale,
            position_points: LogicalPoint {
                x: f64::from(position_pixels.x) / scale,
                y: f64::from(position_pixels.y) / scale,
            },
            position_pixels,
            is_primary: primary == 1,
            is_virtual: true,
        }))
    }

    pub(super) fn display(&mut self) -> Result<DisplayInfo> {
        self.request([VERSION, DISPLAY, 0, 0, 0, 0, 0])?
            .ok_or_else(invalid_request)
    }

    pub(super) fn resize(&mut self, Mode { width, height, hz }: Mode) -> Result<()> {
        self.request([VERSION, RESIZE, 0, width, height, hz, 0])
            .map(|_| ())
    }

    pub(super) fn place(&mut self, placement: Placement) -> Result<()> {
        self.request([VERSION, PLACE, 0, placement as u32, 0, 0, 0])
            .map(|_| ())
    }

    pub(super) fn set_scale(&mut self, percent: u32) -> Result<()> {
        self.request([VERSION, SCALE, 0, percent, 0, 0, 0])
            .map(|_| ())
    }

    pub(super) fn release(mut self) -> Result<()> {
        self.request([VERSION, RELEASE, 0, 0, 0, 0, 0]).map(|_| ())
    }
}
