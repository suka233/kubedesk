//! Local encrypted system-audio smoke check; both endpoints bind only to loopback.
use kd_sdk::{
    Approval, ConnectOptions, FeatureEvent, HostOptions, HostPolicy, KubeDesk, Permission,
};
use std::time::Duration;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    kd_sdk::run(async {
        let directory = tempfile::tempdir()?;
        let host_desk = KubeDesk::builder()
            .server("")
            .listen("127.0.0.1:0".parse().expect("literal address"))
            .data_dir(directory.path().join("host"))
            .build()?;
        let viewer = KubeDesk::builder()
            .server("")
            .listen("127.0.0.1:0".parse().expect("literal address"))
            .data_dir(directory.path().join("viewer"))
            .build()?;
        let mut host = host_desk
            .host(HostOptions {
                approval: Approval::Auto,
                pattern: true,
                policy: HostPolicy {
                    permissions: vec![Permission::Audio],
                    ..Default::default()
                },
                ..Default::default()
            })
            .await?;
        let mut session = viewer
            .connect_direct(
                host_desk.local_addr()?,
                Some(host_desk.public_key()),
                ConnectOptions {
                    permissions: vec![Permission::Audio],
                    ..Default::default()
                },
            )
            .await?;
        let mut events = session.features().subscribe();
        session.set_audio_volume(0.05)?;
        session.set_audio_enabled(true).await?;
        println!("audio-started");
        let deadline = tokio::time::sleep(Duration::from_secs(2));
        tokio::pin!(deadline);
        let mut frames = 0;
        loop {
            tokio::select! {
                _ = &mut deadline => break,
                event = events.recv() => match event.map_err(|error| kd_sdk::Error::Connection(error.to_string()))? { FeatureEvent::Audio { .. } => frames += 1, FeatureEvent::Error(error) => return Err(kd_sdk::Error::Connection(error)), _ => {} },
            }
        }
        session.set_audio_volume(0.0)?;
        session.set_audio_enabled(false).await?;
        session.close().await?;
        host.stop().await?;
        if frames == 0 {
            return Err(kd_sdk::Error::Connection(
                "no remote audio frames were decoded".into(),
            ));
        }
        println!("encrypted native audio decoded_frames={frames}; volume and disable applied");
        Ok::<_, kd_sdk::Error>(())
    })??;
    Ok(())
}
