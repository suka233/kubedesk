use super::{Monitor, Tool, scene::Stroke};
use std::{collections::HashMap, sync::Arc, time::Instant};
use tiny_skia::{
    Color, FillRule, LineCap, LineJoin, Paint, PathBuilder, Pixmap, Stroke as Outline, Transform,
};

type Signature = (u64, usize, u8);

#[derive(Default)]
pub(super) struct Renderer(HashMap<String, Canvas>);

struct Canvas {
    monitor: Monitor,
    signature: Vec<Signature>,
    prefix: Vec<Signature>,
    base: Option<Pixmap>,
}

impl Renderer {
    pub fn retain(&mut self, keep: impl Fn(&str) -> bool) {
        self.0.retain(|id, _| keep(id));
    }

    pub fn draw(
        &mut self,
        monitor: &Monitor,
        strokes: &[&Stroke],
        now: Instant,
    ) -> Option<Arc<Pixmap>> {
        let canvas = self.0.entry(monitor.id.clone()).or_insert_with(|| Canvas {
            monitor: monitor.clone(),
            signature: Vec::new(),
            prefix: Vec::new(),
            base: None,
        });
        let signature: Vec<_> = strokes
            .iter()
            .map(|s| (s.id, s.points.len(), s.opacity(now)))
            .collect();
        if canvas.monitor != *monitor {
            canvas.monitor = monitor.clone();
            canvas.signature.clear();
            canvas.prefix.clear();
            canvas.base = None;
        }
        let prefix = strokes
            .iter()
            .take_while(|stroke| stroke.permanent())
            .count();
        if prefix > 0 {
            let base = if let Some(existing) = &mut canvas.base {
                existing
            } else {
                canvas
                    .base
                    .insert(Pixmap::new(monitor.width, monitor.height)?)
            };
            if !signature[..prefix].starts_with(&canvas.prefix) {
                base.fill(Color::TRANSPARENT);
                canvas.prefix.clear();
            }
            for stroke in &strokes[canvas.prefix.len()..prefix] {
                paint(base, stroke, 255);
            }
            canvas.prefix.clear();
            canvas.prefix.extend_from_slice(&signature[..prefix]);
        } else {
            canvas.base = None;
            canvas.prefix.clear();
        }
        if signature == canvas.signature {
            return None;
        }
        let mut frame = if let Some(base) = &canvas.base {
            base.clone()
        } else {
            Pixmap::new(monitor.width, monitor.height)?
        };
        for (stroke, (_, _, opacity)) in strokes[prefix..].iter().zip(&signature[prefix..]) {
            paint(&mut frame, stroke, *opacity);
        }
        canvas.signature = signature;
        Some(Arc::new(frame))
    }
}

fn paint(pixmap: &mut Pixmap, stroke: &Stroke, opacity: u8) {
    let mut color = stroke.style.rgba.to_be_bytes();
    if cfg!(windows) {
        // Win32 DIB sections use premultiplied BGRA.
        color.swap(0, 2);
    }
    if stroke.style.tool == Tool::Highlighter {
        color[3] = ((u16::from(color[3]) * 96) / 255) as u8;
    }
    let alpha = ((u16::from(color[3]) * u16::from(opacity)) / 255) as u8;
    let mut paint = Paint::default();
    paint.set_color_rgba8(color[0], color[1], color[2], alpha);
    let outline = Outline {
        width: stroke.style.width_px,
        line_cap: LineCap::Round,
        line_join: LineJoin::Round,
        ..Default::default()
    };
    let mut line = PathBuilder::new();
    let mut dots = PathBuilder::new();
    for points in stroke.lines() {
        let first = points[0];
        if points.iter().all(|point| *point == first) {
            dots.push_circle(first.x, first.y, outline.width * 0.5);
            continue;
        }
        line.move_to(first.x, first.y);
        if matches!(stroke.style.tool, Tool::Pen | Tool::Highlighter) {
            for pair in points[1..].windows(2) {
                line.quad_to(
                    pair[0].x,
                    pair[0].y,
                    (pair[0].x + pair[1].x) * 0.5,
                    (pair[0].y + pair[1].y) * 0.5,
                );
            }
            let last = points[points.len() - 1];
            line.line_to(last.x, last.y);
        } else {
            for point in &points[1..] {
                line.line_to(point.x, point.y);
            }
        }
    }
    if let Some(path) = dots.finish() {
        pixmap.fill_path(
            &path,
            &paint,
            FillRule::Winding,
            Transform::identity(),
            None,
        );
    }
    if let Some(path) = line.finish() {
        pixmap.stroke_path(&path, &paint, &outline, Transform::identity(), None);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::annotation::{Point, Style, Update, scene::Scene};

    #[test]
    fn caches_hundreds_of_strokes_and_rebuilds_after_removal() {
        let monitor = Monitor {
            id: "display".into(),
            width: 160,
            height: 100,
            x: -160,
            y: 0,
            logical_x: -80.0,
            logical_y: 0.0,
            scale: 2.0,
        };
        let now = Instant::now();
        let mut scene = Scene::default();
        let mut renderer = Renderer::default();
        for index in 0..400 {
            let owner = if index == 0 { 1 } else { 2 };
            scene.apply(
                Update::Start {
                    owner,
                    monitor: monitor.clone(),
                    style: Style {
                        tool: Tool::Highlighter,
                        rgba: 0xff0000ff,
                        width_px: 4.0,
                        fade_after_ms: 0,
                    },
                    point: Point {
                        x: if owner == 1 { 0.25 } else { 0.75 },
                        y: 0.5,
                    },
                },
                now,
            );
            scene.apply(Update::End { owner }, now);
        }
        let (strokes, _) = scene.snapshot(now);
        let first = renderer
            .draw(&monitor, &strokes.iter().collect::<Vec<_>>(), now)
            .unwrap();
        assert_eq!(first.pixel(40, 50).unwrap().alpha(), 96);
        assert!(
            renderer
                .draw(&monitor, &strokes.iter().collect::<Vec<_>>(), now)
                .is_none()
        );
        scene.apply(Update::Remove { owner: 1 }, now);
        let (strokes, _) = scene.snapshot(now);
        let next = renderer
            .draw(&monitor, &strokes.iter().collect::<Vec<_>>(), now)
            .unwrap();
        assert_eq!(next.pixel(40, 50).unwrap().alpha(), 0);
        assert!(next.pixel(120, 50).unwrap().alpha() > 0);
        renderer.retain(|_| false);
        assert!(renderer.0.is_empty());
    }
}
