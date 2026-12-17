use std::sync::Arc;

use kd_proto::v1::{
    ChannelKind, Feature, Hello, Permission, SecondScreenMessage, SecondScreenSetup,
    SecondScreenStatus, session_message::Payload,
};
use tokio::sync::{Mutex, mpsc, watch};

use super::{MessageSender, SessionEnd, message};
use crate::{Error, Result};

/// Only these grants can be carried by a dedicated display session.
pub const SECOND_SCREEN_PERMISSIONS: [Permission; 2] = [Permission::View, Permission::Input];

/// Restricts media negotiation to a single display's video, cursor and input.
pub fn second_screen_media(hello: &mut Hello) {
    if let Some(capabilities) = &mut hello.capabilities {
        capabilities.channels.retain(|&channel| {
            matches!(
                ChannelKind::try_from(channel),
                Ok(ChannelKind::Control
                    | ChannelKind::Video
                    | ChannelKind::Cursor
                    | ChannelKind::Input)
            )
        });
        capabilities.features.retain(|&feature| {
            matches!(
                Feature::try_from(feature),
                Ok(Feature::TextInput | Feature::VideoCodecSwitch)
            )
        });
    }
    hello.second_screen_companion = false;
    hello.relative_mouse = false;
    hello.game_mode |= hello.mobile_display_latency
        && matches!(
            hello.platform(),
            kd_proto::v1::Platform::Android | kd_proto::v1::Platform::Ios
        );
    hello.video_timing |= hello.game_mode;
    hello.request_voice = false;
}

/// Checks the setup envelope before it is used to allocate a desktop resource.
pub(super) fn validate_setup(setup: &SecondScreenSetup, cast: bool) -> Result<()> {
    if kd_proto::v1::SecondScreenSide::try_from(setup.side).is_err()
        || (cast && (setup.screen.is_some() || !matches!(setup.parent_token.len(), 0 | 32)))
        || (!cast && !setup.parent_token.is_empty())
    {
        return Err(Error::SecondScreen(SecondScreenStatus::Unsupported));
    }
    if !cast {
        super::validate_cast_screen(
            setup
                .screen
                .as_ref()
                .ok_or(Error::SecondScreen(SecondScreenStatus::Unsupported))?,
        )
        .map_err(|_| Error::SecondScreen(SecondScreenStatus::Unsupported))?;
    }
    Ok(())
}

/// Second-screen signalling on the authenticated, ordered Control stream.
#[derive(Clone)]
pub struct SecondScreenChannel {
    pub(super) send: MessageSender,
    pub(super) receive: Arc<Mutex<mpsc::Receiver<SecondScreenMessage>>>,
    pub(super) end: watch::Receiver<SessionEnd>,
    pub(super) grants: watch::Receiver<Vec<Permission>>,
}

impl SecondScreenChannel {
    /// Queues a message for the authenticated peer, including across path recovery.
    pub async fn send(&self, value: SecondScreenMessage) -> Result<()> {
        self.send.send(message(Payload::SecondScreen(value))).await
    }

    /// Receives the next message or returns once the logical session ends.
    pub async fn recv(&self) -> Result<SecondScreenMessage> {
        let mut receive = self.receive.lock().await;
        let mut end = self.end.clone();
        tokio::select! {
            biased;
            value = receive.recv() => value.ok_or(Error::Closed),
            _ = end.wait_for(|state| *state != SessionEnd::Open) => Err(Error::Closed),
        }
    }

    /// Watches logical session closure, independent of transport replacement.
    pub fn ended(&self) -> watch::Receiver<SessionEnd> {
        self.end.clone()
    }

    /// Watches the active grants of the authenticated session.
    pub fn permissions(&self) -> watch::Receiver<Vec<Permission>> {
        self.grants.clone()
    }
}
