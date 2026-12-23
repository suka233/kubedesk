use kd_proto::{
    NegotiatedCapabilities, negotiate_capabilities,
    v1::{ChannelKind, Feature, Hello, Permission},
};

use crate::{Error, Result, Role};

/// Validates an untrusted complete permission set without using enum defaults.
pub fn permissions(values: &[i32]) -> Result<Vec<Permission>> {
    if values.len() > 32 {
        return Err(Error::Protocol("too many permissions"));
    }
    let mut result = Vec::new();
    for value in values {
        let permission = Permission::try_from(*value)
            .ok()
            .filter(|value| *value != Permission::Unspecified)
            .ok_or(Error::Protocol("unknown permission"))?;
        if !result.contains(&permission) {
            result.push(permission);
        }
    }
    Ok(result)
}

#[cfg(feature = "runtime")]
pub(crate) fn requested_permissions(
    hello: &Hello,
    negotiated: &NegotiatedCapabilities,
) -> Result<(Vec<Permission>, Vec<i32>)> {
    let mut requested = permissions(&hello.requested_permissions)?;
    let voice = hello.request_voice || requested.contains(&Permission::Voice);
    let annotation = hello.annotation_requested
        || requested.contains(&Permission::Annotation)
        || requested.contains(&Permission::Input);
    // Camera consent belongs to an individual camera stream, never to the
    // initial authentication result (even if the peer requests it here).
    requested.retain(|value| {
        !matches!(
            value,
            Permission::Voice | Permission::Annotation | Permission::Camera
        )
    });
    if voice
        && negotiated.channels.contains(&ChannelKind::Voice)
        && (negotiated.features.contains(&Feature::Voice)
            || negotiated.features.contains(&Feature::GroupVoice)
                && negotiated.features.contains(&Feature::Collaboration)
                && negotiated.channels.contains(&ChannelKind::Presence))
    {
        requested.push(Permission::Voice);
    }
    if annotation && annotation_negotiated(negotiated) {
        requested.push(Permission::Annotation);
    }
    let raw = requested
        .iter()
        .map(|permission| *permission as i32)
        .collect();
    Ok((requested, raw))
}

#[cfg(feature = "runtime")]
pub(crate) fn annotation_negotiated(caps: &NegotiatedCapabilities) -> bool {
    caps.channels.contains(&ChannelKind::Annotation) && caps.features.contains(&Feature::Annotation)
}

/// Checks a Hello before capability negotiation or authentication.
pub fn validate_hello(hello: &Hello) -> Result<()> {
    if hello.protocol_version != kd_proto::PROTOCOL_VERSION {
        return Err(Error::Protocol("unsupported protocol version"));
    }
    let caps = hello
        .capabilities
        .as_ref()
        .ok_or(Error::Protocol("missing capabilities"))?;
    if hello.product_version.len() > 128
        || hello.participant_name.len() > 128
        || hello.participant_name.chars().any(char::is_control)
        || caps.codecs.len() > 32
        || caps.channels.len() > 32
        // Older peers enforce this limit. Advertise new features in dedicated
        // Hello fields, as with match_window_takeover.
        || caps.features.len() > 32
        || !caps.channels.contains(&0)
    {
        return Err(Error::Protocol("invalid capabilities"));
    }
    permissions(&hello.requested_permissions)?;
    Ok(())
}

/// Chooses the host encoder/viewer decoder intersection in viewer preference order.
pub fn negotiate_hello(role: Role, local: &Hello, peer: &Hello) -> Result<NegotiatedCapabilities> {
    validate_hello(local)?;
    validate_hello(peer)?;
    let (controller, device) = match role {
        Role::Controller => (local, peer),
        Role::Device => (peer, local),
    };
    let mut negotiated = negotiate_capabilities(
        controller.capabilities.as_ref().expect("validated Hello"),
        device.capabilities.as_ref().expect("validated Hello"),
    );
    let video = negotiated.codec.is_some() && negotiated.channels.contains(&ChannelKind::Video);
    negotiated.video_timing = controller.video_timing && device.video_timing && video;
    negotiated.video_decode_feedback =
        controller.video_decode_feedback && device.video_decode_feedback && video;
    negotiated.video_pause = controller.video_pause && device.video_pause && video;
    negotiated.game_mode = controller.game_mode && device.game_mode && video;
    negotiated.relative_mouse = controller.relative_mouse
        && device.relative_mouse
        && negotiated.channels.contains(&ChannelKind::Input);
    negotiated.second_screen_pen = controller.second_screen
        && device.second_screen
        && controller.second_screen_pen
        && device.second_screen_pen
        && negotiated.channels.contains(&ChannelKind::Input);
    negotiated.app_view_single_display = controller.app_view_single_display
        && device.app_view_single_display
        && negotiated.channels.contains(&ChannelKind::Video)
        && negotiated.channels.contains(&ChannelKind::Input);
    if negotiated.app_view_single_display {
        negotiated.features.push(Feature::AppView);
        negotiated.app_view_window_choice = true;
        negotiated.app_view_quit = true;
    } else if controller.app_view
        && device.app_view
        && negotiated.channels.contains(&ChannelKind::Video)
    {
        negotiated.features.push(Feature::AppView);
        negotiated.app_view_multi = controller.app_view_multi
            && device.app_view_multi
            && negotiated.features.contains(&Feature::MultiDisplay)
            && negotiated.channels.contains(&ChannelKind::Input);
        negotiated.app_view_windows = controller.app_view_windows
            && device.app_view_windows
            && negotiated.features.contains(&Feature::MultiDisplay)
            && negotiated.channels.contains(&ChannelKind::Input);
        negotiated.app_view_notifications =
            controller.app_view_notifications && device.app_view_notifications;
        negotiated.app_view_input_details = controller.app_view_input_details
            && device.app_view_input_details
            && negotiated.channels.contains(&ChannelKind::Input);
        negotiated.app_view_window_visibility = negotiated.app_view_windows
            && controller.app_view_window_visibility
            && device.app_view_window_visibility;
        negotiated.app_view_window_presence = negotiated.app_view_window_visibility
            && controller.app_view_window_presence
            && device.app_view_window_presence;
        negotiated.app_view_quit =
            negotiated.app_view_windows && controller.app_view_quit && device.app_view_quit;
        negotiated.app_view_window_subscription = negotiated.app_view_windows
            && controller.app_view_window_subscription
            && device.app_view_window_subscription;
        negotiated.app_view_window_choice = negotiated.app_view_windows
            && controller.app_view_window_choice
            && device.app_view_window_choice;
        negotiated.app_view_stage = video
            && negotiated.app_view_windows
            && negotiated.app_view_window_subscription
            && controller.app_view_stage
            && device.app_view_stage;
    }
    Ok(negotiated)
}

#[cfg(test)]
mod tests {
    use super::*;
    use kd_proto::v1::Capabilities;
    use prost::Message;

    #[test]
    fn game_mode_and_relative_mouse_require_both_peers_and_their_channels() {
        let old = Hello {
            protocol_version: kd_proto::PROTOCOL_VERSION,
            capabilities: Some(Capabilities {
                channels: vec![0, ChannelKind::Video as i32, ChannelKind::Input as i32],
                codecs: vec![kd_proto::v1::Codec::H264 as i32],
                features: vec![Feature::TextInput as i32; 32],
            }),
            ..Default::default()
        };
        let new = Hello {
            game_mode: true,
            relative_mouse: true,
            ..old.clone()
        };
        for (viewer, host, expected) in
            [(&old, &new, false), (&new, &old, false), (&new, &new, true)]
        {
            let caps = negotiate_hello(Role::Controller, viewer, host).unwrap();
            assert_eq!(caps, negotiate_hello(Role::Device, host, viewer).unwrap());
            assert_eq!((caps.game_mode, caps.relative_mouse), (expected, expected));
        }
        let mut host = new.clone();
        let caps = host.capabilities.as_mut().unwrap();
        caps.channels
            .retain(|&channel| channel != ChannelKind::Input as i32);
        caps.codecs.clear();
        let caps = negotiate_hello(Role::Controller, &new, &host).unwrap();
        assert!(!caps.game_mode && !caps.relative_mouse);
    }

    #[test]
    fn video_timing_and_decode_feedback_require_a_shared_video_channel_and_codec() {
        let legacy = Hello {
            protocol_version: kd_proto::PROTOCOL_VERSION,
            capabilities: Some(Capabilities {
                channels: vec![ChannelKind::Control as i32, ChannelKind::Video as i32],
                codecs: vec![kd_proto::v1::Codec::H264 as i32],
                // Keep within the limit enforced by an older peer.
                features: vec![Feature::TextInput as i32; 32],
            }),
            ..Default::default()
        };
        let old = Hello::decode(legacy.encode_to_vec().as_slice()).unwrap();
        let new = Hello {
            video_timing: true,
            video_decode_feedback: true,
            video_pause: true,
            ..legacy
        };
        for (controller, device, expected) in
            [(&old, &new, false), (&new, &old, false), (&new, &new, true)]
        {
            let viewer = negotiate_hello(Role::Controller, controller, device).unwrap();
            assert_eq!(
                viewer,
                negotiate_hello(Role::Device, device, controller).unwrap()
            );
            assert_eq!(viewer.video_timing, expected);
            assert_eq!(viewer.video_decode_feedback, expected);
            assert_eq!(viewer.video_pause, expected);
            assert_eq!(viewer.codec, Some(kd_proto::v1::Codec::H264));
        }
        for remove_channel in [false, true] {
            let mut controller = new.clone();
            let caps = controller.capabilities.as_mut().unwrap();
            if remove_channel {
                caps.channels
                    .retain(|&channel| channel == ChannelKind::Control as i32);
            } else {
                caps.codecs.clear();
            }
            let negotiated = negotiate_hello(Role::Controller, &controller, &new).unwrap();
            assert!(!negotiated.video_timing && !negotiated.video_decode_feedback);
            assert!(!negotiated.video_pause);
        }
    }

    #[test]
    fn application_notifications_require_both_hello_flags_and_app_view() {
        let legacy = Hello {
            protocol_version: kd_proto::PROTOCOL_VERSION,
            capabilities: Some(Capabilities {
                channels: vec![ChannelKind::Control as i32, ChannelKind::Video as i32],
                ..Default::default()
            }),
            app_view: true,
            ..Default::default()
        };
        let legacy = Hello::decode(legacy.encode_to_vec().as_slice()).unwrap();
        let updated = Hello {
            app_view_notifications: true,
            ..legacy.clone()
        };
        for (controller, device) in [
            (&legacy, &updated),
            (&updated, &legacy),
            (&updated, &updated),
        ] {
            let caps = negotiate_hello(Role::Controller, controller, device).unwrap();
            assert_eq!(
                caps,
                negotiate_hello(Role::Device, device, controller).unwrap()
            );
            assert_eq!(caps.features, [Feature::AppView]);
            assert_eq!(
                caps.app_view_notifications,
                controller.app_view_notifications && device.app_view_notifications
            );
        }

        let mut desktop_only = updated.clone();
        desktop_only.app_view = false;
        assert!(
            !negotiate_hello(Role::Device, &updated, &desktop_only)
                .unwrap()
                .app_view_notifications
        );
    }

    #[test]
    fn application_input_details_keep_clipboard_in_both_window_modes() {
        let base = Hello {
            protocol_version: kd_proto::PROTOCOL_VERSION,
            capabilities: Some(Capabilities {
                channels: [
                    ChannelKind::Control,
                    ChannelKind::Video,
                    ChannelKind::Clipboard,
                    ChannelKind::Input,
                ]
                .map(|kind| kind as i32)
                .to_vec(),
                features: vec![Feature::PngClipboard as i32, Feature::MultiDisplay as i32],
                ..Default::default()
            }),
            app_view: true,
            app_view_input_details: true,
            ..Default::default()
        };
        for seamless in [false, true] {
            let controller = Hello {
                app_view_windows: seamless,
                ..base.clone()
            };
            let mut host = controller.clone();
            let caps = negotiate_hello(Role::Controller, &controller, &host).unwrap();
            assert!(caps.app_view_input_details);
            assert_eq!(caps.app_view_windows, seamless);
            assert!(caps.channels.contains(&ChannelKind::Clipboard));
            assert_eq!(
                caps.features,
                [
                    Feature::PngClipboard,
                    Feature::MultiDisplay,
                    Feature::AppView
                ]
            );
            host.app_view_input_details = false;
            let legacy = negotiate_hello(Role::Controller, &controller, &host).unwrap();
            assert!(!legacy.app_view_input_details);
            assert_eq!(legacy.features, caps.features);
            assert_eq!(legacy.channels, caps.channels);
        }
    }

    #[test]
    fn a_single_display_controller_opens_applications_only_with_its_own_flag() {
        let controller = Hello {
            protocol_version: kd_proto::PROTOCOL_VERSION,
            capabilities: Some(Capabilities {
                channels: [ChannelKind::Control, ChannelKind::Video, ChannelKind::Input]
                    .map(|kind| kind as i32)
                    .to_vec(),
                ..Default::default()
            }),
            app_view_single_display: true,
            ..Default::default()
        };
        let host = Hello {
            app_view: true,
            app_view_windows: true,
            app_view_input_details: true,
            app_view_window_choice: true,
            ..controller.clone()
        };
        let caps = negotiate_hello(Role::Controller, &controller, &host).unwrap();
        assert_eq!(
            caps,
            negotiate_hello(Role::Device, &host, &controller).unwrap()
        );
        assert_eq!(caps.features, [Feature::AppView]);
        assert!(caps.app_view_single_display && caps.app_view_window_choice && caps.app_view_quit);
        assert!(!caps.app_view_windows && !caps.app_view_input_details);

        let older_host = Hello {
            app_view_single_display: false,
            ..host.clone()
        };
        let mut without_input = host;
        without_input.capabilities.as_mut().unwrap().channels.pop();
        for host in [older_host, without_input] {
            let caps = negotiate_hello(Role::Controller, &controller, &host).unwrap();
            assert!(caps.features.is_empty());
            assert!(!caps.app_view_single_display && !caps.app_view_window_choice);
        }
    }

    #[test]
    fn window_visibility_requires_two_capable_seamless_peers() {
        let controller = Hello {
            protocol_version: kd_proto::PROTOCOL_VERSION,
            capabilities: Some(Capabilities {
                channels: [ChannelKind::Control, ChannelKind::Video, ChannelKind::Input]
                    .map(|kind| kind as i32)
                    .to_vec(),
                features: vec![Feature::MultiDisplay as i32],
                ..Default::default()
            }),
            app_view: true,
            app_view_windows: true,
            app_view_window_visibility: true,
            app_view_window_presence: true,
            app_view_quit: true,
            app_view_window_subscription: true,
            ..Default::default()
        };
        let mut host = controller.clone();
        let caps = negotiate_hello(Role::Controller, &controller, &host).unwrap();
        assert!(caps.app_view_window_visibility);
        assert!(caps.app_view_window_presence);
        assert!(caps.app_view_quit);
        assert!(caps.app_view_window_subscription);
        host.app_view_window_presence = false;
        host.app_view_window_subscription = false;
        host.app_view_quit = false;
        let caps = negotiate_hello(Role::Controller, &controller, &host).unwrap();
        assert!(caps.app_view_window_visibility);
        assert!(!caps.app_view_window_presence);
        assert!(!caps.app_view_quit);
        assert!(!caps.app_view_window_subscription);
        host.app_view_window_visibility = false;
        for (controller, host) in [(&controller, &host), (&host, &controller)] {
            let caps = negotiate_hello(Role::Controller, controller, host).unwrap();
            assert!(caps.app_view_windows);
            assert!(!caps.app_view_window_visibility);
        }
        host.app_view_windows = false;
        host.app_view_window_visibility = true;
        assert!(
            !negotiate_hello(Role::Controller, &controller, &host)
                .unwrap()
                .app_view_window_visibility
        );
    }
}
