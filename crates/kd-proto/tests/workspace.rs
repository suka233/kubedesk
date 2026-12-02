use kd_proto::{
    negotiate_capabilities,
    v1::{self as wire, ChannelKind, Feature, session_message::Payload, workspace_request::Action},
};
use prost::Message;

#[test]
fn workspace_viewport_and_catalog_round_trip() {
    let screen = wire::WorkspaceScreen {
        width: 900,
        height: 1800,
        scale: 2.75,
        orientation: wire::WorkspaceOrientation::Portrait as i32,
    };
    let catalog = wire::WorkspaceCatalog {
        apps: vec![wire::WorkspaceApp {
            id: 5,
            name: "Notes".into(),
            running: true,
            launchable: true,
            icon_png: vec![1, 2],
            identifier: Some("com.example.Notes".into()),
        }],
        windows: vec![wire::WorkspaceWindow {
            id: 7,
            app_id: 5,
            title: "Draft".into(),
            minimized: Some(false),
        }],
    };
    let messages = [
        (
            140,
            Payload::WorkspaceRequest(wire::WorkspaceRequest {
                action: Some(Action::ReportScreen(screen)),
            }),
        ),
        (
            141,
            Payload::WorkspaceResponse(wire::WorkspaceResponse {
                status: wire::WorkspaceStatus::Success as i32,
                catalog: Some(catalog),
                ..Default::default()
            }),
        ),
        (
            142,
            Payload::WorkspaceScreenshotChunk(wire::WorkspaceScreenshotChunk {
                data: vec![5, 6, 7],
            }),
        ),
        (
            133,
            Payload::WorkspaceTargetUpdate(wire::WorkspaceTargetUpdate { target: None }),
        ),
    ];
    for (tag, payload) in messages {
        let message = wire::SessionMessage {
            payload: Some(payload),
        };
        let encoded = message.encode_to_vec();
        assert_eq!(
            &encoded[..2],
            &[((tag << 3 | 2) & 127) as u8 | 128, (tag >> 4) as u8]
        );
        assert_eq!(
            wire::SessionMessage::decode(encoded.as_slice()).unwrap(),
            message
        );
    }
}

#[test]
fn workspace_is_optional_and_negotiates_only_shared_operations() {
    let legacy = wire::Capabilities {
        codecs: vec![wire::Codec::Vp9 as i32],
        channels: vec![ChannelKind::Control as i32, ChannelKind::Video as i32],
        features: vec![],
    };
    let new = |features: &[Feature]| {
        let mut caps = legacy.clone();
        caps.channels.push(ChannelKind::Workspace as i32);
        caps.features
            .extend(features.iter().map(|feature| *feature as i32));
        caps
    };
    let viewer = new(&[
        Feature::WorkspaceList,
        Feature::WorkspaceSelect,
        Feature::WorkspaceResize,
    ]);
    let host = new(&[Feature::WorkspaceList, Feature::WorkspaceSelect]);
    for (a, b) in [(&viewer, &legacy), (&legacy, &host)] {
        let negotiated = negotiate_capabilities(a, b);
        assert_eq!(negotiated.codec, Some(wire::Codec::Vp9));
        assert!(!negotiated.channels.contains(&ChannelKind::Workspace));
        assert!(negotiated.features.is_empty());
    }
    let negotiated = negotiate_capabilities(&viewer, &host);
    assert_eq!(ChannelKind::Workspace as i32, 12);
    assert!(negotiated.channels.contains(&ChannelKind::Workspace));
    assert_eq!(
        negotiated.features,
        [Feature::WorkspaceList, Feature::WorkspaceSelect]
    );
}
