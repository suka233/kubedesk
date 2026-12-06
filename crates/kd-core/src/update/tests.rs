use axum::{Router, extract::Path as RoutePath, response::Redirect, routing::get};
use axum_server::tls_rustls::RustlsConfig;
use ed25519_dalek::SigningKey;

use super::*;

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
    let download = updater.download(&update, directory.path()).await.unwrap();
    assert_eq!(std::fs::read(download.path()).unwrap(), payload);
    download.verify().unwrap();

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
