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

pub(super) fn event_cursor(path: &Path) -> Result<usize> {
    let events = std::fs::read(path).context("read app view layout events")?;
    Ok(events
        .iter()
        .rposition(|&byte| byte == b'\n')
        .map_or(0, |index| index + 1))
}

pub(super) async fn wait_for_drag_restore(path: &Path, cursor: usize) -> Result<[[f64; 2]; 3]> {
    loop {
        let events = std::fs::read(path).context("read app view layout events")?;
        let recent = events
            .get(cursor..)
            .context("app view layout log was reset")?;
        if let Some(origins) = drag_origins(recent)? {
            return Ok(origins);
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
}

fn drag_origins(events: &[u8]) -> Result<Option<[[f64; 2]; 3]>> {
    let mut press = None;
    let mut movement = None;
    let mut released = false;
    let near = |a: [f64; 2], b: [f64; 2]| a.into_iter().zip(b).all(|(a, b)| (a - b).abs() <= 1.0);
    for line in events
        .split_inclusive(|&byte| byte == b'\n')
        .take_while(|line| line.ends_with(b"\n"))
    {
        let record: serde_json::Value = serde_json::from_slice(line)?;
        let Some(window) = record["window"]
            .as_str()
            .filter(|window| !window.is_empty())
        else {
            continue;
        };
        let origin = |x: &str, y: &str| Some([record[x].as_f64()?, record[y].as_f64()?]);
        match (record["event"].as_str(), record["type"].as_u64(), &press) {
            (Some("mouse"), Some(1), _) => {
                press = origin("window_x", "window_y").map(|point| (window.to_owned(), point));
                movement = None;
                released = false;
            }
            (Some("mouse"), Some(2), Some((target, start))) if window == target => {
                released = true;
                if let (Some(moved), Some(end)) = (movement, origin("window_x", "window_y"))
                    && near(*start, end)
                {
                    return Ok(Some([*start, moved, end]));
                }
            }
            (Some("window_moved"), _, Some((target, start))) if window == target => {
                if let Some(point) = origin("x", "y") {
                    if !released && !near(*start, point) {
                        movement = Some(point);
                    } else if released
                        && let Some(moved) = movement
                        && near(*start, point)
                    {
                        return Ok(Some([*start, moved, point]));
                    }
                }
            }
            _ => {}
        }
    }
    Ok(None)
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
    fn drag_requires_native_movement_and_a_return_to_the_press_origin() {
        let mut events = br#"{"event":"window_moved","window":"custom","x":9,"y":12}
{"event":"mouse","window":"custom","type":1,"window_x":9,"window_y":12}
{"event":"window_moved","window":"other","x":33,"y":44}
{"event":"mouse","window":"custom","type":2,"window_x":9,"window_y":12}
"#
        .to_vec();
        assert_eq!(drag_origins(&events).unwrap(), None);
        events.extend_from_slice(
            br#"{"event":"mouse","window":"custom","type":1,"window_x":9,"window_y":12}
{"event":"window_moved","window":"custom","x":33,"y":44}
{"event":"mouse","window":"custom","type":2,"window_x":33,"window_y":44}
{"event":"window_moved","window":"other","x":9,"y":12}
{"event":"window_moved","window":"custom","x":9.5,"y":12}"#,
        );
        assert_eq!(drag_origins(&events).unwrap(), None);
        events.push(b'\n');
        assert_eq!(
            drag_origins(&events).unwrap(),
            Some([[9., 12.], [33., 44.], [9.5, 12.]])
        );
    }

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
