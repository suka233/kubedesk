use std::{net::SocketAddr, sync::Arc, time::Duration};

use kd_testkit::{
    MemoryOptions,
    link_conformance::{self, LinkPair},
    memory_link_pair,
};
use kd_transport::{
    Connector, Listener, Result, Target,
    framed::{MAX_FRAME_SIZE, Role},
    quic::{QuicEndpoint, QuicOptions},
    tcp::{TcpConnector, TcpListener},
    websocket::{WebSocketConnector, from_axum, from_websocket},
};
use tokio::sync::{Mutex, mpsc};

fn loopback() -> SocketAddr {
    "127.0.0.1:0".parse().unwrap()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn memory_conforms() {
    link_conformance::run_all(|| async { memory_link_pair(MemoryOptions::default()) })
        .await
        .unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn delayed_memory_conforms() {
    link_conformance::run_all(|| async {
        memory_link_pair(MemoryOptions {
            one_way_latency: Duration::from_millis(2),
            bandwidth_limit: Some(16 * 1024 * 1024),
            ..Default::default()
        })
    })
    .await
    .unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn tcp_conforms() {
    let listener = TcpListener::bind(loopback()).await.unwrap();
    let target = Target::Tcp(listener.local_addr().unwrap());
    link_conformance::run_all(|| async {
        tokio::try_join!(TcpConnector.connect(&target), listener.accept())
    })
    .await
    .unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn quic_conforms() {
    let a = QuicEndpoint::bind(loopback(), [1; 32], QuicOptions::default()).unwrap();
    let b = QuicEndpoint::bind(loopback(), [2; 32], QuicOptions::default()).unwrap();
    let target = Target::Quic {
        addr: b.local_addr().unwrap(),
        expected_key: b.public_key(),
    };
    link_conformance::run_all(|| async {
        let (a_link, b_link) =
            tokio::try_join!(Connector::connect(&a, &target), Listener::accept(&b))?;
        Ok((a_link, b_link))
    })
    .await
    .unwrap();
}

async fn ws_pair() -> Result<LinkPair> {
    let listener = tokio::net::TcpListener::bind(loopback()).await?;
    let address = listener.local_addr()?;
    let server = async {
        let (stream, peer) = listener.accept().await?;
        let socket = tokio_tungstenite::accept_async_with_config(
            stream,
            Some(
                tokio_tungstenite::tungstenite::protocol::WebSocketConfig::default()
                    .max_message_size(Some(MAX_FRAME_SIZE))
                    .max_frame_size(Some(MAX_FRAME_SIZE)),
            ),
        )
        .await
        .map_err(|error| kd_transport::Error::WebSocket(error.to_string()))?;
        Ok(from_websocket(
            socket,
            Role::Server,
            Some(address),
            Some(peer),
        ))
    };
    let target = Target::WebSocket(format!("http://{address}/link"));
    tokio::try_join!(WebSocketConnector.connect(&target), server)
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn websocket_conforms() {
    link_conformance::run_all(ws_pair).await.unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn axum_adapter_conforms() {
    use axum::{
        Router,
        extract::{ConnectInfo, State, WebSocketUpgrade},
        response::Response,
        routing::get,
    };
    type Pending = mpsc::Sender<Box<dyn kd_transport::Link>>;
    async fn upgrade(
        State((pending, local)): State<(Pending, SocketAddr)>,
        ConnectInfo(peer): ConnectInfo<SocketAddr>,
        upgrade: WebSocketUpgrade,
    ) -> Response {
        upgrade
            .max_message_size(MAX_FRAME_SIZE)
            .max_frame_size(MAX_FRAME_SIZE)
            .on_upgrade(move |socket| async move {
                let _ = pending
                    .send(from_axum(socket, Role::Server, Some(local), Some(peer)))
                    .await;
            })
    }
    let listener = tokio::net::TcpListener::bind(loopback()).await.unwrap();
    let address = listener.local_addr().unwrap();
    let (pending, accepted) = mpsc::channel(8);
    let accepted = Arc::new(Mutex::new(accepted));
    let app = Router::new()
        .route("/link", get(upgrade))
        .with_state((pending, address));
    let server = tokio::spawn(async move {
        axum::serve(
            listener,
            app.into_make_service_with_connect_info::<SocketAddr>(),
        )
        .await
        .unwrap();
    });
    let target = Target::WebSocket(format!("ws://{address}/link"));
    link_conformance::run_all(|| async {
        let client = WebSocketConnector.connect(&target).await?;
        let server = accepted.lock().await.recv().await.expect("upgraded link");
        Ok((client, server))
    })
    .await
    .unwrap();
    server.abort();
}
