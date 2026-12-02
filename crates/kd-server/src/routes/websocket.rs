use axum::{
    extract::{ConnectInfo, State, WebSocketUpgrade},
    http::HeaderMap,
    response::Response,
};
use kd_transport::{framed::Role, websocket::from_axum};
use std::{net::SocketAddr, sync::Arc};

use crate::client_address::{ClientAddress, ControlAddress};

pub(super) async fn upgrade(
    State(state): State<Arc<crate::State>>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    ws: WebSocketUpgrade,
) -> Response {
    let ip = state
        .platform
        .as_ref()
        .and_then(|_| ClientAddress::resolve(Some(peer.ip()), &headers, &state.config).ip);
    ws.max_message_size(1024 * 1024)
        .max_frame_size(1024 * 1024)
        .on_upgrade(move |socket| async move {
            let link = Arc::from(from_axum(
                socket,
                Role::Server,
                Some(state.http_addr),
                Some(peer),
            ));
            crate::control::serve(state, link, None, ControlAddress::WebSocket(ip)).await;
        })
}
