use crate::v1::{Capabilities, ChannelKind, Codec, Feature};

/// Known mutual capabilities, ordered by the controller's preference.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NegotiatedCapabilities {
    /// First mutual codec; `None` means video cannot be started.
    pub codec: Option<Codec>,
    /// Unique shared channel kinds. This is not a permission grant.
    pub channels: Vec<ChannelKind>,
    /// Unique shared optional features. This is not a permission grant.
    pub features: Vec<Feature>,
    /// Whether both peers support seamless application windows through Hello.
    pub app_view_windows: bool,
    /// Whether both peers support app view notification and badge messages through Hello.
    pub app_view_notifications: bool,
    /// Whether both peers support caret placement and application file drops.
    pub app_view_input_details: bool,
    /// Whether both peers understand native app window visibility on Control.
    pub app_view_window_visibility: bool,
    /// Whether both peers understand the three window presence states.
    pub app_view_window_presence: bool,
    /// Whether the controller can ask the host to quit an app normally.
    pub app_view_quit: bool,
    /// Whether both peers can update subscriptions by app window ID.
    pub app_view_window_subscription: bool,
    /// Whether both peers can choose an application view by window.
    pub app_view_window_choice: bool,
    /// Whether both peers can use a shared video stream for an application.
    pub app_view_stage: bool,
    /// Whether both peers can address multiple application views.
    pub app_view_multi: bool,
    /// Whether the controller shows an application view on its only display.
    pub app_view_single_display: bool,
    /// The controller requested video timing and the device supports it.
    pub video_timing: bool,
    /// Both peers support frame-rate adaptation from viewer decode feedback.
    pub video_decode_feedback: bool,
    /// The host can stop sending video while the viewer keeps the session.
    pub video_pause: bool,
    /// Both peers support game quality requests.
    pub game_mode: bool,
    /// The host can inject relative motion and the viewer can send it.
    pub relative_mouse: bool,
    /// Both peers support native pen input on a dedicated display.
    pub second_screen_pen: bool,
}

/// Intersects capabilities using the controller's codec preference order.
///
/// Unknown values and unspecified codec/feature values are ignored. Control
/// (wire value zero) is valid. Channels and features are deduplicated in the
/// controller's order. AppView is negotiated through Hello. Starting video
/// requires the Video channel and a shared codec.
pub fn negotiate_capabilities(
    controller: &Capabilities,
    device: &Capabilities,
) -> NegotiatedCapabilities {
    let codec = controller.codecs.iter().find_map(|raw| {
        Codec::try_from(*raw)
            .ok()
            .filter(|codec| *codec != Codec::Unspecified && device.codecs.contains(raw))
    });
    let mut channels = Vec::new();
    for raw in &controller.channels {
        if let Ok(channel) = ChannelKind::try_from(*raw)
            && device.channels.contains(raw)
            && !channels.contains(&channel)
        {
            channels.push(channel);
        }
    }
    let mut features = Vec::new();
    for raw in &controller.features {
        if let Ok(feature) = Feature::try_from(*raw)
            && !matches!(feature, Feature::Unspecified | Feature::AppView)
            && device.features.contains(raw)
            && !features.contains(&feature)
        {
            features.push(feature);
        }
    }
    NegotiatedCapabilities {
        codec,
        channels,
        features,
        app_view_windows: false,
        app_view_notifications: false,
        app_view_input_details: false,
        app_view_window_visibility: false,
        app_view_window_presence: false,
        app_view_quit: false,
        app_view_window_subscription: false,
        app_view_window_choice: false,
        app_view_stage: false,
        app_view_multi: false,
        app_view_single_display: false,
        video_timing: false,
        video_decode_feedback: false,
        video_pause: false,
        game_mode: false,
        relative_mouse: false,
        second_screen_pen: false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn controller_preference_wins_and_unknowns_are_not_negotiated() {
        let app_view = Feature::AppView as i32;
        let controller = Capabilities {
            codecs: vec![999, 0, Codec::Av1 as i32, Codec::Vp9 as i32],
            channels: vec![999, 0, 1, 0, 2, 4, 4],
            features: vec![999, 0, 2, 1, 2, 4, app_view],
        };
        let device = Capabilities {
            codecs: vec![999, 0, Codec::Vp9 as i32, Codec::Av1 as i32],
            channels: vec![999, 4, 0, 1],
            features: vec![999, 0, 1, 2, app_view],
        };
        assert_eq!(
            negotiate_capabilities(&controller, &device),
            NegotiatedCapabilities {
                codec: Some(Codec::Av1),
                channels: vec![
                    ChannelKind::Control,
                    ChannelKind::Video,
                    ChannelKind::Clipboard,
                ],
                features: vec![Feature::PngClipboard, Feature::HtmlClipboard],
                app_view_windows: false,
                app_view_notifications: false,
                app_view_input_details: false,
                app_view_window_visibility: false,
                app_view_window_presence: false,
                app_view_quit: false,
                app_view_window_subscription: false,
                app_view_window_choice: false,
                app_view_stage: false,
                app_view_multi: false,
                app_view_single_display: false,
                video_timing: false,
                video_decode_feedback: false,
                video_pause: false,
                game_mode: false,
                relative_mouse: false,
                second_screen_pen: false,
            }
        );
    }

    #[test]
    fn no_common_codec_still_allows_other_channels() {
        let controller = Capabilities {
            codecs: vec![Codec::Av1 as i32],
            channels: vec![ChannelKind::Control as i32, ChannelKind::File as i32],
            features: vec![],
        };
        let device = Capabilities {
            codecs: vec![Codec::Vp8 as i32],
            channels: vec![ChannelKind::Control as i32, ChannelKind::File as i32],
            features: vec![],
        };
        let negotiated = negotiate_capabilities(&controller, &device);
        assert_eq!(negotiated.codec, None);
        assert_eq!(
            negotiated.channels,
            [ChannelKind::Control, ChannelKind::File]
        );
        assert_eq!(
            negotiate_capabilities(&Capabilities::default(), &Capabilities::default()),
            NegotiatedCapabilities {
                codec: None,
                channels: vec![],
                features: vec![],
                app_view_windows: false,
                app_view_notifications: false,
                app_view_input_details: false,
                app_view_window_visibility: false,
                app_view_window_presence: false,
                app_view_quit: false,
                app_view_window_subscription: false,
                app_view_window_choice: false,
                app_view_stage: false,
                app_view_multi: false,
                app_view_single_display: false,
                video_timing: false,
                video_decode_feedback: false,
                video_pause: false,
                game_mode: false,
                relative_mouse: false,
                second_screen_pen: false,
            }
        );
    }

    #[test]
    fn channel_values_are_permanent_and_unknowns_are_rejected() {
        let channels = [
            ChannelKind::Control,
            ChannelKind::Video,
            ChannelKind::Input,
            ChannelKind::Cursor,
            ChannelKind::Clipboard,
            ChannelKind::File,
            ChannelKind::Terminal,
            ChannelKind::Tunnel,
            ChannelKind::Audio,
            ChannelKind::Chat,
            ChannelKind::Agent,
            ChannelKind::System,
            ChannelKind::Workspace,
            ChannelKind::Voice,
            ChannelKind::Camera,
        ];
        for (value, channel) in channels.into_iter().enumerate() {
            assert_eq!(channel as i32, value as i32);
            assert_eq!(ChannelKind::try_from(value as i32), Ok(channel));
        }
        assert!(ChannelKind::try_from(i32::MAX).is_err());
        assert!(ChannelKind::try_from(-1).is_err());
        assert_eq!(ChannelKind::try_from(15), Ok(ChannelKind::Annotation));
        assert_eq!(ChannelKind::try_from(16), Ok(ChannelKind::Presence));
        assert_eq!(Feature::try_from(28), Ok(Feature::Collaboration));
        assert_eq!(Feature::try_from(29), Ok(Feature::SharedAnnotation));
        assert_eq!(Feature::try_from(30), Ok(Feature::GroupChat));
        assert_eq!(crate::v1::Permission::Annotation as i32, 16);
        assert_eq!(Feature::Annotation as i32, 22);
    }
}
