use axum::{Router, extract::Path as RoutePath, response::Redirect, routing::get};
use axum_server::tls_rustls::RustlsConfig;
use ed25519_dalek::{Signer, SigningKey};

use super::*;

#[tokio::test]
async fn signed_channel_accepts_linux_entries_next_to_existing_installers() {
    let artifact = Artifact {
        url: "https://example.com/installer".into(),
        size: 1,
        sha256: "0".repeat(64),
    };
    let published = [
        "macos-aarch64",
        "macos-x86_64",
        "windows-x86_64",
        "linux-x86_64-deb",
        "linux-x86_64-appimage",
    ];
    let bytes = serde_json::to_vec(&Channel {
        version: "0.2.0".into(),
        released_at: "2026-01-01T00:00:00Z".into(),
        notes: String::new(),
        platforms: published
            .into_iter()
            .map(|platform| (platform.into(), artifact.clone()))
            .collect(),
    })
    .unwrap();
    let key = SigningKey::from_bytes(&[63; 32]);
    let signature = key.sign(&bytes).to_bytes();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}/channel.json", listener.local_addr().unwrap());
    let server = tokio::spawn(async move {
        let routes = Router::new()
            .route("/channel.json", get(move || async move { bytes }))
            .route(
                "/channel.json.sig",
                get(move || async move { signature.to_vec() }),
            );
        axum::serve(listener, routes).await.unwrap();
    });
    for platform in published {
        let updater =
            Updater::new(&url, key.verifying_key().to_bytes(), "0.1.4", platform).unwrap();
        let update = updater.check().await.unwrap().unwrap();
        assert_eq!(update.platform, platform);
        assert_eq!(update.artifact().url, artifact.url);
    }
    for appimage in [false, true] {
        let platform = platform_id("linux", "aarch64", appimage).unwrap();
        let updater =
            Updater::new(&url, key.verifying_key().to_bytes(), "0.1.4", platform).unwrap();
        assert!(updater.check().await.unwrap().is_none());
    }
    assert_eq!(
        platform_id("linux", "x86_64", false).unwrap(),
        "linux-x86_64-deb"
    );
    assert_eq!(
        platform_id("linux", "x86_64", true).unwrap(),
        "linux-x86_64-appimage"
    );
    assert_eq!(
        platform_id("linux", "aarch64", false).unwrap(),
        "linux-aarch64-deb"
    );
    assert_eq!(
        platform_id("linux", "aarch64", true).unwrap(),
        "linux-aarch64-appimage"
    );
    server.abort();
}

#[tokio::test]
async fn installer_download_follows_https_redirect_and_rejects_http() {
    let cert = rcgen::generate_simple_self_signed(vec!["127.0.0.1".into()]).unwrap();
    let _ = rustls::crypto::ring::default_provider().install_default();
    let tls = RustlsConfig::from_der(
        vec![cert.cert.der().to_vec()],
        cert.signing_key.serialize_der(),
    )
    .await
    .unwrap();
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let base = format!("https://{}", listener.local_addr().unwrap());
    let files = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    files.set_nonblocking(true).unwrap();
    let installer_url = format!("https://{}/installer", files.local_addr().unwrap());
    let router = Router::new()
        .route(
            "/download",
            get(move || async move { Redirect::temporary(&installer_url) }),
        )
        .route(
            "/insecure",
            get(|| async { Redirect::temporary("http://192.0.2.1/installer") }),
        )
        .route(
            "/loopback",
            get(|| async { Redirect::temporary("http://127.0.0.1/installer") }),
        );
    let origin = tokio::spawn(
        axum_server::from_tcp_rustls(listener, tls.clone())
            .unwrap()
            .serve(router.into_make_service()),
    );
    let payload = b"installer";
    let files = tokio::spawn(
        axum_server::from_tcp_rustls(files, tls).unwrap().serve(
            Router::new()
                .route("/installer", get(move || async move { payload.as_slice() }))
                .into_make_service(),
        ),
    );

    let key = SigningKey::from_bytes(&[61; 32]).verifying_key().to_bytes();
    let platform = "windows-x86_64";
    let mut updater =
        Updater::new(&format!("{base}/channel.json"), key, "0.1.1", platform).unwrap();
    updater.client = Client::builder()
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .tls_certs_only([reqwest::Certificate::from_der(cert.cert.der()).unwrap()])
        .build()
        .unwrap();
    let update = AvailableUpdate {
        channel: Channel {
            version: "0.1.2".into(),
            released_at: "2026-01-01T00:00:00Z".into(),
            notes: String::new(),
            platforms: BTreeMap::from([(
                platform.into(),
                Artifact {
                    url: format!("{base}/download"),
                    size: payload.len() as u64,
                    sha256: Sha256::digest(payload)
                        .iter()
                        .map(|byte| format!("{byte:02x}"))
                        .collect(),
                },
            )]),
        },
        platform: platform.into(),
        signed: (Arc::from([]), Arc::from([])),
    };
    let directory = tempfile::tempdir().unwrap();
    let (download, other) = tokio::try_join!(
        updater.download(&update, directory.path()),
        updater.download(&update, directory.path()),
    )
    .unwrap();
    let expected_name = format!("{} Setup.exe", crate::build_config().product_name);
    let download_directory = download.path().parent().unwrap().to_owned();
    for artifact in [&download, &other] {
        assert_eq!(artifact.path().file_name().unwrap(), expected_name.as_str());
        assert_eq!(artifact.path().ancestors().nth(2), Some(directory.path()));
        assert_eq!(std::fs::read(artifact.path()).unwrap(), payload);
        artifact.verify().unwrap();
    }
    assert_ne!(download.path(), other.path());
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            download_directory.metadata().unwrap().permissions().mode() & 0o077,
            0
        );
    }
    drop(download);
    assert!(!download_directory.exists());
    let path = other.path().to_owned();
    assert_eq!(other.persist().unwrap(), path);
    assert_eq!(std::fs::read(path).unwrap(), payload);

    for route in ["insecure", "loopback"] {
        let url = Url::parse(&format!("{base}/{route}")).unwrap();
        assert!(matches!(
            updater.installer_response(&updater.client, url).await,
            Err(Error::Invalid(_))
        ));
    }
    origin.abort();
    files.abort();
}

#[tokio::test]
async fn installer_follows_five_redirects_and_rejects_the_sixth() {
    use axum::response::IntoResponse;
    use kd_testkit::proxy::{Protocol, TestProxy};

    let router = Router::new().route(
        "/{remaining}",
        get(|RoutePath(remaining): RoutePath<u8>| async move {
            if remaining == 0 {
                "installer".into_response()
            } else {
                Redirect::temporary(&format!("/{}", remaining - 1)).into_response()
            }
        }),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let server = tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
    let base = format!("http://{address}");
    let proxy = TestProxy::start(Protocol::Socks5, address, false).await;
    let settings = proxy.url(None);
    let key = SigningKey::from_bytes(&[62; 32]).verifying_key().to_bytes();
    let updater = Updater::new(
        &format!("{base}/channel.json"),
        key,
        "0.1.1",
        "windows-x86_64",
    )
    .unwrap();

    for proxy in [None, Some(settings.as_str())] {
        let client = updater.download_client(proxy).unwrap();
        let fifth = Url::parse(&format!("{base}/5")).unwrap();
        let response = updater.installer_response(&client, fifth).await.unwrap();
        assert_eq!(response.text().await.unwrap(), "installer");

        let sixth = Url::parse(&format!("{base}/6")).unwrap();
        assert!(matches!(
            updater.installer_response(&client, sixth).await,
            Err(Error::Invalid(message)) if message == "too many installer redirects"
        ));
    }
    assert_eq!(
        proxy.requests(),
        [
            "GET /5 HTTP/1.1",
            "GET /4 HTTP/1.1",
            "GET /3 HTTP/1.1",
            "GET /2 HTTP/1.1",
            "GET /1 HTTP/1.1",
            "GET /0 HTTP/1.1",
            "GET /6 HTTP/1.1",
            "GET /5 HTTP/1.1",
            "GET /4 HTTP/1.1",
            "GET /3 HTTP/1.1",
            "GET /2 HTTP/1.1",
            "GET /1 HTTP/1.1",
        ]
    );
    server.abort();
}

#[test]
fn extensions_survive_the_strict_legacy_parser_and_zip_is_preferred() {
    // Both the channel and the artifact used deny_unknown_fields in the previous reader.
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct LegacyArtifact {
        url: String,
        size: u64,
        sha256: String,
    }
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct LegacyChannel {
        version: String,
        released_at: String,
        notes: String,
        platforms: BTreeMap<String, LegacyArtifact>,
    }

    let json = serde_json::json!({
        "version": "0.2.0",
        "released_at": "2026-01-01T00:00:00Z",
        "notes": "Archive update",
        "platforms": {
            "macos-aarch64": {"url":"https://example.com/app.dmg","size":1,"sha256":"0".repeat(64)},
            "macos-aarch64-zip": {"url":"https://example.com/app.zip","size":2,"sha256":"1".repeat(64)},
            "macos-aarch64-zip-mirror-1": {"url":"https://example.com/mirror/app.zip","size":2,"sha256":"1".repeat(64)},
        }
    });
    let bytes = serde_json::to_vec(&json).unwrap();
    let old: LegacyChannel = serde_json::from_slice(&bytes).unwrap();
    assert_eq!(old.version, "0.2.0");
    assert_eq!(old.released_at, "2026-01-01T00:00:00Z");
    assert_eq!(old.notes, "Archive update");
    assert_eq!(
        old.platforms["macos-aarch64"].url,
        "https://example.com/app.dmg"
    );

    assert_eq!(old.platforms["macos-aarch64"].size, 1);
    assert_eq!(old.platforms["macos-aarch64"].sha256, "0".repeat(64));

    let key = SigningKey::from_bytes(&[64; 32]);
    let signed = |value: &serde_json::Value| {
        let bytes = serde_json::to_vec(value).unwrap();
        let signature = key.sign(&bytes).to_bytes();
        verify_channel(&bytes, &signature, &key.verifying_key().to_bytes())
    };
    let mut update = AvailableUpdate {
        channel: signed(&json).unwrap(),
        platform: "macos-aarch64".into(),
        signed: (Arc::from([]), Arc::from([])),
    };
    assert_eq!(update.artifact().url, "https://example.com/app.zip");
    let mut legacy = json.clone();
    let entries = legacy["platforms"].as_object_mut().unwrap();
    entries.remove("macos-aarch64-zip");
    entries.remove("macos-aarch64-zip-mirror-1");
    update.channel = signed(&legacy).unwrap();
    assert_eq!(update.artifact().url, "https://example.com/app.dmg");

    let mut wrong = json;
    wrong["platforms"]["macos-aarch64-zip-mirror-1"]["size"] = 3.into();
    assert!(matches!(signed(&wrong), Err(Error::Invalid(_))));
}

#[tokio::test]
async fn stalled_download_tries_each_mirror_in_order_without_a_total_timeout() {
    use std::sync::Mutex;
    use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let base = format!("http://{}", listener.local_addr().unwrap());
    let requests = Arc::new(Mutex::new(Vec::new()));
    let server_requests = requests.clone();
    let payload = b"test";
    let server = tokio::spawn(async move {
        loop {
            let (socket, _) = listener.accept().await.unwrap();
            let requests = server_requests.clone();
            tokio::spawn(async move {
                let mut socket = BufReader::new(socket);
                let mut line = String::new();
                socket.read_line(&mut line).await.unwrap();
                let route = line.split_whitespace().nth(1).unwrap().to_owned();
                requests.lock().unwrap().push(route.clone());
                loop {
                    line.clear();
                    if socket.read_line(&mut line).await.unwrap() == 0 || line == "\r\n" {
                        break;
                    }
                }
                let socket = socket.get_mut();
                if route == "/unavailable" {
                    socket.write_all(b"HTTP/1.1 503 Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").await.unwrap();
                    return;
                }
                socket
                    .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\n")
                    .await
                    .unwrap();
                for byte in payload {
                    if socket.write_all(&[*byte]).await.is_err() {
                        return;
                    }
                    tokio::time::sleep(if route == "/stall" {
                        Duration::from_millis(800)
                    } else {
                        Duration::from_millis(100)
                    })
                    .await;
                }
            });
        }
    });
    let platform = "windows-x86_64";
    let artifact = |path| Artifact {
        url: format!("{base}/{path}"),
        size: payload.len() as u64,
        sha256: Sha256::digest(payload)
            .iter()
            .map(|byte| format!("{byte:02x}"))
            .collect(),
    };
    let mut updater = Updater::new(
        &format!("{base}/channel.json"),
        SigningKey::from_bytes(&[65; 32]).verifying_key().to_bytes(),
        "0.1.0",
        platform,
    )
    .unwrap();
    updater.stall = Duration::from_millis(250);
    let mut update = AvailableUpdate {
        channel: Channel {
            version: "0.2.0".into(),
            released_at: "2026-01-01T00:00:00Z".into(),
            notes: String::new(),
            platforms: BTreeMap::from([(platform.into(), artifact("stall"))]),
        },
        platform: platform.into(),
        signed: (Arc::from([]), Arc::from([])),
    };
    let directory = tempfile::tempdir().unwrap();
    assert!(matches!(
        updater.download(&update, directory.path()).await,
        Err(Error::Stalled)
    ));
    assert_eq!(std::fs::read_dir(directory.path()).unwrap().count(), 0);

    update.channel.platforms.extend([
        (format!("{platform}-mirror-10"), artifact("slow")),
        (format!("{platform}-mirror-2"), artifact("unavailable")),
    ]);
    let mut progress = Vec::new();
    let downloaded = updater
        .download_with_progress(&update, directory.path(), None, |value| {
            progress.push(value)
        })
        .await
        .unwrap();
    assert_eq!(std::fs::read(downloaded.path()).unwrap(), payload);
    assert_eq!(
        *requests.lock().unwrap(),
        ["/stall", "/stall", "/unavailable", "/slow"]
    );
    assert_eq!(progress, [0.0, 0.25, 0.0, 0.0, 0.25, 0.5, 0.75, 1.0]);
    server.abort();
}

#[test]
fn windows_service_verification_rejects_untrusted_channels_and_unchecked_payloads() {
    let key = SigningKey::from_bytes(&[66; 32]);
    let public_key = key.verifying_key().to_bytes();
    let bytes = b"trusted installer";
    let json = serde_json::json!({
        "version": "0.2.0",
        "released_at": "2026-01-01T00:00:00Z",
        "notes": "",
        "platforms": {
            "windows-x86_64": {
                "url": "https://example.com/setup.exe",
                "size": bytes.len(),
                "sha256": Sha256::digest(bytes).iter().map(|byte| format!("{byte:02x}")).collect::<String>(),
            },
        },
    });
    let channel = serde_json::to_vec(&json).unwrap();
    let signature = key.sign(&channel).to_bytes();
    let (version, artifact) =
        verify_windows_installer_channel(&channel, &signature, &public_key, "0.1.0").unwrap();
    assert_eq!(version, "0.2.0");
    assert!(
        artifact
            .verify_digest(bytes.len() as u64, &Sha256::digest(bytes))
            .is_ok()
    );
    assert!(matches!(
        artifact.verify_digest(bytes.len() as u64 - 1, &Sha256::digest(bytes)),
        Err(Error::Integrity)
    ));
    assert!(matches!(
        artifact.verify_digest(bytes.len() as u64, &Sha256::digest(b"untrusted bytes!")),
        Err(Error::Integrity)
    ));
    assert!(matches!(
        verify_windows_installer_channel(&channel, &[0; 64], &public_key, "0.1.0"),
        Err(Error::Signature)
    ));
    assert!(matches!(
        verify_windows_installer_channel(&channel, &signature, &public_key, "0.2.0"),
        Err(Error::Invalid(_))
    ));
    let mut wrong = json;
    wrong["platforms"] = serde_json::json!({"macos-aarch64":wrong["platforms"]["windows-x86_64"]});
    let wrong = serde_json::to_vec(&wrong).unwrap();
    assert!(matches!(
        verify_windows_installer_channel(
            &wrong,
            &key.sign(&wrong).to_bytes(),
            &public_key,
            "0.1.0"
        ),
        Err(Error::Invalid(_))
    ));
}
