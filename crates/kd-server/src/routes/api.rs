use crate::State;
use axum::{
    Router, middleware,
    routing::{any_service, delete, get, patch, post},
};
use std::sync::Arc;

pub(super) fn router(state: &Arc<State>) -> Router<Arc<State>> {
    use crate::api::{
        accounts as a, activity as e, auth as b, catalog as c, devices as d, integrations as i,
        policy as p,
    };
    let gate = middleware::from_fn_with_state(state.clone(), b::admin_gate);
    let admin_only = [
        ("/users", get(a::list).post(a::create)),
        (
            "/users/{id}",
            get(a::get).patch(a::update).delete(a::remove),
        ),
        ("/devices/{id}/approve", post(d::approve)),
        ("/devices/{id}/disconnect", post(d::disconnect)),
        (
            "/groups/{id}",
            patch(c::update_group).delete(c::remove_group),
        ),
        ("/policies/global", get(p::get_global).put(p::put_global)),
        (
            "/policies/groups/{id}",
            get(p::get_group).put(p::put_group).delete(p::delete_group),
        ),
        ("/sessions/{id}/terminate", post(e::terminate)),
        ("/webhooks", get(i::webhooks).post(i::create_webhook)),
        ("/webhooks/{id}", delete(i::remove_webhook)),
        ("/agent-tokens", get(i::agents).post(i::create_agent)),
        ("/agent-tokens/{id}", delete(i::remove_agent)),
        ("/settings", get(i::get_settings).put(i::put_settings)),
        ("/login-logs", get(b::login_logs)),
        ("/login-logs/export", get(b::login_logs_export)),
    ]
    .into_iter()
    .fold(Router::new(), |router, (path, methods)| {
        // Check access before the method router can advertise its Allow header.
        router.route(path, any_service(methods.with_state(state.clone())))
    })
    .layer(gate.clone());
    Router::new().nest(
        "/v1",
        Router::new()
            .route("/setup/status", get(b::setup_status))
            .route("/server/info", get(a::info))
            .route("/auth/login", post(b::login))
            .route("/auth/login-link", post(b::login_link))
            .route("/auth/captcha", get(b::get_captcha))
            .route("/auth/login-history", get(b::login_history))
            .route(
                "/auth/login/unlock",
                any_service(post(b::unlock_login).with_state(state.clone())).layer(
                    middleware::from_fn_with_state(state.clone(), b::login_unlock_gate),
                ),
            )
            .route("/auth/refresh", post(b::refresh))
            .route("/auth/logout", post(b::logout))
            .route("/auth/me", get(b::me))
            .route("/auth/admin-login-mode", get(b::admin_login_mode))
            .route("/auth/totp/setup", post(b::totp_setup))
            .route("/auth/totp/enable", post(b::totp_enable))
            .route("/auth/totp/disable", post(b::totp_disable))
            .route("/auth/qr/start", post(b::qr_start))
            .route("/auth/qr/{id}", get(b::qr_poll))
            .route("/auth/qr/{id}/approve", post(b::qr_approve))
            .route("/devices", get(d::list))
            .route(
                "/devices/{id}",
                get(d::get)
                    .patch(d::update)
                    .merge(delete(d::remove).route_layer(gate.clone())),
            )
            .route("/devices/{id}/claim", post(d::claim))
            .route("/devices/{id}/release", post(d::release))
            .route(
                "/groups",
                get(c::groups).merge(post(c::create_group).route_layer(gate)),
            )
            .route("/tags", get(c::used_tags))
            .route("/address-books", get(c::books).post(c::create_book))
            .route(
                "/address-books/{id}",
                patch(c::update_book).delete(c::remove_book),
            )
            .route(
                "/address-books/{id}/entries",
                get(c::entries).post(c::create_entry),
            )
            .route(
                "/address-books/{id}/entries/{entry_id}",
                patch(c::update_entry).delete(c::remove_entry),
            )
            .route("/sessions", get(e::sessions))
            .route("/audit", get(e::audit))
            .route("/audit/export", get(e::export))
            .route("/stats", get(e::stats))
            .route("/integrations/sessions", post(i::create_code))
            .route("/integrations/sessions/{code}", get(i::resolve_guest))
            .route("/integrations/presence", get(i::presence))
            .merge(admin_only)
            .fallback(|| async { crate::api::Error::route_not_found() })
            .layer(axum::extract::DefaultBodyLimit::max(64 * 1024)),
    )
}
