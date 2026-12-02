use std::time::Duration;

use kd_sdk::{Approval, ConnectOptions, HostOptions, KubeDesk, updates::kd_update_lock_sessions};

#[test]
fn update_handoff_preserves_active_sessions_and_blocks_admission() {
    struct Unlock;
    impl Drop for Unlock {
        fn drop(&mut self) {
            kd_update_lock_sessions(false);
        }
    }
    let _unlock = Unlock;
    kd_sdk::run(async {
        let directory = tempfile::tempdir().unwrap();
        let host = KubeDesk::builder()
            .data_dir(directory.path().join("host"))
            .server("")
            .listen("127.0.0.1:0".parse().unwrap())
            .build()
            .unwrap();
        let mut hosting = host
            .host(HostOptions {
                approval: Approval::Auto,
                pattern: true,
                ..Default::default()
            })
            .await
            .unwrap();
        let viewer = KubeDesk::builder()
            .data_dir(directory.path().join("viewer"))
            .server("")
            .listen("127.0.0.1:0".parse().unwrap())
            .build()
            .unwrap();
        let mut session = viewer
            .connect_direct(
                host.local_addr().unwrap(),
                Some(host.public_key()),
                ConnectOptions::default(),
            )
            .await
            .unwrap();
        assert!(!kd_update_lock_sessions(true));
        tokio::time::timeout(Duration::from_secs(5), session.next_frame())
            .await
            .unwrap()
            .unwrap();
        session.close().await.unwrap();
        tokio::time::timeout(Duration::from_secs(5), async {
            while !kd_update_lock_sessions(true) {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .unwrap();
        assert!(
            viewer
                .connect_direct(
                    host.local_addr().unwrap(),
                    Some(host.public_key()),
                    ConnectOptions::default()
                )
                .await
                .is_err()
        );
        kd_update_lock_sessions(false);
        let mut session = viewer
            .connect_direct(
                host.local_addr().unwrap(),
                Some(host.public_key()),
                ConnectOptions::default(),
            )
            .await
            .unwrap();
        session.close().await.unwrap();
        hosting.stop().await.unwrap();
    })
    .unwrap();
}
