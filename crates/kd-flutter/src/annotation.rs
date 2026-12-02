use kd_sdk::{AnnotationPoint, AnnotationStyle, AnnotationTool, FeatureHandle};
use serde::Deserialize;
use serde_json::Value;

use crate::api::BridgeError;

#[derive(Deserialize)]
#[serde(tag = "kind", deny_unknown_fields)]
enum Request {
    #[serde(rename = "annotation_start")]
    Start {
        display_id: u64,
        tool: AnnotationTool,
        rgba: u32,
        width_px: f32,
        fade_after_ms: u32,
        point: AnnotationPoint,
    },
    #[serde(rename = "annotation_points")]
    Points { points: Vec<AnnotationPoint> },
    #[serde(rename = "annotation_end")]
    End,
    #[serde(rename = "annotation_clear")]
    Clear,
    #[serde(rename = "annotation_clear_mine")]
    ClearMine,
    #[serde(rename = "annotation_close")]
    Close,
}

pub(crate) async fn call(handle: &FeatureHandle, payload: Value) -> Result<String, BridgeError> {
    let request = serde_json::from_value(payload)
        .map_err(|error| BridgeError::new("invalid_argument", error.to_string()))?;
    if matches!(request, Request::Clear | Request::ClearMine) {
        let result = if matches!(request, Request::ClearMine) {
            handle.clear_my_annotations().await
        } else {
            handle.clear_annotations().await
        };
        result.map_err(crate::features::failure)?;
        return Ok("null".into());
    }
    let annotation = handle
        .annotation()
        .ok_or_else(|| BridgeError::unsupported("annotations"))?;
    let result = match request {
        Request::Start {
            display_id,
            tool,
            rgba,
            width_px,
            fade_after_ms,
            point,
        } => {
            annotation
                .start(
                    display_id,
                    AnnotationStyle {
                        tool,
                        rgba,
                        width_px,
                        fade_after_ms,
                    },
                    point,
                )
                .await
        }
        Request::Points { points } => annotation.points(points).await,
        Request::End => annotation.end().await,
        Request::Clear | Request::ClearMine => {
            unreachable!("handled before checking drawing capability")
        }
        Request::Close => annotation.close().await,
    };
    result.map_err(|error| match error {
        kd_sdk::FeatureError::Protocol(reason) => BridgeError::new("invalid_argument", reason),
        error => crate::features::failure(error),
    })?;
    Ok("null".into())
}
