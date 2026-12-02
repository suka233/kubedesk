use super::*;
use std::{
    collections::BTreeMap,
    sync::{Arc, Mutex},
    time::Duration,
};
use tokio::{sync::broadcast, time::Instant};
use wire::annotation_ink::Update;

const MAX_STROKES: usize = 512;
const MAX_POINTS: usize = 4096;
const FADE_MS: u64 = 400;

/// One stroke in the current view of the shared whiteboard.
#[derive(Clone, Debug, Serialize)]
pub struct AnnotationStroke {
    pub stroke_id: u64,
    pub participant_id: u64,
    pub display_id: u64,
    pub style: AnnotationStyle,
    #[serde(serialize_with = "serialize_points")]
    pub points: Arc<Vec<AnnotationPoint>>,
    /// Elapsed time since completion. An absent value marks a stroke in progress.
    pub ended_ago_ms: Option<u32>,
}

fn serialize_points<S: serde::Serializer>(
    points: &Arc<Vec<AnnotationPoint>>,
    serializer: S,
) -> std::result::Result<S::Ok, S::Error> {
    points.as_slice().serialize(serializer)
}

/// Ordered whiteboard updates. A snapshot replaces the receiver's shared ink.
#[derive(Clone, Debug, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum AnnotationUpdate {
    Snapshot {
        strokes: Vec<AnnotationStroke>,
    },
    Start {
        stroke_id: u64,
        participant_id: u64,
        display_id: u64,
        style: AnnotationStyle,
        point: AnnotationPoint,
    },
    Points {
        stroke_id: u64,
        participant_id: u64,
        points: Vec<AnnotationPoint>,
    },
    End {
        stroke_id: u64,
        participant_id: u64,
    },
    Clear {
        participant_id: u64,
        all: bool,
    },
    Removed {
        participant_id: u64,
        stroke_ids: Vec<u64>,
    },
}

#[derive(Clone)]
struct Stroke {
    ink: AnnotationStroke,
    end: Option<(Instant, u32)>,
}

impl Stroke {
    fn visible(&self, now: Instant) -> Option<AnnotationStroke> {
        let mut ink = self.ink.clone();
        if let Some((received, age)) = self.end {
            let elapsed = now.saturating_duration_since(received).as_millis() + u128::from(age);
            if ink.style.fade_after_ms != 0
                && elapsed >= u128::from(u64::from(ink.style.fade_after_ms) + FADE_MS)
            {
                return None;
            }
            ink.ended_ago_ms = Some(elapsed.min(u128::from(u32::MAX)) as u32);
        }
        Some(ink)
    }
}

type Strokes = BTreeMap<u64, Stroke>;
type Updates = broadcast::Receiver<Arc<AnnotationUpdate>>;

/// Read-only access to shared annotations, independent of the draw permission.
#[derive(Clone)]
pub struct AnnotationReader(Arc<Board>);

struct Board {
    strokes: Mutex<Strokes>,
    updates: broadcast::Sender<Arc<AnnotationUpdate>>,
}

impl AnnotationReader {
    pub(super) fn new() -> Self {
        Self(Arc::new(Board {
            strokes: Mutex::default(),
            updates: broadcast::channel(128).0,
        }))
    }

    /// Returns the visible ink and its elapsed fade times at the time of the call.
    pub fn snapshot(&self) -> Vec<AnnotationStroke> {
        let strokes = self.0.strokes.lock().expect("annotation reader poisoned");
        snapshot(&strokes)
    }

    /// Starts with a snapshot, then receives strokes and clears as they arrive.
    pub fn subscribe(&self) -> AnnotationSubscription {
        let (snapshot, updates) = self.feed();
        AnnotationSubscription {
            reader: self.clone(),
            updates,
            initial: Some(snapshot),
        }
    }

    fn feed(&self) -> (Arc<AnnotationUpdate>, Updates) {
        let strokes = self.0.strokes.lock().expect("annotation reader poisoned");
        let update = Arc::new(AnnotationUpdate::Snapshot {
            strokes: snapshot(&strokes),
        });
        (update, self.0.updates.subscribe())
    }

    fn replace(&self, next: Strokes) {
        let mut strokes = self.0.strokes.lock().expect("annotation reader poisoned");
        *strokes = next;
        let _ = self.0.updates.send(Arc::new(AnnotationUpdate::Snapshot {
            strokes: snapshot(&strokes),
        }));
    }
}

fn snapshot(strokes: &Strokes) -> Vec<AnnotationStroke> {
    let now = Instant::now();
    strokes
        .values()
        .filter_map(|stroke| stroke.visible(now))
        .collect()
}

/// A shared whiteboard subscription. Slow subscribers automatically resynchronize.
pub struct AnnotationSubscription {
    reader: AnnotationReader,
    updates: Updates,
    initial: Option<Arc<AnnotationUpdate>>,
}

impl AnnotationSubscription {
    /// Receives the next event or a current snapshot after falling behind.
    pub async fn recv(&mut self) -> Result<Arc<AnnotationUpdate>> {
        if let Some(initial) = self.initial.take() {
            return Ok(initial);
        }
        match self.updates.recv().await {
            Ok(update) => Ok(update),
            Err(broadcast::error::RecvError::Lagged(_)) => {
                let (snapshot, updates) = self.reader.feed();
                self.updates = updates;
                Ok(snapshot)
            }
            Err(broadcast::error::RecvError::Closed) => Err(Error::Closed),
        }
    }
}

pub(super) struct InkReceiver {
    reader: AnnotationReader,
    snapshot: Option<Strokes>,
}

impl InkReceiver {
    pub fn new(reader: AnnotationReader) -> Self {
        Self {
            reader,
            snapshot: None,
        }
    }

    pub fn apply(&mut self, ink: wire::AnnotationInk) -> Result<()> {
        let wire::AnnotationInk {
            participant_id,
            stroke_id,
            update,
        } = ink;
        let update = update.ok_or(Error::Protocol("missing shared annotation update"))?;
        let now = Instant::now();
        let event = match update {
            Update::SnapshotBegin(_) => {
                self.snapshot = Some(Strokes::new());
                return Ok(());
            }
            Update::SnapshotStroke(stroke) => {
                let target = self
                    .snapshot
                    .as_mut()
                    .ok_or(Error::Protocol("unexpected annotation snapshot stroke"))?;
                if target.len() >= MAX_STROKES || stroke.points.len() >= MAX_POINTS {
                    return Err(Error::Protocol("annotation snapshot exceeds limit"));
                }
                let (display_id, style, first) = decode_start(
                    stroke
                        .start
                        .ok_or(Error::Protocol("missing snapshot stroke style"))?,
                )?;
                if style.tool == AnnotationTool::Eraser {
                    return Err(Error::Protocol("invalid annotation snapshot tool"));
                }
                let points = std::iter::once(Ok(first))
                    .chain(stroke.points.into_iter().map(decode_point))
                    .collect::<Result<Vec<_>>>()?;
                target.insert(
                    stroke_id,
                    Stroke {
                        ink: AnnotationStroke {
                            stroke_id,
                            participant_id,
                            display_id,
                            style,
                            points: Arc::new(points),
                            ended_ago_ms: None,
                        },
                        end: stroke.ended_ago_ms.map(|age| (now, age)),
                    },
                );
                return Ok(());
            }
            Update::SnapshotEnd(_) => {
                let snapshot = self
                    .snapshot
                    .take()
                    .ok_or(Error::Protocol("unexpected annotation snapshot end"))?;
                self.reader.replace(snapshot);
                return Ok(());
            }
            Update::Start(start) => {
                let (display_id, style, point) = decode_start(start)?;
                AnnotationUpdate::Start {
                    stroke_id,
                    participant_id,
                    display_id,
                    style,
                    point,
                }
            }
            Update::Points(batch) => {
                if batch.points.is_empty() || batch.points.len() > BATCH_LIMIT {
                    return Err(Error::Protocol("invalid shared annotation point batch"));
                }
                let points = batch
                    .points
                    .into_iter()
                    .map(decode_point)
                    .collect::<Result<Vec<_>>>()?;
                AnnotationUpdate::Points {
                    stroke_id,
                    participant_id,
                    points,
                }
            }
            Update::End(_) => AnnotationUpdate::End {
                stroke_id,
                participant_id,
            },
            Update::Clear(scope) => AnnotationUpdate::Clear {
                participant_id,
                all: scope == wire::AnnotationClearScope::All as i32,
            },
            Update::Removed(removed) => {
                if removed.stroke_ids.len() > MAX_STROKES {
                    return Err(Error::Protocol("too many removed annotation strokes"));
                }
                AnnotationUpdate::Removed {
                    participant_id,
                    stroke_ids: removed.stroke_ids,
                }
            }
        };
        let mut strokes = self
            .reader
            .0
            .strokes
            .lock()
            .expect("annotation reader poisoned");
        match &event {
            AnnotationUpdate::Start {
                stroke_id,
                participant_id,
                display_id,
                style,
                point,
            } if style.tool != AnnotationTool::Eraser => {
                strokes.retain(|_, stroke| {
                    stroke.end.is_none_or(|(ended, age)| {
                        stroke.ink.style.fade_after_ms == 0
                            || now.saturating_duration_since(ended)
                                + Duration::from_millis(u64::from(age))
                                < Duration::from_millis(
                                    u64::from(stroke.ink.style.fade_after_ms) + FADE_MS,
                                )
                    })
                });
                if strokes.len() >= MAX_STROKES
                    && let Some(oldest) = strokes.keys().next().copied()
                {
                    strokes.remove(&oldest);
                }
                strokes.insert(
                    *stroke_id,
                    Stroke {
                        ink: AnnotationStroke {
                            stroke_id: *stroke_id,
                            participant_id: *participant_id,
                            display_id: *display_id,
                            style: *style,
                            points: Arc::new(vec![*point]),
                            ended_ago_ms: None,
                        },
                        end: None,
                    },
                );
            }
            AnnotationUpdate::Points {
                stroke_id, points, ..
            } => {
                if let Some(stroke) = strokes.get_mut(stroke_id) {
                    let samples = Arc::make_mut(&mut stroke.ink.points);
                    if matches!(
                        stroke.ink.style.tool,
                        AnnotationTool::Arrow | AnnotationTool::Rectangle
                    ) {
                        samples.truncate(1);
                        samples.extend(points.last());
                    } else {
                        samples.extend(points.iter().take(MAX_POINTS - samples.len()));
                    }
                }
            }
            AnnotationUpdate::End { stroke_id, .. } => {
                if let Some(stroke) = strokes.get_mut(stroke_id) {
                    stroke.end = Some((now, 0));
                }
            }
            AnnotationUpdate::Clear {
                participant_id,
                all,
            } => {
                strokes.retain(|_, stroke| !all && stroke.ink.participant_id != *participant_id);
            }
            AnnotationUpdate::Removed { stroke_ids, .. } => {
                for id in stroke_ids {
                    strokes.remove(id);
                }
            }
            _ => {}
        }
        let _ = self.reader.0.updates.send(Arc::new(event));
        Ok(())
    }
}

impl Drop for InkReceiver {
    fn drop(&mut self) {
        self.reader.replace(Strokes::new());
    }
}
