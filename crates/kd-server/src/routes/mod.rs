use std::{net::SocketAddr, sync::Arc};

use axum::{
    Router,
    body::{Body, HttpBody},
    extract::{ConnectInfo, Request, State as AxumState},
    http::{HeaderValue, Method, StatusCode, header},
    middleware::{self, Next},
    response::Response,
    routing::get,
};
use tower_http::services::{ServeDir, ServeFile};

use crate::{State, client_address::ClientAddress};

mod api;
mod discovery;
mod guest;
mod websocket;

pub(crate) fn router(state: Arc<State>) -> Router {
    let mut router = Router::new()
        .route("/.well-known/kubedesk", get(discovery::get))
        .route("/g/{code}", get(guest::landing))
        .route("/kd/ws", get(websocket::upgrade))
        .route("/healthz", get(|| async { "ok\n" }))
        .nest("/api", api::router(&state));
    if let Some(root) = &state.config.web_root {
        for name in ["admin", "web"] {
            let directory = root.join(name);
            if directory.join("index.html").is_file() {
                router = router.nest_service(
                    &format!("/{name}"),
                    ServeDir::new(&directory)
                        .fallback(ServeFile::new(directory.join("index.html"))),
                );
            }
        }
    }
    router
        .layer(middleware::from_fn_with_state(state.clone(), security))
        .with_state(state)
}

async fn security(
    AxumState(state): AxumState<Arc<State>>,
    mut request: Request,
    next: Next,
) -> Response {
    use axum::response::IntoResponse;
    let is_api = request.uri().path().starts_with("/api/");
    let is_guest = request.uri().path().starts_with("/g/");
    let is_head = request.method() == Method::HEAD;
    if is_api {
        let peer = request
            .extensions()
            .get::<ConnectInfo<SocketAddr>>()
            .map(|peer| peer.0.ip());
        let client = ClientAddress::resolve(peer, request.headers(), &state.config);
        request.extensions_mut().insert(client);
    }
    let mut response = next.run(request).await;
    if is_api
        && response.status().is_client_error()
        && !response
            .headers()
            .get(header::CONTENT_TYPE)
            .is_some_and(|v| v.as_bytes().starts_with(b"application/json"))
    {
        let status = response.status();
        let allow = response.headers_mut().remove(header::ALLOW);
        let code = match status {
            StatusCode::NOT_FOUND => "not_found",
            StatusCode::METHOD_NOT_ALLOWED => "method_not_allowed",
            StatusCode::PAYLOAD_TOO_LARGE => "payload_too_large",
            _ => "invalid_request",
        };
        response = crate::api::Error::new(
            status,
            code,
            status.canonical_reason().unwrap_or("Invalid request"),
        )
        .into_response();
        if let Some(allow) = allow {
            response.headers_mut().insert(header::ALLOW, allow);
        }
        if is_head {
            if let Some(length) = response.body().size_hint().exact() {
                response
                    .headers_mut()
                    .insert(header::CONTENT_LENGTH, HeaderValue::from(length));
            }
            *response.body_mut() = Body::empty();
        }
    }
    let public = state.server_settings.read().await.public_url.clone();
    let socket = public
        .replacen("https://", "wss://", 1)
        .replacen("http://", "ws://", 1);
    let policy = format!(
        "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self' {socket}; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'"
    );
    let headers = response.headers_mut();
    if let Ok(value) = HeaderValue::from_str(&policy) {
        headers
            .entry(header::CONTENT_SECURITY_POLICY)
            .or_insert(value);
    }
    headers.insert(
        "x-content-type-options",
        HeaderValue::from_static("nosniff"),
    );
    headers.insert("x-frame-options", HeaderValue::from_static("DENY"));
    headers.insert("referrer-policy", HeaderValue::from_static("no-referrer"));
    headers.insert(
        "permissions-policy",
        HeaderValue::from_static("camera=(), microphone=(), geolocation=()"),
    );
    if public.starts_with("https://") {
        headers.insert(
            "strict-transport-security",
            HeaderValue::from_static("max-age=31536000"),
        );
    }
    if is_api || is_guest {
        headers.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    }
    response
}
