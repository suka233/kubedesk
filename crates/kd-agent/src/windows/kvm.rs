use std::{cell::RefCell, collections::VecDeque, sync::Arc};

use kd_core::{
    internal::{
        kd_input::{self as input, capture},
        kd_proto::v1::{KvmScreen, SessionMessage, session_message::Payload},
        kd_session::runtime::ClipboardFactory,
    },
    kvm::{Desktop, Error},
};
use prost::Message;
use tokio::sync::mpsc;

use super::{broker::Broker, user::Resources};
use crate::{
    desktop_rpc::{self, Call},
    protocol::{
        Command, Input, KVM_SLOT, KvmCapture, KvmEvent, KvmRelease, Packet, Request, Response,
    },
};

type Result<T> = std::result::Result<T, Error>;

pub(super) struct ServiceDesktop {
    broker: Arc<Broker>,
    user: Arc<Resources>,
    pipe: Option<((u32, u64), mpsc::Sender<Call>)>,
    displays: Vec<input::DisplayGeometry>,
    capturing: bool,
    events: RefCell<VecDeque<KvmEvent>>,
}

impl ServiceDesktop {
    pub(super) fn new(broker: Arc<Broker>, user: Arc<Resources>) -> Self {
        Self {
            broker,
            user,
            pipe: None,
            displays: Vec::new(),
            capturing: false,
            events: Default::default(),
        }
    }

    fn request(input: &mpsc::Sender<Call>, command: Command, blob: Vec<u8>) -> Result<Response> {
        let response = desktop_rpc::call_kvm(
            input,
            Packet {
                message: Request {
                    slot: KVM_SLOT,
                    command,
                },
                blob,
            },
        )
        .map_err(|error| {
            tracing::debug!(%error, "input sharing helper request failed");
            Error::DesktopUnavailable
        })?;
        match response.message {
            Response::Error(error) => {
                tracing::debug!(%error, "input sharing desktop operation failed");
                Err(Error::DesktopUnavailable)
            }
            response => Ok(response),
        }
    }

    fn call(&self, command: Command) -> Result<Response> {
        let (_, input) = self.pipe.as_ref().ok_or(Error::DesktopUnavailable)?;
        Self::request(input, command, Vec::new())
    }

    fn unit(&self, command: Command) -> Result<()> {
        match self.call(command)? {
            Response::Ok => Ok(()),
            _ => Err(Error::DesktopUnavailable),
        }
    }
}

impl Desktop for ServiceDesktop {
    fn clipboard_enabled(&self) -> bool {
        self.pipe.is_some()
    }

    fn clipboard_factory(&self) -> Option<ClipboardFactory> {
        self.pipe
            .as_ref()
            .map(|(login, _)| self.user.kvm_clipboard(*login))
    }

    fn status(&self) -> capture::Status {
        let ready = if self.pipe.is_none() {
            self.broker.kvm_input()
        } else {
            None
        };
        let status = self.pipe.as_ref().or(ready.as_ref()).and_then(|(_, pipe)| {
            Self::request(pipe, Command::Kvm(KvmCapture::Status), Vec::new()).ok()
        });
        match status {
            Some(Response::KvmStatus {
                locked,
                secure_input,
            }) => capture::Status {
                supported: true,
                permission: capture::Permission::NotApplicable,
                secure_input,
                locked,
            },
            _ => capture::Status {
                supported: false,
                permission: capture::Permission::NotApplicable,
                secure_input: false,
                locked: true,
            },
        }
    }

    fn cursor(&self) -> Option<capture::Cursor> {
        let Response::KvmCursor(Some(sample)) = self.call(Command::Cursor).ok()? else {
            return None;
        };
        let [x, y] = sample.point;
        Some(capture::Cursor {
            point: capture::Point { x, y },
            modifiers: sample.modifiers,
            switch_slot: sample.switch_slot,
            dragging: sample.dragging,
        })
    }

    fn refresh_displays(&mut self) -> bool {
        let pipe = self.broker.kvm_input();
        let changed_pipe = match (&self.pipe, &pipe) {
            (Some((_, previous)), Some((_, next))) => !previous.same_channel(next),
            (None, None) => false,
            _ => true,
        };
        if changed_pipe {
            self.stop(None);
            self.pipe = pipe;
        }
        let displays = match self.call(Command::Displays) {
            Ok(Response::KvmDisplays(displays)) => displays.into_iter().map(Into::into).collect(),
            _ if changed_pipe => Vec::new(),
            _ => return false,
        };
        let changed = changed_pipe || displays != self.displays;
        self.displays = displays;
        changed
    }

    fn displays(&self) -> &[input::DisplayGeometry] {
        &self.displays
    }

    fn start(&mut self, hotkey: &str) -> Result<()> {
        match self.call(Command::Kvm(KvmCapture::Start {
            hotkey: hotkey.into(),
        }))? {
            Response::Ok => {
                self.capturing = true;
                Ok(())
            }
            Response::KvmCaptureFailed { locked: false } => Err(Error::Rejected),
            _ => Err(Error::DesktopUnavailable),
        }
    }

    fn stop(&mut self, point: Option<capture::Point>) {
        self.events.get_mut().clear();
        if std::mem::take(&mut self.capturing) {
            let _ = self.unit(Command::Kvm(KvmCapture::Stop {
                restore: point.map(|point| [point.x, point.y]),
            }));
        }
    }

    fn renew(&self) {
        let mut events = self.events.borrow_mut();
        match self.call(Command::Kvm(KvmCapture::Renew)) {
            Ok(Response::KvmEvents(batch)) => *events = batch.into(),
            _ => {
                events.clear();
                events.push_back(KvmEvent::Released(KvmRelease::CaptureLost));
            }
        }
    }

    fn event(&self) -> Option<capture::Event> {
        Some(match self.events.borrow_mut().pop_front()? {
            KvmEvent::Motion { dx, dy } => capture::Event::Motion { dx, dy },
            KvmEvent::Button { button, down } => capture::Event::Button {
                button: match button {
                    0 => input::MouseButton::Left,
                    1 => input::MouseButton::Middle,
                    2 => input::MouseButton::Right,
                    3 => input::MouseButton::Back,
                    4 => input::MouseButton::Forward,
                    _ => return Some(capture::Event::Released(capture::Release::CaptureLost)),
                },
                down,
            },
            KvmEvent::Wheel { dx, dy, pixels } => capture::Event::Wheel {
                dx,
                dy,
                unit: if pixels {
                    input::ScrollUnit::Pixel
                } else {
                    input::ScrollUnit::Line
                },
            },
            KvmEvent::Key {
                hid,
                down,
                modifiers,
                scan_code,
                virtual_key,
                character,
            } => capture::Event::Key {
                usage: input::HidUsage(hid),
                down,
                modifiers,
                scan_code,
                virtual_key,
                character,
            },
            KvmEvent::Switch(slot) => capture::Event::Switch(slot),
            KvmEvent::Released(reason) => capture::Event::Released(match reason {
                KvmRelease::Hotkey => capture::Release::Hotkey,
                KvmRelease::Desktop => capture::Release::Desktop,
                KvmRelease::CaptureLost => capture::Release::CaptureLost,
            }),
        })
    }

    fn place(&mut self, screen: &KvmScreen, point: capture::Point) -> Result<()> {
        self.unit(Command::Input(Input::Move {
            display: screen.display_id,
            x: point.x - screen.x,
            y: point.y - screen.y,
        }))
    }

    fn inject(&mut self, payload: Payload) -> Result<()> {
        let (_, input) = self.pipe.as_ref().ok_or(Error::DesktopUnavailable)?;
        match Self::request(
            input,
            Command::Kvm(KvmCapture::Inject),
            SessionMessage {
                payload: Some(payload),
            }
            .encode_to_vec(),
        )? {
            Response::Ok => Ok(()),
            _ => Err(Error::DesktopUnavailable),
        }
    }

    fn release(&mut self) -> Result<()> {
        if self.pipe.as_ref().is_none_or(|(_, pipe)| pipe.is_closed()) {
            return Ok(());
        }
        self.unit(Command::Input(Input::Release))
    }
}

impl Drop for ServiceDesktop {
    fn drop(&mut self) {
        self.stop(None);
        let _ = self.release();
    }
}
