use super::{Monitor, Point, Style, Tool, Update};
use std::{
    collections::{HashMap, HashSet},
    f32::consts::FRAC_PI_6,
    sync::Arc,
    time::{Duration, Instant},
};

const MAX_STROKES: usize = 512;
const MAX_POINTS: usize = 4096;
const FADE: Duration = Duration::from_millis(400);

#[derive(Clone)]
pub(super) struct Stroke {
    pub id: u64,
    stroke_id: u64,
    owner: u64,
    pub monitor: Monitor,
    pub style: Style,
    pub points: Arc<Vec<Point>>,
    ended: Option<Instant>,
    bounds: Bounds,
}

impl Stroke {
    #[cfg(any(windows, target_os = "macos", test))]
    pub fn permanent(&self) -> bool {
        self.ended.is_some() && self.style.fade_after_ms == 0
    }

    pub fn opacity(&self, now: Instant) -> u8 {
        let Some(ended) = self.ended.filter(|_| self.style.fade_after_ms != 0) else {
            return 255;
        };
        let delay = Duration::from_millis(u64::from(self.style.fade_after_ms));
        let fading = now.saturating_duration_since(ended).saturating_sub(delay);
        let remaining = FADE.saturating_sub(fading);
        (remaining.as_secs_f32() / FADE.as_secs_f32() * 255.0).round() as u8
    }

    pub fn lines(&self) -> Vec<Vec<Point>> {
        let monitor = &self.monitor;
        let first = pixels(monitor, self.points[0]);
        let last = pixels(monitor, self.points[self.points.len() - 1]);
        match self.style.tool {
            Tool::Pen | Tool::Highlighter => {
                vec![self.points.iter().map(|&p| pixels(monitor, p)).collect()]
            }
            Tool::Rectangle => vec![vec![
                first,
                Point {
                    x: last.x,
                    y: first.y,
                },
                last,
                Point {
                    x: first.x,
                    y: last.y,
                },
                first,
            ]],
            Tool::Arrow => {
                let dx = last.x - first.x;
                let dy = last.y - first.y;
                let distance = dx.hypot(dy);
                if distance <= f32::EPSILON {
                    return vec![vec![first]];
                }
                let angle = dy.atan2(dx);
                let size = (self.style.width_px * 4.0).max(12.0).min(distance * 0.55);
                let wing = |angle: f32| Point {
                    x: last.x - size * angle.cos(),
                    y: last.y - size * angle.sin(),
                };
                vec![
                    vec![first, last],
                    vec![wing(angle - FRAC_PI_6), last, wing(angle + FRAC_PI_6)],
                ]
            }
            Tool::Eraser => unreachable!("erasers have no ink"),
        }
    }
}

#[derive(Clone, Copy)]
struct Bounds {
    min: Point,
    max: Point,
}

impl Bounds {
    fn between(a: Point, b: Point) -> Self {
        let mut bounds = Self { min: a, max: a };
        bounds.include(b);
        bounds
    }

    fn include(&mut self, point: Point) {
        self.min.x = self.min.x.min(point.x);
        self.min.y = self.min.y.min(point.y);
        self.max.x = self.max.x.max(point.x);
        self.max.y = self.max.y.max(point.y);
    }

    fn overlaps(self, other: Self, margin: f32) -> bool {
        self.min.x <= other.max.x + margin
            && self.max.x >= other.min.x - margin
            && self.min.y <= other.max.y + margin
            && self.max.y >= other.min.y - margin
    }
}

enum Gesture {
    Ink(u64),
    Erase {
        id: u64,
        monitor: Monitor,
        previous: Point,
        width: f32,
    },
}

/// The bounded annotations currently on one desktop.
#[derive(Default)]
pub struct Scene {
    ink: Vec<Stroke>,
    active: HashMap<u64, Gesture>,
    next: u64,
}

/// One visible stroke, with an identity that stays stable as the shape changes.
pub struct VisibleStroke {
    pub id: u64,
    pub owner: u64,
    pub monitor: Monitor,
    pub style: Style,
    pub points: Arc<Vec<Point>>,
    pub ended_ago_ms: Option<u32>,
}

impl Scene {
    /// Applies a gesture or display change and returns any individually removed ink.
    pub fn apply(&mut self, update: Update, now: Instant) -> Vec<u64> {
        let mut removed = Vec::new();
        match update {
            Update::Start {
                owner,
                monitor,
                style,
                point,
            } => {
                self.end(owner, now);
                self.prune(now);
                self.next += 1;
                if style.tool == Tool::Eraser {
                    self.erase(&monitor, point, point, style.width_px, &mut removed);
                    self.active.insert(
                        owner,
                        Gesture::Erase {
                            id: self.next,
                            monitor,
                            previous: point,
                            width: style.width_px,
                        },
                    );
                    return removed;
                }
                if self.ink.len() == MAX_STROKES {
                    removed.push(self.ink.remove(0).stroke_id);
                }
                let pixel = pixels(&monitor, point);
                self.ink.push(Stroke {
                    id: self.next,
                    stroke_id: self.next,
                    owner,
                    monitor,
                    style,
                    points: Arc::new(vec![point]),
                    ended: None,
                    bounds: Bounds::between(pixel, pixel),
                });
                self.active.insert(owner, Gesture::Ink(self.next));
            }
            Update::Points { owner, points } => match self.active.remove(&owner) {
                Some(Gesture::Ink(id)) => {
                    if let Some(stroke) = self.ink.iter_mut().find(|stroke| stroke.id == id) {
                        let incoming = Arc::make_mut(&mut stroke.points);
                        if matches!(stroke.style.tool, Tool::Arrow | Tool::Rectangle) {
                            if let Some(last) = points.last() {
                                incoming.truncate(1);
                                incoming.push(*last);
                                stroke.bounds = Bounds::between(
                                    pixels(&stroke.monitor, incoming[0]),
                                    pixels(&stroke.monitor, *last),
                                );
                                // Give moving endpoints a new render identity.
                                self.next += 1;
                                stroke.id = self.next;
                            }
                        } else {
                            for point in points.into_iter().take(MAX_POINTS - incoming.len()) {
                                stroke.bounds.include(pixels(&stroke.monitor, point));
                                incoming.push(point);
                            }
                        }
                        self.active.insert(owner, Gesture::Ink(stroke.id));
                    }
                }
                Some(Gesture::Erase {
                    id,
                    monitor,
                    mut previous,
                    width,
                }) => {
                    for point in points {
                        self.erase(&monitor, previous, point, width, &mut removed);
                        previous = point;
                    }
                    self.active.insert(
                        owner,
                        Gesture::Erase {
                            id,
                            monitor,
                            previous,
                            width,
                        },
                    );
                }
                None => {}
            },
            Update::End { owner } => self.end(owner, now),
            Update::Remove { owner } => {
                self.active.remove(&owner);
                self.ink.retain(|stroke| stroke.owner != owner);
            }
            Update::Clear => {
                self.active.clear();
                self.ink.clear();
            }
            Update::Displays(monitors) => {
                let keep = |old: &Monitor| monitors.iter().any(|monitor| monitor == old);
                self.ink.retain(|stroke| {
                    let visible = keep(&stroke.monitor);
                    if !visible {
                        removed.push(stroke.stroke_id);
                    }
                    visible
                });
                let live = self
                    .ink
                    .iter()
                    .map(|stroke| stroke.id)
                    .collect::<HashSet<_>>();
                self.active.retain(|_, gesture| match gesture {
                    Gesture::Ink(id) => live.contains(id),
                    Gesture::Erase { monitor, .. } => keep(monitor),
                });
            }
        }
        removed
    }

    /// Returns the current gesture ID, including for an eraser.
    pub fn gesture(&self, owner: u64) -> Option<u64> {
        match self.active.get(&owner)? {
            Gesture::Ink(id) => self
                .ink
                .iter()
                .find(|stroke| stroke.id == *id)
                .map(|stroke| stroke.stroke_id),
            Gesture::Erase { id, .. } => Some(*id),
        }
    }

    /// Copies the metadata and shares the samples of ink that is still on screen.
    pub fn visible(&mut self, now: Instant) -> Vec<VisibleStroke> {
        self.prune(now);
        self.ink
            .iter()
            .map(|stroke| VisibleStroke {
                id: stroke.stroke_id,
                owner: stroke.owner,
                monitor: stroke.monitor.clone(),
                style: stroke.style,
                points: stroke.points.clone(),
                ended_ago_ms: stroke.ended.map(|ended| {
                    now.saturating_duration_since(ended)
                        .as_millis()
                        .min(u128::from(u32::MAX)) as u32
                }),
            })
            .collect()
    }

    fn prune(&mut self, now: Instant) {
        self.ink.retain(|stroke| stroke.opacity(now) != 0);
    }

    #[cfg(any(windows, target_os = "macos", test))]
    pub(super) fn snapshot(&mut self, now: Instant) -> (Vec<Stroke>, bool) {
        self.prune(now);
        let fading = self
            .ink
            .iter()
            .any(|s| s.ended.is_some() && s.style.fade_after_ms != 0);
        (self.ink.clone(), fading)
    }

    fn end(&mut self, owner: u64, now: Instant) {
        if let Some(Gesture::Ink(id)) = self.active.remove(&owner)
            && let Some(stroke) = self.ink.iter_mut().find(|stroke| stroke.id == id)
        {
            stroke.ended = Some(now);
        }
    }

    fn erase(
        &mut self,
        monitor: &Monitor,
        previous: Point,
        point: Point,
        width: f32,
        removed: &mut Vec<u64>,
    ) {
        let a = pixels(monitor, previous);
        let b = pixels(monitor, point);
        let path_bounds = Bounds::between(a, b);
        self.ink.retain(|stroke| {
            if stroke.monitor.id != monitor.id {
                return true;
            }
            let radius = (width + stroke.style.width_px) * 0.5;
            let extra = if stroke.style.tool == Tool::Arrow {
                (stroke.style.width_px * 4.0).max(12.0)
            } else {
                0.0
            };
            if !stroke.bounds.overlaps(path_bounds, radius + extra) {
                return true;
            }
            let radius_squared = radius * radius;
            let hit = |c, d| intersects(a, b, c, d, radius_squared);
            let hit_ink = if matches!(stroke.style.tool, Tool::Pen | Tool::Highlighter) {
                let mut points = stroke.points.iter().map(|point| pixels(monitor, *point));
                let Some(mut previous) = points.next() else {
                    return true;
                };
                point_distance_squared(previous, a, b) <= radius_squared
                    || points.any(|point| {
                        let cut = hit(previous, point);
                        previous = point;
                        cut
                    })
            } else {
                stroke.lines().iter().any(|line| {
                    if line.len() == 1 {
                        point_distance_squared(line[0], a, b) <= radius_squared
                    } else {
                        line.windows(2).any(|pair| hit(pair[0], pair[1]))
                    }
                })
            };
            if hit_ink {
                removed.push(stroke.stroke_id);
            }
            !hit_ink
        });
    }
}

fn pixels(monitor: &Monitor, point: Point) -> Point {
    Point {
        x: point.x * (monitor.width - 1) as f32,
        y: point.y * (monitor.height - 1) as f32,
    }
}

fn point_distance_squared(point: Point, a: Point, b: Point) -> f32 {
    let dx = b.x - a.x;
    let dy = b.y - a.y;
    let length_squared = dx * dx + dy * dy;
    let t = if length_squared > 0.0 {
        (((point.x - a.x) * dx + (point.y - a.y) * dy) / length_squared).clamp(0.0, 1.0)
    } else {
        0.0
    };
    let x = point.x - a.x - t * dx;
    let y = point.y - a.y - t * dy;
    x * x + y * y
}

fn intersects(a: Point, b: Point, c: Point, d: Point, radius_squared: f32) -> bool {
    let side = |p: Point, q: Point, r: Point| (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x);
    (side(a, b, c) * side(a, b, d) < 0.0 && side(c, d, a) * side(c, d, b) < 0.0)
        || point_distance_squared(a, c, d) <= radius_squared
        || point_distance_squared(b, c, d) <= radius_squared
        || point_distance_squared(c, a, b) <= radius_squared
        || point_distance_squared(d, a, b) <= radius_squared
}

#[cfg(test)]
mod tests {
    use super::*;

    fn monitor(id: &str, x: i32, y: i32, width: u32, scale: f64) -> Monitor {
        Monitor {
            id: id.into(),
            width,
            height: 601,
            x,
            y,
            logical_x: f64::from(x) / scale,
            logical_y: f64::from(y) / scale,
            scale,
        }
    }

    #[test]
    fn coordinates_and_erasing_are_local_to_each_monitor() {
        let mut scene = Scene::default();
        let now = Instant::now();
        let p = Point { x: 0.25, y: 0.75 };
        let first = monitor("left", -1201, 0, 1201, 2.0);
        let second = monitor("right", 0, -250, 801, 1.0);
        let start = |owner, monitor: &Monitor, tool| Update::Start {
            owner,
            monitor: monitor.clone(),
            style: Style {
                tool,
                rgba: 0xff0000ff,
                width_px: 8.0,
                fade_after_ms: 0,
            },
            point: p,
        };
        scene.apply(start(1, &first, Tool::Pen), now);
        scene.apply(start(2, &second, Tool::Arrow), now);
        assert_eq!(scene.ink[0].lines()[0][0], Point { x: 300.0, y: 450.0 });
        assert_eq!(scene.ink[1].lines()[0][0], Point { x: 200.0, y: 450.0 });
        scene.apply(start(2, &first, Tool::Eraser), now);
        assert_eq!(scene.snapshot(now).0.len(), 1);
        assert_eq!(scene.ink[0].monitor, second);
        scene.apply(Update::Displays(vec![first]), now);
        assert!(scene.snapshot(now).0.is_empty());
    }

    #[test]
    fn fade_starts_after_end_and_removal_only_clears_the_owner() {
        let now = Instant::now();
        let monitor = monitor("primary", 0, 0, 1000, 1.0);
        let mut scene = Scene::default();
        for owner in 1..=2 {
            scene.apply(
                Update::Start {
                    owner,
                    monitor: monitor.clone(),
                    style: Style {
                        tool: Tool::Highlighter,
                        rgba: 0xff0000ff,
                        width_px: 8.0,
                        fade_after_ms: 2000,
                    },
                    point: Point { x: 0.5, y: 0.5 },
                },
                now,
            );
        }
        assert_eq!(scene.ink[0].opacity(now + Duration::from_secs(30)), 255);
        scene.apply(Update::End { owner: 1 }, now);
        scene.apply(Update::Remove { owner: 2 }, now);
        assert!(scene.snapshot(now).1);
        assert_eq!(scene.ink[0].opacity(now + Duration::from_millis(2200)), 128);
        assert!(
            scene
                .snapshot(now + Duration::from_millis(2400))
                .0
                .is_empty()
        );
    }
}
