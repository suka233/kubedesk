use std::{
    collections::BTreeMap,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
};

use axum::{Router, body::Bytes, extract::State, routing::get};
use ed25519_dalek::{Signer, SigningKey};
use kd_core::update::{Artifact, Channel, Error, Updater, is_newer, verify_channel};
use kd_testkit::proxy::{Protocol, TestProxy};
use sha2::{Digest, Sha256};

fn manifest(url: String, data: &[u8]) -> Vec<u8> {
    serde_json::to_vec(&Channel {
        version: "0.2.0".into(),
        released_at: "2026-01-01T00:00:00Z".into(),
        notes: "An update".into(),
        platforms: BTreeMap::from([(
            "macos-aarch64".into(),
            Artifact {
                url,
                size: data.len() as u64,
                sha256: Sha256::digest(data)
                    .iter()
                    .map(|b| format!("{b:02x}"))
                    .collect(),
            },
        )]),
    })
    .unwrap()
}

#[test]
fn signatures_authenticate_the_exact_bytes_and_key() {
    let key = SigningKey::from_bytes(&[31; 32]);
    let bytes = manifest("https://example.com/update.dmg".into(), b"installer");
    let signature = key.sign(&bytes).to_bytes();
    assert_eq!(
        verify_channel(&bytes, &signature, &key.verifying_key().to_bytes())
            .unwrap()
            .version,
        "0.2.0"
    );
    let mut tampered = bytes.clone();
    tampered[5] ^= 1;
    assert!(matches!(
        verify_channel(&tampered, &signature, &key.verifying_key().to_bytes()),
        Err(Error::Signature)
    ));
    assert!(matches!(
        verify_channel(
            &bytes,
            &signature,
            &SigningKey::from_bytes(&[32; 32]).verifying_key().to_bytes()
        ),
        Err(Error::Signature)
    ));
    assert!(matches!(
        verify_channel(&bytes, &signature[..63], &key.verifying_key().to_bytes()),
        Err(Error::Signature)
    ));
    assert!(matches!(
        verify_channel(b"not json", &[0; 64], &key.verifying_key().to_bytes()),
        Err(Error::Signature)
    ));
}

#[test]
fn semantic_precedence_rejects_downgrades_and_build_only_changes() {
    for (candidate, current, expected) in [
        ("1.10.0", "1.9.9", true),
        ("1.0.0", "1.0.0-rc.1", true),
        ("1.0.0-rc.2", "1.0.0-rc.1", true),
        ("1.0.0-rc.1", "1.0.0", false),
        ("1.0.0+new", "1.0.0+old", false),
        ("0.9.9", "1.0.0", false),
    ] {
        assert_eq!(is_newer(candidate, current).unwrap(), expected);
    }
    assert!(is_newer("latest", "1.0.0").is_err());
}

#[derive(Clone)]
struct Files {
    channel: Vec<u8>,
    signature: Vec<u8>,
    corrupt: Arc<AtomicBool>,
}

#[tokio::test]
async fn local_channel_download_is_verified_and_corruption_is_removed() {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let proxy = TestProxy::start(Protocol::Http, listener.local_addr().unwrap(), false).await;
    let settings = proxy.url(None).parse().unwrap();
    let download_proxy =
        TestProxy::start(Protocol::Socks5, listener.local_addr().unwrap(), true).await;
    let authenticated = download_proxy.url(Some("user:pass"));
    let base = format!("http://{}", listener.local_addr().unwrap());
    let key = SigningKey::from_bytes(&[41; 32]);
    let channel = manifest(format!("{base}/download"), b"installer");
    let files = Files {
        signature: key.sign(&channel).to_bytes().to_vec(),
        channel,
        corrupt: Arc::new(AtomicBool::new(false)),
    };
    let router = Router::new()
        .route(
            "/redirect.json",
            get(|| async { axum::response::Redirect::temporary("/channel.json") }),
        )
        .route(
            "/channel.json",
            get(|State(files): State<Files>| async move { Bytes::from(files.channel) }),
        )
        .route(
            "/redirect-signature.json",
            get(|State(files): State<Files>| async move { Bytes::from(files.channel) }),
        )
        .route(
            "/redirect-signature.json.sig",
            get(|| async { axum::response::Redirect::temporary("/channel.json.sig") }),
        )
        .route(
            "/channel.json.sig",
            get(|State(files): State<Files>| async move { Bytes::from(files.signature) }),
        )
        .route(
            "/unavailable.json",
            get(|| async { axum::http::StatusCode::SERVICE_UNAVAILABLE }),
        )
        .route(
            "/download",
            get(|| async { axum::response::Redirect::temporary("/update.dmg") }),
        )
        .route(
            "/update.dmg",
            get(|State(files): State<Files>| async move {
                if files.corrupt.load(Ordering::Relaxed) {
                    "corrupted"
                } else {
                    "installer"
                }
            }),
        )
        .with_state(files.clone());
    let server = tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
    let updater = Updater::new(
        &format!("{base}/channel.json"),
        key.verifying_key().to_bytes(),
        "0.1.0",
        "macos-aarch64",
    )
    .unwrap();
    let available = updater
        .check_with_proxy(Some(&settings))
        .await
        .unwrap()
        .unwrap();
    let directory = tempfile::tempdir().unwrap();
    let installer = updater
        .download_with_proxy(&available, directory.path(), Some(&authenticated))
        .await
        .unwrap();
    let expected_name = format!("{}.dmg", kd_core::build_config().product_name);
    assert_eq!(
        installer.path().file_name().unwrap(),
        expected_name.as_str()
    );
    installer.verify().unwrap();
    assert_eq!(
        proxy.requests(),
        [
            "GET /channel.json HTTP/1.1",
            "GET /channel.json.sig HTTP/1.1",
        ]
    );
    assert_eq!(
        download_proxy.requests(),
        ["GET /download HTTP/1.1", "GET /update.dmg HTTP/1.1"]
    );
    assert_eq!(std::fs::read(installer.path()).unwrap(), b"installer");
    std::fs::write(installer.path(), b"corrupted").unwrap();
    assert!(matches!(installer.verify(), Err(Error::Integrity)));
    drop(installer);
    files.corrupt.store(true, Ordering::Relaxed);
    assert!(matches!(
        updater.download(&available, directory.path()).await,
        Err(Error::Integrity)
    ));
    assert_eq!(std::fs::read_dir(directory.path()).unwrap().count(), 0);
    let installed = Updater::new(
        &format!("{base}/channel.json"),
        key.verifying_key().to_bytes(),
        "0.2.0",
        "macos-aarch64",
    )
    .unwrap();
    assert!(installed.check().await.unwrap().is_none());
    let details = installed.check_with_details(None).await.unwrap();
    assert!(details.available.is_none());
    assert_eq!(details.current_notes.as_deref(), Some("An update"));
    for current in ["0.1.0", "0.2.0+other", "0.3.0"] {
        let different = Updater::new(
            &format!("{base}/channel.json"),
            key.verifying_key().to_bytes(),
            current,
            "macos-aarch64",
        )
        .unwrap();
        assert!(
            different
                .check_with_details(None)
                .await
                .unwrap()
                .current_notes
                .is_none()
        );
    }
    let unavailable = Updater::new(
        &format!("{base}/unavailable.json"),
        key.verifying_key().to_bytes(),
        "0.2.0",
        "macos-aarch64",
    )
    .unwrap();
    assert_eq!(
        unavailable.check().await.unwrap_err().code(),
        "update_service_unavailable"
    );
    for route in ["/redirect.json", "/redirect-signature.json"] {
        let redirect = Updater::new(
            &format!("{base}{route}"),
            key.verifying_key().to_bytes(),
            "0.1.0",
            "macos-aarch64",
        )
        .unwrap();
        assert!(matches!(redirect.check().await, Err(Error::Invalid(_))));
        assert!(matches!(
            redirect.check_with_proxy(Some(&settings)).await,
            Err(Error::Invalid(_))
        ));
    }
    let wrong = Updater::new(
        &format!("{base}/channel.json"),
        SigningKey::from_bytes(&[42; 32]).verifying_key().to_bytes(),
        "0.2.0",
        "macos-aarch64",
    )
    .unwrap();
    assert!(matches!(
        wrong.check_with_details(None).await,
        Err(Error::Signature)
    ));
    server.abort();
}

#[test]
fn network_configuration_rejects_insecure_nonlocal_and_credential_urls() {
    let key = SigningKey::from_bytes(&[51; 32]).verifying_key().to_bytes();
    for url in [
        "http://example.com/channel.json",
        "file:///channel.json",
        "https://user@example.com/channel.json",
        "https://example.com/channel.json#fragment",
    ] {
        assert!(Updater::new(url, key, "0.1.0", "windows-x86_64").is_err());
    }
}
