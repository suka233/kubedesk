use std::{ffi::CString, net::SocketAddr};

use serde_json::Value;

use super::*;
use crate::{
    Approval, HostConfig, Permission,
    cast::{Invite, Route, Source},
};

const KEYFRAME: &[u8] = include_bytes!("../../../../../kd-codec/tests/fixtures/mf-probe.h264");

struct TestBroadcast(*mut Broadcast);

impl TestBroadcast {
    fn start(directory: &std::path::Path, setup: &Setup) -> Self {
        let path = CString::new(directory.to_str().unwrap()).unwrap();
        let config = serde_json::to_vec(setup).unwrap();
        // The C interface copies both borrowed inputs during this call.
        let handle = unsafe {
            kd_broadcast_start(path.as_ptr(), config.as_ptr(), config.len(), H264 | HEVC)
        };
        assert!(!handle.is_null());
        Self(handle)
    }

    fn snapshot(&self) -> Value {
        let mut output = [0; 1024];
        let size = unsafe { kd_broadcast_status(self.0, output.as_mut_ptr(), output.len()) };
        serde_json::from_slice(&output[..size]).unwrap()
    }

    fn push_keyframe(&self, pts_us: u64) -> bool {
        // The first access unit of the fixture is a 320x192 IDR with SPS/PPS.
        unsafe { kd_broadcast_video(self.0, KEYFRAME.as_ptr(), 151, 320, 192, pts_us, true) }
    }
}

impl Drop for TestBroadcast {
    fn drop(&mut self) {
        // This is the only owner and no frame callbacks run after it drops.
        unsafe { kd_broadcast_stop(self.0) };
    }
}

fn setup(address: SocketAddr) -> Setup {
    Setup {
        route: Route::Lan {
            id: String::new(),
            addresses: vec![address],
            fingerprint: None,
        },
        source: Source {
            kind: SourceKind::Display,
            id: "screen".into(),
            name: "Screen".into(),
            width: 320,
            height: 192,
        },
        code: None,
        generation: vec![],
        device_name: "Broadcast sender".into(),
        server: None,
        server_key: None,
        proxy: None,
    }
}

#[test]
fn rejects_invalid_configuration_and_exposes_no_audio_path() {
    let directory = tempfile::tempdir().unwrap();
    let path = CString::new(directory.path().to_str().unwrap()).unwrap();
    let start = |bytes: &[u8], codecs| unsafe {
        kd_broadcast_start(path.as_ptr(), bytes.as_ptr(), bytes.len(), codecs)
    };
    assert!(start(b"{}", H264).is_null());
    assert!(unsafe { kd_broadcast_start(path.as_ptr(), ptr::null(), 5, H264) }.is_null());
    let mut config = setup("127.0.0.1:9".parse().unwrap());
    assert!(start(&serde_json::to_vec(&config).unwrap(), 0).is_null());
    config.code = Some("123".into());
    assert!(start(&serde_json::to_vec(&config).unwrap(), H264).is_null());
    assert!(!kd_broadcast_audio(
        ptr::null(),
        KEYFRAME.as_ptr(),
        KEYFRAME.len(),
        0
    ));
}

#[test]
fn cancels_an_independent_sender_during_connection() {
    let directory = tempfile::tempdir().unwrap();
    let setup = setup("127.0.0.1:9".parse().unwrap());
    let broadcast = TestBroadcast::start(directory.path(), &setup);
    assert_eq!(unsafe { kd_broadcast_codec(broadcast.0) }, 0);
    assert!(!broadcast.push_keyframe(0));
    assert!(broadcast.snapshot()["phase"].is_string());
}

#[cfg(feature = "screen")]
#[tokio::test]
async fn broadcast_entry_authenticates_and_decodes_on_the_receiver() {
    // The receiver only accepts casts it can decode in hardware, so a machine
    // without such a decoder refuses even the wrong code as unsupported.
    let h264 = kd_codec::CodecInfo {
        kind: kd_codec::CodecKind::H264,
        hardware: true,
    };
    if !kd_codec::available_decoders().contains(&h264) {
        eprintln!("hardware H.264 decoding unavailable");
        return;
    }
    timeout(
        Duration::from_secs(25),
        LocalSet::new().run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let receiver = Node::new(NodeConfig {
                data_dir: Some(directory.path().join("receiver")),
                listen: "127.0.0.1:0".parse().unwrap(),
                server: Some("".into()),
                ..Default::default()
            })
            .unwrap();
            let mut host = receiver
                .start_host(
                    HostConfig {
                        approval: Approval::Auto,
                        pattern: true,
                        ..Default::default()
                    },
                    false,
                    6,
                )
                .await
                .unwrap()
                .0;
            let mut incoming = receiver.cast_incoming();
            receiver
                .set_cast_screen(Some(Screen {
                    pixel_width: 1200,
                    pixel_height: 800,
                    scale: 2.0,
                    refresh_hz: 60.0,
                    platform: Platform::Ios as i32,
                    touch: true,
                }))
                .unwrap();
            let address = receiver.local_addr().unwrap();
            let mut config = setup(address);
            let (code, qr) = receiver.cast_invite().unwrap();
            config.route = Route::Lan {
                id: String::new(),
                addresses: vec![address],
                fingerprint: Some(receiver.fingerprint()),
            };
            config.generation = Invite::parse(&qr).unwrap().generation;

            let sender_path = directory.path().join("sender");
            config.code = Some(
                if code.as_str() == "123456" {
                    "654321"
                } else {
                    "123456"
                }
                .into(),
            );
            let wrong = TestBroadcast::start(&sender_path, &config);
            loop {
                let state = wrong.snapshot();
                if state["phase"] == "ended" {
                    assert_eq!(state["reason"], "castCodeWrong");
                    break;
                }
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
            assert!(incoming.try_recv().is_err());
            drop(wrong);

            config.code = Some(code.to_string());
            let broadcast = TestBroadcast::start(&sender_path, &config);
            let mut cast = incoming.recv().await.unwrap();
            assert_eq!(cast.session.permissions(), [Permission::View]);
            assert_eq!(cast.session.peer_platform(), Platform::Ios);
            let frame = tokio::select! {
                frame = cast.session.next_frame() => frame.unwrap_or_else(|| {
                    panic!("the decoder closed without a frame, sender state {}", broadcast.snapshot())
                }),
                () = async {
                    let mut pts = 0;
                    loop {
                        if unsafe { kd_broadcast_codec(broadcast.0) } == H264 {
                            assert!(broadcast.push_keyframe(pts));
                            pts += 67_000;
                        }
                        tokio::time::sleep(Duration::from_millis(67)).await;
                    }
                } => unreachable!(),
            };
            assert_eq!((frame.pixels.width, frame.pixels.height), (320, 192));
            let state = broadcast.snapshot();
            assert_eq!(state["phase"], "live");
            assert_eq!(state["screen"]["pixel_width"], 1200);
            assert_ne!(receiver.cast_invite().unwrap().0.as_str(), code.as_str());
            // Stop on the receiver's runtime thread to exercise a peer that
            // cannot acknowledge Close until the bounded C call has returned.
            drop(broadcast);
            assert_eq!(
                timeout(Duration::from_secs(5), cast.session.wait_closed())
                    .await
                    .expect("viewer did not receive and acknowledge broadcast Close"),
                "Closed(Normal)",
            );
            host.stop().await.unwrap();
        }),
    )
    .await
    .unwrap();
}
