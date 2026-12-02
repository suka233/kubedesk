use crate::{
    input::{Origin, Recorder},
    *,
};
use std::{
    collections::HashMap,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc,
    },
    thread,
    time::Duration,
};
use x11rb::{
    connection::Connection,
    protocol::{
        Event,
        xinput::{ConnectionExt, Device, DeviceType, EventMask, XIEventMask},
    },
    rust_connection::RustConnection,
};

fn device_origin(name: &[u8], kind: DeviceType) -> Origin {
    let name = String::from_utf8_lossy(name).to_ascii_lowercase();
    if name.contains("xtest") {
        Origin::Injected
    } else if matches!(
        kind,
        DeviceType::SLAVE_POINTER | DeviceType::SLAVE_KEYBOARD | DeviceType::FLOATING_SLAVE
    ) {
        Origin::Hardware
    } else {
        Origin::Unknown
    }
}

fn devices(connection: &RustConnection) -> Result<HashMap<u16, Origin>> {
    let devices = connection
        .xinput_xi_query_device(Device::ALL)
        .map_err(platform_error)?
        .reply()
        .map_err(platform_error)?;
    Ok(devices
        .infos
        .into_iter()
        .map(|device| (device.deviceid, device_origin(&device.name, device.type_)))
        .collect())
}

pub(crate) fn watch_input(
    recorder: Recorder,
    stop: Arc<AtomicBool>,
    ready: mpsc::SyncSender<Result<InputMode>>,
) {
    let setup = (|| -> Result<_> {
        let (connection, root) = super::connect()?;
        connection
            .xinput_xi_query_version(2, 0)
            .map_err(platform_error)?
            .reply()
            .map_err(|error| Error::Unavailable(format!("XInput2: {error}")))?;
        let devices = devices(&connection)?;
        // Select raw events on master devices only to avoid duplicate delivery;
        // sourceid still identifies the actual slave or XTest device.
        connection
            .xinput_xi_select_events(
                root,
                &[
                    EventMask {
                        deviceid: Device::ALL_MASTER.into(),
                        mask: vec![
                            XIEventMask::RAW_KEY_PRESS
                                | XIEventMask::RAW_KEY_RELEASE
                                | XIEventMask::RAW_BUTTON_PRESS
                                | XIEventMask::RAW_BUTTON_RELEASE
                                | XIEventMask::RAW_MOTION,
                        ],
                    },
                    EventMask {
                        deviceid: Device::ALL.into(),
                        mask: vec![XIEventMask::HIERARCHY | XIEventMask::DEVICE_CHANGED],
                    },
                ],
            )
            .map_err(platform_error)?
            .check()
            .map_err(platform_error)?;
        connection.flush().map_err(platform_error)?;
        Ok((connection, devices))
    })();
    let (connection, mut sources) = match setup {
        Ok(setup) => setup,
        Err(error) => {
            let _ = ready.send(Err(error));
            return;
        }
    };
    if ready.send(Ok(InputMode::NativeEvents)).is_err() {
        return;
    }
    while !stop.load(Ordering::Acquire) {
        let event = match connection.poll_for_event() {
            Ok(Some(event)) => event,
            Ok(None) => {
                thread::park_timeout(Duration::from_millis(5));
                continue;
            }
            Err(error) => {
                recorder.fail(platform_error(error));
                return;
            }
        };
        let event = match event {
            Event::XinputRawKeyPress(event) | Event::XinputRawKeyRelease(event) => {
                Some((event.sourceid, InputKind::Keyboard))
            }
            Event::XinputRawButtonPress(event) | Event::XinputRawButtonRelease(event) => Some((
                event.sourceid,
                if (4..=7).contains(&event.detail) {
                    InputKind::Scroll
                } else {
                    InputKind::Button
                },
            )),
            Event::XinputRawMotion(event) => Some((event.sourceid, InputKind::Motion)),
            Event::XinputHierarchy(_) | Event::XinputDeviceChanged(_) => {
                match devices(&connection) {
                    Ok(devices) => sources = devices,
                    Err(error) => {
                        recorder.fail(error);
                        return;
                    }
                }
                None
            }
            _ => None,
        };
        if let Some((device, kind)) = event {
            recorder.record(
                sources.get(&device).copied().unwrap_or(Origin::Unknown),
                kind,
            );
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn xtest_devices_and_master_duplicates_do_not_count_as_hardware() {
        assert!(matches!(
            device_origin(b"Virtual core XTEST pointer", DeviceType::SLAVE_POINTER),
            Origin::Injected
        ));
        assert!(matches!(
            device_origin(b"Virtual core XTEST keyboard", DeviceType::SLAVE_KEYBOARD),
            Origin::Injected
        ));
        assert!(matches!(
            device_origin(b"USB keyboard", DeviceType::SLAVE_KEYBOARD),
            Origin::Hardware
        ));
        assert!(matches!(
            device_origin(b"Virtual core pointer", DeviceType::MASTER_POINTER),
            Origin::Unknown
        ));
    }
}
