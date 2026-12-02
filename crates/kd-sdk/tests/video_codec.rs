#![cfg(all(feature = "screen", not(any(target_os = "android", target_os = "ios"))))]

use std::time::Duration;

use kd_sdk::{
    Approval, ConnectOptions, HostOptions, KubeDesk, Permission, VideoCodec, VideoCodecSwitchResult,
};

#[test]
fn the_connection_preference_is_negotiated_and_stats_follow_the_decoded_codec() {
    kd_sdk::run(async {
        let root = tempfile::tempdir().unwrap();
        let device = KubeDesk::builder()
            .data_dir(root.path().join("device"))
            .server("")
            .listen("127.0.0.1:0".parse().unwrap())
            .build()
            .unwrap();
        let mut host = device
            .host(HostOptions {
                pattern: true,
                approval: Approval::Auto,
                ..Default::default()
            })
            .await
            .unwrap();
        let viewer = KubeDesk::builder()
            .data_dir(root.path().join("viewer"))
            .server("")
            .build()
            .unwrap();
        let mut session = viewer
            .connect_direct(
                device.local_addr().unwrap(),
                None,
                ConnectOptions {
                    permissions: vec![Permission::View],
                    preferred_video_codec: Some(VideoCodec::Vp8),
                    ..Default::default()
                },
            )
            .await
            .unwrap();

        assert_eq!(session.preferred_video_codec(), Some(VideoCodec::Vp8));
        assert_eq!(
            session.available_video_codecs().first(),
            Some(&VideoCodec::Vp8)
        );
        assert!(session.supports_video_codec_switch());
        // With VP8 promoted, the next common codec is the desktop default.
        let default_codec = session.available_video_codecs()[1]
            .as_str_name()
            .trim_start_matches("CODEC_");
        tokio::time::timeout(Duration::from_secs(10), async {
            assert!(session.next_frame().await.is_some());
            assert_eq!(session.statistics().codec, "VP8");
            assert_eq!(
                session.set_preferred_video_codec(None).await.unwrap(),
                VideoCodecSwitchResult::Sent
            );
            while session.statistics().codec != default_codec {
                assert!(session.next_frame().await.is_some());
            }
            assert_eq!(session.preferred_video_codec(), None);
            for (codec, name) in [
                (VideoCodec::Vp9, "VP9"),
                (VideoCodec::H264, "H264"),
                (VideoCodec::H265, "H265"),
            ] {
                if codec != VideoCodec::Vp9 && !session.available_video_codecs().contains(&codec) {
                    println!("{name} was unavailable to this session");
                    continue;
                }
                assert_eq!(
                    session
                        .set_preferred_video_codec(Some(codec))
                        .await
                        .unwrap(),
                    VideoCodecSwitchResult::Sent
                );
                while session.statistics().codec != name {
                    assert!(session.next_frame().await.is_some(), "waiting for {name}");
                }
                println!("Switched to {name} and decoded video");
            }
        })
        .await
        .unwrap();
        session.close().await.unwrap();
        host.stop().await.unwrap();
    })
    .unwrap();
}
