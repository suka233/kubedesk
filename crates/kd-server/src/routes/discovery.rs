use axum::{Json, extract::State};
use std::sync::Arc;

pub(super) async fn get(
    State(state): State<Arc<crate::State>>,
) -> crate::api::Result<Json<crate::Discovery>> {
    Ok(Json(state.current_discovery().await?))
}
