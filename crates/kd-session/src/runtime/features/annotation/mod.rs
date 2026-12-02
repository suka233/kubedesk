mod controller;
mod host;
mod ink;

pub use controller::AnnotationSender;
pub(super) use controller::Controller;
pub use host::AnnotationHost;
pub(super) use host::HostSession;
pub use ink::{AnnotationReader, AnnotationStroke, AnnotationSubscription, AnnotationUpdate};

pub use kd_assist::annotation::{
    Point as AnnotationPoint, Style as AnnotationStyle, Tool as AnnotationTool,
};

use crate::{Error, Result};
use kd_proto::v1::{self as wire, ChannelKind, Feature, Hello, annotation::Action};
use serde::{Deserialize, Serialize};

const BATCH_LIMIT: usize = 64;
const MAX_FADE_MS: u32 = 60_000;

/// A replacement snapshot of a session's whiteboard state.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct AnnotationStatus {
    /// Both peers negotiated annotation.
    pub supported: bool,
    /// The controller may send strokes.
    pub available: bool,
    /// This controller has annotated since the last clear (host side).
    pub active: bool,
    /// The host closed annotation for this connection.
    pub closed: bool,
    /// The available desktop's annotation ink is included in video capture.
    #[serde(default)]
    pub ink_in_video: bool,
    /// A change invalidates local ink and pending gestures.
    pub revision: u64,
}

/// Advertises annotation for a peer that has a renderer or can send strokes.
pub fn advertise_annotation(hello: &mut Hello) {
    advertise_annotation_view(hello);
    if let Some(caps) = &mut hello.capabilities
        && !caps.features.contains(&(Feature::Annotation as i32))
    {
        caps.features.push(Feature::Annotation as i32);
    }
}

/// Advertises ink reception without requesting the ability to draw.
pub fn advertise_annotation_view(hello: &mut Hello) {
    if let Some(caps) = &mut hello.capabilities {
        if !caps.channels.contains(&(ChannelKind::Annotation as i32)) {
            caps.channels.push(ChannelKind::Annotation as i32);
        }
        if !caps.features.contains(&(Feature::SharedAnnotation as i32)) {
            caps.features.push(Feature::SharedAnnotation as i32);
        }
    }
}

pub(super) fn shared(caps: &kd_proto::NegotiatedCapabilities) -> bool {
    super::super::collaboration::negotiated(caps)
        && caps.channels.contains(&ChannelKind::Annotation)
        && caps.features.contains(&Feature::SharedAnnotation)
}

fn decode_point(point: wire::AnnotationPoint) -> Result<AnnotationPoint> {
    let valid = |n: f32| (0.0..=1.0).contains(&n);
    if !valid(point.x) || !valid(point.y) {
        return Err(Error::Protocol("invalid annotation coordinates"));
    }
    Ok(AnnotationPoint {
        x: point.x,
        y: point.y,
    })
}

fn decode_start(start: wire::AnnotationStart) -> Result<(u64, AnnotationStyle, AnnotationPoint)> {
    let tool = match wire::AnnotationTool::try_from(start.tool) {
        Ok(wire::AnnotationTool::Pen) => AnnotationTool::Pen,
        Ok(wire::AnnotationTool::Highlighter) => AnnotationTool::Highlighter,
        Ok(wire::AnnotationTool::Arrow) => AnnotationTool::Arrow,
        Ok(wire::AnnotationTool::Rectangle) => AnnotationTool::Rectangle,
        Ok(wire::AnnotationTool::Eraser) => AnnotationTool::Eraser,
        _ => return Err(Error::Protocol("unknown annotation tool")),
    };
    if start.display_id == 0
        || !(1.0..=128.0).contains(&start.width_px)
        || start.fade_after_ms > MAX_FADE_MS
    {
        return Err(Error::Protocol("invalid annotation stroke style"));
    }
    let point = start
        .point
        .ok_or(Error::Protocol("missing annotation start point"))?;
    Ok((
        start.display_id,
        AnnotationStyle {
            tool,
            rgba: start.rgba,
            width_px: start.width_px,
            fade_after_ms: start.fade_after_ms,
        },
        decode_point(point)?,
    ))
}

fn encode_point(point: AnnotationPoint) -> wire::AnnotationPoint {
    wire::AnnotationPoint {
        x: point.x,
        y: point.y,
    }
}

fn encode_start(
    display_id: u64,
    style: AnnotationStyle,
    point: AnnotationPoint,
) -> wire::AnnotationStart {
    let tool = match style.tool {
        AnnotationTool::Pen => wire::AnnotationTool::Pen,
        AnnotationTool::Highlighter => wire::AnnotationTool::Highlighter,
        AnnotationTool::Arrow => wire::AnnotationTool::Arrow,
        AnnotationTool::Rectangle => wire::AnnotationTool::Rectangle,
        AnnotationTool::Eraser => wire::AnnotationTool::Eraser,
    };
    wire::AnnotationStart {
        display_id,
        tool: tool as i32,
        rgba: style.rgba,
        width_px: style.width_px,
        fade_after_ms: style.fade_after_ms,
        point: Some(encode_point(point)),
    }
}

fn packet(revision: u64, action: Action) -> wire::SessionMessage {
    super::message(wire::session_message::Payload::Annotation(
        wire::Annotation {
            revision,
            action: Some(action),
        },
    ))
}
