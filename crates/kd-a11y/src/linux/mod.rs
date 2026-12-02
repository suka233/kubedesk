use crate::*;
use x11rb::{
    connection::Connection,
    protocol::xproto::{Atom, AtomEnum, ConnectionExt, MapState, Window},
    rust_connection::RustConnection,
};

mod input;
mod tree;
pub(crate) use input::watch_input;
pub(crate) use tree::Backend;

pub(crate) fn permissions() -> Permissions {
    Permissions {
        accessibility: PermissionStatus::NotRequired,
        input_monitoring: PermissionStatus::NotRequired,
        screen_recording: PermissionStatus::NotRequired,
    }
}

pub(super) fn connect() -> Result<(RustConnection, Window)> {
    let (connection, screen) = x11rb::connect(None).map_err(|error| {
        Error::Unavailable(format!(
            "X11 display (native Wayland is unsupported): {error}"
        ))
    })?;
    let root = connection.setup().roots[screen].root;
    Ok((connection, root))
}

fn atom(connection: &RustConnection, name: &[u8]) -> Result<Atom> {
    Ok(connection
        .intern_atom(false, name)
        .map_err(platform_error)?
        .reply()
        .map_err(platform_error)?
        .atom)
}

fn property(
    connection: &RustConnection,
    window: Window,
    name: Atom,
    kind: Atom,
) -> Result<Vec<u32>> {
    let value = connection
        .get_property(false, window, name, kind, 0, 16_384)
        .map_err(platform_error)?
        .reply()
        .map_err(platform_error)?;
    Ok(value.value32().map_or_else(Vec::new, Iterator::collect))
}

fn text_property(connection: &RustConnection, window: Window, name: Atom) -> String {
    connection
        .get_property(false, window, name, AtomEnum::ANY, 0, 16_384)
        .ok()
        .and_then(|cookie| cookie.reply().ok())
        .map(|reply| {
            String::from_utf8_lossy(&reply.value)
                .trim_end_matches('\0')
                .to_owned()
        })
        .unwrap_or_default()
}

pub(crate) fn list_windows() -> Result<Vec<WindowInfo>> {
    let (connection, root) = connect()?;
    let list = atom(&connection, b"_NET_CLIENT_LIST")?;
    let stacking = atom(&connection, b"_NET_CLIENT_LIST_STACKING")?;
    let active = atom(&connection, b"_NET_ACTIVE_WINDOW")?;
    let name = atom(&connection, b"_NET_WM_NAME")?;
    let pid_property = atom(&connection, b"_NET_WM_PID")?;
    let state = atom(&connection, b"_NET_WM_STATE")?;
    let hidden = atom(&connection, b"_NET_WM_STATE_HIDDEN")?;
    let wm_state = atom(&connection, b"WM_STATE")?;
    let frame = atom(&connection, b"_NET_FRAME_EXTENTS")?;
    let mut clients = property(&connection, root, stacking, AtomEnum::WINDOW.into())?;
    if clients.is_empty() {
        clients = property(&connection, root, list, AtomEnum::WINDOW.into())?;
    }
    if clients.is_empty() {
        // Empty is valid with a running EWMH manager; an unmanaged X server has
        // no trustworthy application list and should be reported as unavailable.
        let manager = atom(&connection, b"_NET_SUPPORTING_WM_CHECK")?;
        if property(&connection, root, manager, AtomEnum::WINDOW.into())?.is_empty() {
            return Err(Error::Unavailable(
                "X11 window manager does not publish an EWMH client list".into(),
            ));
        }
    }
    clients.reverse();
    let active = property(&connection, root, active, AtomEnum::WINDOW.into())?
        .first()
        .copied();
    let mut output = Vec::new();
    for window in clients {
        let info = (|| -> Result<Option<WindowInfo>> {
            let attributes = connection
                .get_window_attributes(window)
                .map_err(platform_error)?
                .reply()
                .map_err(platform_error)?;
            let minimized = property(&connection, window, state, AtomEnum::ATOM.into())?
                .contains(&hidden)
                || property(&connection, window, wm_state, wm_state)?.first() == Some(&3);
            if attributes.map_state != MapState::VIEWABLE && !minimized {
                return Ok(None);
            }
            let geometry = connection
                .get_geometry(window)
                .map_err(platform_error)?
                .reply()
                .map_err(platform_error)?;
            let position = connection
                .translate_coordinates(window, root, 0, 0)
                .map_err(platform_error)?
                .reply()
                .map_err(platform_error)?;
            let extents = property(&connection, window, frame, AtomEnum::CARDINAL.into())?;
            let (left, right, top, bottom) = if extents.len() == 4 {
                (extents[0], extents[1], extents[2], extents[3])
            } else {
                (0, 0, 0, 0)
            };
            let pid = property(&connection, window, pid_property, AtomEnum::CARDINAL.into())?
                .first()
                .copied()
                .unwrap_or(0);
            let class = text_property(&connection, window, AtomEnum::WM_CLASS.into());
            let process_name = std::fs::read_to_string(format!("/proc/{pid}/comm"))
                .map(|name| name.trim().to_owned())
                .unwrap_or_else(|_| class.split('\0').next_back().unwrap_or_default().to_owned());
            let title = text_property(&connection, window, name);
            let title = if title.is_empty() {
                text_property(&connection, window, AtomEnum::WM_NAME.into())
            } else {
                title
            };
            Ok(Some(WindowInfo {
                id: WindowId(window.into()),
                title,
                process_name,
                pid,
                bounds: PixelBounds {
                    rect: Rect {
                        x: (i64::from(position.dst_x) - i64::from(left))
                            .clamp(i32::MIN.into(), i32::MAX.into())
                            as i32,
                        y: (i64::from(position.dst_y) - i64::from(top))
                            .clamp(i32::MIN.into(), i32::MAX.into())
                            as i32,
                        width: u32::from(geometry.width)
                            .saturating_add(left)
                            .saturating_add(right),
                        height: u32::from(geometry.height)
                            .saturating_add(top)
                            .saturating_add(bottom),
                    },
                    display_id: None,
                },
                is_foreground: active == Some(window),
                is_minimized: Some(minimized),
            }))
        })();
        match info {
            Ok(Some(window)) => output.push(window),
            Ok(None) => {}
            Err(error) => tracing::debug!(%error, "window disappeared during enumeration"),
        }
    }
    Ok(output)
}
