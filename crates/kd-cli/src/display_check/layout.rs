use std::{collections::HashMap, path::Path, time::Duration};

use anyhow::{Context, Result};
use serde::Deserialize;

#[derive(Deserialize)]
struct Layout {
    targets: HashMap<String, Point>,
    display: Option<Display>,
}

#[derive(Deserialize)]
struct Point {
    x: f64,
    y: f64,
}

#[derive(Deserialize)]
struct Display {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
    scale: f64,
}

pub(super) async fn click_point(
    path: &Path,
    control: &str,
    display_size: Option<(u32, u32)>,
) -> Result<[i32; 2]> {
    tokio::time::timeout(Duration::from_secs(1), async {
        loop {
            let events = std::fs::read(path).context("read app view layout events")?;
            if let Some(point) = latest_point(&events, control, display_size)? {
                return Ok(point);
            }
            tokio::time::sleep(Duration::from_millis(25)).await;
        }
    })
    .await
    .with_context(|| format!("no current layout for app view control {control:?}"))?
}

pub(super) async fn wait_for_editor_text(path: &Path, text: &str) -> Result<()> {
    loop {
        let events = std::fs::read(path).context("read app view editor events")?;
        for line in events.rsplit(|&byte| byte == b'\n').skip(1) {
            let record: serde_json::Value = serde_json::from_slice(line)?;
            if record["event"] == "committed_text" {
                if record["value"] == text {
                    return Ok(());
                }
                break;
            }
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
}

fn latest_point(
    events: &[u8],
    control: &str,
    display_size: Option<(u32, u32)>,
) -> Result<Option<[i32; 2]>> {
    // The writer can be appending a record while we read. Only complete lines count.
    for line in events.rsplit(|&byte| byte == b'\n').skip(1) {
        let record: serde_json::Value = serde_json::from_slice(line)?;
        if record["event"] != "layout" {
            continue;
        }
        let layout: Layout = serde_json::from_value(record)?;
        let Some(display) = layout.display else {
            return Ok(None);
        };
        let point = layout
            .targets
            .get(control)
            .with_context(|| format!("layout has no control {control:?}"))?;
        let (x, y) = if let Some((width, height)) = display_size {
            let actual_size = (
                display.width * display.scale,
                display.height * display.scale,
            );
            if (actual_size.0.round() as u32, actual_size.1.round() as u32) != (width, height) {
                return Ok(None);
            }
            (point.x + display.x, point.y + display.y)
        } else {
            (point.x, point.y)
        };
        return Ok(Some([
            (x * display.scale).round() as i32,
            (y * display.scale).round() as i32,
        ]));
    }
    Ok(None)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_new_control_centers_and_ignores_an_incomplete_append() {
        let mut events = br#"{"event":"ready","targets":{"second":{"x":477,"y":68}}}
{"event":"layout","targets":{"second":{"x":480,"y":68}},"display":{"x":0,"y":30,"width":1280,"height":800,"scale":1}}
"#
        .to_vec();
        assert_eq!(
            latest_point(&events, "second", None).unwrap(),
            Some([480, 68])
        );

        events.extend_from_slice(br#"{"event":"layout","targets":{"second":{"x":537,"y":68}},"display":{"x":0,"y":30,"width":1280,"height":800,"scale":1}}
{"event":"mouse"}
{"event":"lay"#);
        assert_eq!(
            latest_point(&events, "second", None).unwrap(),
            Some([537, 68])
        );
    }

    #[test]
    fn single_display_click_uses_the_current_screen_offset_and_scale() {
        let events = br#"{"event":"layout","targets":{"editor":{"x":340,"y":272}},"display":{"x":0,"y":0,"width":1728,"height":1117,"scale":2}}
{"event":"layout","targets":{"editor":{"x":200,"y":144}},"display":{"x":4,"y":30,"width":400,"height":300,"scale":2}}
"#;
        assert_eq!(
            latest_point(events, "editor", Some((800, 600))).unwrap(),
            Some([408, 348])
        );
        assert_eq!(
            latest_point(events, "editor", None).unwrap(),
            Some([400, 288])
        );
        assert_eq!(
            latest_point(events, "editor", Some((3456, 2234))).unwrap(),
            None
        );
        assert_eq!(
            latest_point(b"{\"event\":\"ready\"}\n", "editor", None).unwrap(),
            None
        );
    }
}
