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
            updater.installer_response(url, None).await,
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
    let proxy = TestProxy::start(Protocol::Http, address, false).await;
    let settings = proxy.url(None).parse().unwrap();
    let key = SigningKey::from_bytes(&[62; 32]).verifying_key().to_bytes();
    let updater = Updater::new(
        &format!("{base}/channel.json"),
        key,
        "0.1.1",
        "windows-x86_64",
    )
    .unwrap();

    for proxy in [None, Some(&settings)] {
        let fifth = Url::parse(&format!("{base}/5")).unwrap();
        let response = updater.installer_response(fifth, proxy).await.unwrap();
        assert_eq!(response.text().await.unwrap(), "installer");

        let sixth = Url::parse(&format!("{base}/6")).unwrap();
        assert!(matches!(
            updater.installer_response(sixth, proxy).await,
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
