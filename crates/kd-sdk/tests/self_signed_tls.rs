#![cfg(feature = "assist")]

use std::{
    net::{SocketAddr, TcpListener},
    sync::{Arc, RwLock},
    time::Duration,
};

use axum::{Json, Router, routing::get};
use axum_server::tls_rustls::RustlsConfig;
use base64::{Engine, prelude::BASE64_STANDARD};
use kd_core::internal::{kd_crypto::DeviceIdentity, kd_proto::v1::PeerRole, kd_rendezvous};
use kd_sdk::{
    Approval, ConnectOptions, ConnectionPath, Error, HostEvent, HostOptions, KubeDesk, ProxyConfig,
    SessionPath, account::AccountClient,
};
use rcgen::{CertificateParams, ExtendedKeyUsagePurpose, KeyPair, KeyUsagePurpose, PublicKeyData};
use ring::{digest, signature::Ed25519KeyPair};
use serde_json::{Value, json};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    task::{JoinHandle, JoinSet},
};

const ADMIN: &str = "admin";
const PASSWORD: &str = "test-account-password";

fn local_listener() -> TcpListener {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    listener
}

fn certificate(identity: &Ed25519KeyPair) -> (Arc<rustls::ServerConfig>, Value) {
    // Exercise identity binding with a lifetime beyond Apple's server certificate limit.
    let mut params = CertificateParams::new(vec!["127.0.0.1".into()]).unwrap();
    let now = time::OffsetDateTime::now_utc();
    params.not_before = now - time::Duration::days(1);
    params.not_after = now + time::Duration::days(900);
    params.key_usages = vec![KeyUsagePurpose::DigitalSignature];
    params.extended_key_usages = vec![ExtendedKeyUsagePurpose::ServerAuth];
    let key = KeyPair::generate().unwrap();
    let cert = params.self_signed(&key).unwrap();
    let spki = digest::digest(&digest::SHA256, &key.subject_public_key_info());
    let message = [b"kubedesk-tls-binding-v1\0".as_slice(), spki.as_ref()].concat();
    let binding = json!({
        "spki_sha256": BASE64_STANDARD.encode(spki.as_ref()),
        "signature": BASE64_STANDARD.encode(identity.sign(&message).as_ref()),
    });
    let config = rustls::ServerConfig::builder_with_provider(Arc::new(
        rustls::crypto::ring::default_provider(),
    ))
    .with_safe_default_protocol_versions()
    .unwrap()
    .with_no_client_auth()
    .with_single_cert(
        vec![cert.der().clone()],
        rustls::pki_types::PrivatePkcs8KeyDer::from(key.serialize_der()).into(),
    )
    .unwrap();
    (Arc::new(config), binding)
}

fn serve(listener: TcpListener, tls: RustlsConfig, router: Router) -> JoinHandle<()> {
    tokio::spawn(async move {
        axum_server::from_tcp_rustls(listener, tls)
            .unwrap()
            .serve(router.into_make_service_with_connect_info::<SocketAddr>())
            .await
            .unwrap();
    })
}

async fn connect_proxy(origins: [SocketAddr; 2]) -> (ProxyConfig, JoinHandle<()>) {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let proxy = format!("http://{}", listener.local_addr().unwrap())
        .parse()
        .unwrap();
    let task = tokio::spawn(async move {
        let mut connections = JoinSet::new();
        loop {
            tokio::select! {
                result = listener.accept() => {
                    let (stream, _) = result.unwrap();
                    connections.spawn(async move {
                        let mut client = BufReader::new(stream);
                        let mut line = String::new();
                        client.read_line(&mut line).await.unwrap();
                        let origin = line.split_whitespace().nth(1).unwrap().parse().unwrap();
                        assert!(origins.contains(&origin));
                        loop {
                            line.clear();
                            assert!(client.read_line(&mut line).await.unwrap() > 0);
                            if line == "\r\n" { break; }
                        }
                        let mut upstream = tokio::net::TcpStream::connect(origin).await.unwrap();
                        client.write_all(b"HTTP/1.1 200 Connection Established\r\n\r\n").await.unwrap();
                        let _ = tokio::io::copy_bidirectional(&mut client, &mut upstream).await;
                    });
                }
                result = connections.join_next(), if !connections.is_empty() => {
                    result.unwrap().unwrap();
                }
            }
        }
    });
    (proxy, task)
}

#[test]
fn verified_tls_binding_covers_api_control_and_relay_and_follows_rotation() {
    kd_sdk::run(async {
        let root = tempfile::tempdir().unwrap();
        let discovery_listener = local_listener();
        let discovery_address = discovery_listener.local_addr().unwrap();
        let service_listener = local_listener();
        let service_address = service_listener.local_addr().unwrap();
        let address = format!("https://{discovery_address}");
        let config = kd_server::Config {
            data_dir: root.path().join("server"),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            public_url: address.clone(),
            ..Default::default()
        };
        kd_server::create_admin(&config, ADMIN.into(), PASSWORD.into()).await.unwrap();
        let (identity, _) = kd_server::load_identity(&config.data_dir).unwrap();
        let signer = Ed25519KeyPair::from_seed_unchecked(identity.to_seed().as_ref()).unwrap();
        let server = kd_server::start(config).await.unwrap();
        let (tls, binding) = certificate(&signer);
        let discovery_tls = RustlsConfig::from_config(tls.clone());
        let service_tls = RustlsConfig::from_config(tls);
        let mut info = server.discovery_document();
        info["quic"] = json!("127.0.0.1:1");
        info["ws"] = json!(format!("wss://{service_address}/control/kd/ws"));
        info["api"] = json!(format!("https://{service_address}/control/api"));
        info["relay"]["quic"] = info["quic"].clone();
        info["relay"]["ws"] = json!(format!("wss://{service_address}/relay/kd/ws"));
        info["tls_binding"] = binding;
        let document = Arc::new(RwLock::new(info));
        let served = document.clone();
        let discovery_task = serve(
            discovery_listener,
            discovery_tls.clone(),
            Router::new().route("/.well-known/kubedesk", get(move || async move {
                Json(served.read().unwrap().clone())
            })),
        );
        let service_task = serve(
            service_listener,
            service_tls.clone(),
            Router::new().nest("/control", server.router()).nest("/relay", server.router()),
        );

        let (trust_tx, trust_rx) = std::sync::mpsc::channel();
        let desk = KubeDesk::builder()
            .data_dir(root.path().join("client"))
            .server(&address)
            .on_server_trust(move |trust| trust_tx.send(trust).unwrap())
            .build().unwrap();
        let unpinned = AccountClient::for_desk(&address, root.path().join("unpinned"), &desk).unwrap();
        assert!(matches!(unpinned.start_qr_sign_in().await, Err(Error::Connection(_))));
        let registration = desk.initialize().await.unwrap();
        let notice = trust_rx.try_recv().unwrap();
        assert!(notice.self_signed_tls);
        assert_eq!(notice.fingerprint, server.public_key().fingerprint());
        assert_eq!(notice.address, address);
        assert_eq!(desk.server_public_key().unwrap(), Some(server.public_key().to_bytes()));

        let account = AccountClient::for_desk(&address, root.path().join("account"), &desk).unwrap();
        assert_eq!(account.sign_in(ADMIN, PASSWORD, None).await.unwrap().username, ADMIN);
        let wrong_identity = DeviceIdentity::from_seed([2; 32]);
        let wrong = KubeDesk::builder()
            .data_dir(root.path().join("wrong"))
            .server(&address)
            .server_key(wrong_identity.public_identity().to_bytes())
            .build().unwrap();
        assert!(matches!(wrong.initialize().await, Err(Error::ServerKeyMismatch)));
        let wrong_account = AccountClient::for_desk(&address, root.path().join("wrong-account"), &wrong).unwrap();
        assert!(matches!(wrong_account.start_qr_sign_in().await, Err(Error::ServerKeyMismatch)));

        let (proxy, proxy_task) = connect_proxy([discovery_address, service_address]).await;
        let viewer = KubeDesk::builder()
            .data_dir(root.path().join("viewer"))
            .server(&address)
            .server_key(server.public_key().to_bytes())
            .proxy(proxy.clone())
            .build().unwrap();
        let proxied_account = AccountClient::for_desk(&address, root.path().join("proxied"), &viewer).unwrap();
        assert!(!proxied_account.start_qr_sign_in().await.unwrap().qr_id.is_empty());
        let mut host = desk.host(HostOptions {
            id: Some(registration.device_id.clone()),
            pattern: true,
            approval: Approval::Auto,
            ..Default::default()
        }).await.unwrap();
        let auth: Value = reqwest::Client::builder()
            .use_preconfigured_tls(kd_core::internal::kd_transport::tls::client_config(None).unwrap())
            .no_proxy().build().unwrap()
            .post(format!("http://{}/api/v1/auth/login", server.http_addr))
            .json(&json!({"username": ADMIN, "password": PASSWORD}))
            .send().await.unwrap().error_for_status().unwrap().json().await.unwrap();
        let core = kd_core::Node::new(kd_core::NodeConfig {
            data_dir: Some(root.path().join("core")),
            server: Some(address.clone()),
            server_key: Some(server.public_key().to_bytes()),
            proxy: Some(proxy),
            ..Default::default()
        }).unwrap();
        let core_guest = core.create_guest_link(
            &registration.device_id,
            auth["access_token"].as_str().unwrap(),
            vec!["view".into()],
            60,
        ).await.unwrap();
        assert_eq!(core_guest.device_id, registration.device_id);
        let guest = account.create_guest_link(&registration.device_id, vec!["view".into()], 60).await.unwrap();
        let mut connect = std::pin::pin!(viewer.connect_guest(&guest.guest_link, ConnectOptions {
            path: ConnectionPath::RelayOnly,
            ..Default::default()
        }));
        let mut session = tokio::time::timeout(Duration::from_secs(20), async {
            loop {
                tokio::select! {
                    result = &mut connect => panic!("guest completed before approval: {:?}", result.err()),
                    event = host.next_event() => {
                        if let HostEvent::ConnectionRequest(request) = event.unwrap() {
                            assert!(host.approve(request.request_id, true));
                            break connect.await.unwrap();
                        }
                    }
                }
            }
        }).await.unwrap();
        assert_eq!(session.path(), &SessionPath::RelayWs);
        session.close().await.unwrap();

        // The discovery server still verifies, but the advertised endpoint now has an unrelated leaf.
        let (impostor, _) = certificate(&signer);
        service_tls.reload_from_config(impostor);
        assert!(matches!(account.me().await, Err(Error::Connection(_))));
        assert!(matches!(proxied_account.start_qr_sign_in().await, Err(Error::Proxy(_))));
        let mut pin = kd_rendezvous::ServerPin::Manual(server.public_key());
        let (info, _) = kd_rendezvous::discover_with_pin(&address, &mut pin).await.unwrap();
        let transports = kd_rendezvous::Transports::websocket_only();
        let client = Arc::new(DeviceIdentity::from_seed([3; 32]));
        let control = kd_rendezvous::ControlConnection::connect(info.clone(), client.clone(), transports.clone()).await;
        let relay = kd_rendezvous::relay_bind(&info, &[0; 16], PeerRole::Controller, &client, &transports).await;
        for error in [control.err().unwrap(), relay.err().unwrap()] {
            assert!(matches!(error, kd_rendezvous::Error::Transport(kd_core::internal::kd_transport::Error::WebSocket(message)) if message.contains("certificate")));
        }

        let (rotated, binding) = certificate(&signer);
        document.write().unwrap()["tls_binding"] = binding;
        discovery_tls.reload_from_config(rotated.clone());
        service_tls.reload_from_config(rotated);
        assert_eq!(account.me().await.unwrap().username, ADMIN);
        let (info, _) = kd_rendezvous::discover_with_pin(&address, &mut pin).await.unwrap();
        let control = kd_rendezvous::ControlConnection::connect(info, client, transports).await.unwrap();
        control.disconnect();
        assert!(trust_rx.try_recv().is_err());

        host.stop().await.unwrap();
        discovery_task.abort();
        service_task.abort();
        proxy_task.abort();
        server.shutdown().await.unwrap();
    }).unwrap();
}
