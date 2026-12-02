use super::*;
use crate::{
    core::ChannelKind,
    runtime::{MessageSender, SecureSession},
};
use kd_proto::v1::Permission;
use std::{sync::Arc, time::Duration};
use tokio::{
    sync::{mpsc, oneshot, watch},
    time::{Instant, sleep_until, timeout},
};
use wire::{AnnotationClearScope as Scope, AnnotationClearStatus as ClearStatus};

const BATCH_TIME: Duration = Duration::from_millis(16);

enum Command {
    Start(wire::AnnotationStart),
    Points(Vec<wire::AnnotationPoint>),
    End,
    Clear(Scope),
    Close,
}

struct Request {
    revision: u64,
    command: Command,
    reply: oneshot::Sender<Result<()>>,
}

/// Cloneable controller-side drawing API. The UI draws its own local ink.
#[derive(Clone)]
pub struct AnnotationSender {
    send: mpsc::Sender<Request>,
    status: watch::Receiver<AnnotationStatus>,
    shared: bool,
}

impl AnnotationSender {
    /// Observes availability and revision changes that invalidate local ink.
    pub fn status(&self) -> watch::Receiver<AnnotationStatus> {
        self.status.clone()
    }

    /// Begins a stroke on the host's current wire display ID.
    pub async fn start(
        &self,
        display_id: u64,
        style: AnnotationStyle,
        point: AnnotationPoint,
    ) -> Result<()> {
        let start = encode_start(display_id, style, point);
        decode_start(start)?;
        self.send(Command::Start(start)).await
    }

    /// Queues samples for the current stroke. Up to 64 samples per API call.
    /// Updates are coalesced for up to 16 ms on the wire.
    pub async fn points(&self, points: Vec<AnnotationPoint>) -> Result<()> {
        if points.is_empty() || points.len() > BATCH_LIMIT {
            return Err(Error::Protocol("invalid annotation point batch"));
        }
        let points: Vec<_> = points.into_iter().map(encode_point).collect();
        for point in &points {
            decode_point(*point)?;
        }
        self.send(Command::Points(points)).await
    }

    /// Flushes pending points, then completes the stroke.
    pub async fn end(&self) -> Result<()> {
        self.send(Command::End).await
    }

    /// Clears all ink as the current operator.
    pub async fn clear(&self) -> Result<()> {
        self.send(Command::Clear(Scope::All)).await
    }

    /// Clears this participant's ink, including any in-progress gesture.
    pub async fn clear_mine(&self) -> Result<()> {
        if self.shared {
            self.send(Command::Clear(Scope::Mine)).await
        } else {
            self.close().await
        }
    }

    /// Ends this controller's annotation and clears its ink.
    pub async fn close(&self) -> Result<()> {
        self.send(Command::Close).await
    }

    async fn send(&self, command: Command) -> Result<()> {
        let status = *self.status.borrow();
        if status.closed
            || !(status.available || self.shared && matches!(command, Command::Clear(_)))
        {
            return Err(Error::PermissionDenied);
        }
        let (reply, result) = oneshot::channel();
        self.send
            .send(Request {
                revision: status.revision,
                command,
                reply,
            })
            .await
            .map_err(|_| Error::Closed)?;
        timeout(Duration::from_secs(10), result)
            .await
            .map_err(|_| Error::Timeout)?
            .map_err(|_| Error::Closed)?
    }
}

pub(in crate::runtime::features) struct Controller {
    pub sender: AnnotationSender,
    pub reader: Option<AnnotationReader>,
    pub draw: bool,
    worker: std::sync::Mutex<Option<Worker>>,
}

impl Controller {
    pub fn new(draw: bool, shared: bool) -> Self {
        let (status, subscriber) = watch::channel(AnnotationStatus {
            supported: true,
            ..Default::default()
        });
        let (send, commands) = mpsc::channel(128);
        let reader = shared.then(AnnotationReader::new);
        Self {
            sender: AnnotationSender {
                send,
                status: subscriber,
                shared,
            },
            draw,
            reader: reader.clone(),
            worker: std::sync::Mutex::new(Some(Worker {
                status,
                commands,
                ink: reader.map(super::ink::InkReceiver::new),
                draw,
            })),
        }
    }

    pub async fn run(&self, session: Arc<SecureSession>) -> Result<()> {
        let worker = self
            .worker
            .lock()
            .expect("annotation controller poisoned")
            .take()
            .ok_or(Error::Protocol("duplicate annotation controller"))?;
        worker.run(session).await
    }
}

struct Worker {
    status: watch::Sender<AnnotationStatus>,
    commands: mpsc::Receiver<Request>,
    ink: Option<super::ink::InkReceiver>,
    draw: bool,
}

struct ChannelStatus(watch::Sender<AnnotationStatus>);

impl Drop for ChannelStatus {
    fn drop(&mut self) {
        self.0.send_modify(|value| {
            value.available = false;
            value.ink_in_video = false;
            if !value.closed {
                value.closed = true;
                value.revision += 1;
            }
        });
    }
}

#[derive(Default)]
struct Batch {
    points: Vec<wire::AnnotationPoint>,
    deadline: Option<Instant>,
}

impl Batch {
    fn extend(&mut self, points: Vec<wire::AnnotationPoint>, now: Instant) {
        self.deadline.get_or_insert(now + BATCH_TIME);
        self.points.extend(points);
    }

    fn take(&mut self) -> Option<Action> {
        self.deadline = None;
        (!self.points.is_empty()).then(|| {
            Action::Points(wire::AnnotationPoints {
                points: std::mem::take(&mut self.points),
            })
        })
    }

    async fn flush(&mut self, sender: &MessageSender, revision: u64) -> Result<()> {
        if let Some(action) = self.take() {
            sender.send(packet(revision, action)).await?;
        }
        Ok(())
    }
}

struct Drawing {
    revision: u64,
    remote_available: bool,
    ink_in_video: bool,
    active: bool,
    awaiting_reset: bool,
    batch: Batch,
}

impl Drawing {
    fn reset(&mut self) {
        self.batch = Batch::default();
        self.active = false;
    }

    async fn send(&mut self, sender: &MessageSender, command: Command) -> Result<()> {
        let action = match command {
            Command::Start(start) if !self.active => {
                self.active = true;
                Action::Start(start)
            }
            Command::Points(points) if self.active => {
                if self.batch.points.len() + points.len() > BATCH_LIMIT {
                    self.batch.flush(sender, self.revision).await?;
                }
                self.batch.extend(points, Instant::now());
                if self.batch.points.len() == BATCH_LIMIT {
                    self.batch.flush(sender, self.revision).await?;
                }
                return Ok(());
            }
            Command::End if self.active => {
                self.batch.flush(sender, self.revision).await?;
                self.active = false;
                Action::End(wire::AnnotationEnd {})
            }
            Command::Clear(_) => {
                self.reset();
                self.awaiting_reset = true;
                Action::Clear(wire::AnnotationClear::default())
            }
            Command::Close => {
                self.reset();
                self.awaiting_reset = true;
                Action::Close(wire::AnnotationClose {})
            }
            _ => return Err(Error::Protocol("invalid annotation gesture sequence")),
        };
        sender.send_wait(packet(self.revision, action)).await
    }
}

impl Worker {
    async fn run(mut self, session: Arc<SecureSession>) -> Result<()> {
        let status = ChannelStatus(self.status);
        let mut grants = session.permission_changes();
        let (sender, mut receiver) = session.open_channel(ChannelKind::Annotation).await?;
        let mut next_clear = 0;
        let mut clearing: Option<(u64, oneshot::Sender<Result<()>>)> = None;
        let mut drawing = Drawing {
            revision: 0,
            remote_available: false,
            ink_in_video: false,
            active: false,
            awaiting_reset: false,
            batch: Batch::default(),
        };
        loop {
            let granted = self.draw && grants.borrow_and_update().contains(&Permission::Annotation);
            let available = granted && drawing.remote_available && !drawing.awaiting_reset;
            status.0.send_if_modified(|state| {
                let before = *state;
                state.revision = drawing.revision;
                state.available = available;
                state.ink_in_video = drawing.ink_in_video
                    && (self.ink.is_some() || granted && drawing.remote_available);
                *state != before
            });
            let deadline = drawing.batch.deadline;
            tokio::select! {
                biased;
                change = grants.changed() => {
                    change.map_err(|_| Error::Closed)?;
                    if !grants.borrow().contains(&Permission::Annotation) {
                        drawing.reset();
                    }
                }
                received = receiver.recv() => {
                    let received = match received {
                        Ok(value) => value,
                        Err(Error::Closed) => return Ok(()),
                        Err(error) => return Err(error),
                    };
                    use wire::session_message::Payload;
                    let message = match received.payload {
                        Some(Payload::Annotation(message)) => message,
                        Some(Payload::AnnotationInk(ink)) if self.ink.is_some() => {
                            self.ink.as_mut().expect("shared annotations").apply(ink)?;
                            continue;
                        }
                        Some(Payload::AnnotationClearResult(result)) => {
                            if clearing.as_ref().is_some_and(|(id, _)| *id == result.request_id) {
                                let (_, reply) = clearing.take().expect("pending annotation clear");
                                let status = match ClearStatus::try_from(result.status) {
                                    Ok(ClearStatus::Ok) => Ok(()),
                                    Ok(ClearStatus::ControlRequired) => Err(Error::ControlRequired),
                                    Ok(ClearStatus::Denied) => Err(Error::PermissionDenied),
                                    _ => Err(Error::Unavailable),
                                };
                                let _ = reply.send(status);
                            }
                            continue;
                        }
                        Some(Payload::AnnotationCaptureStatus(capture)) => {
                            if capture.revision == drawing.revision {
                                drawing.ink_in_video = capture.ink_in_video;
                            }
                            continue;
                        }
                        _ => continue,
                    };
                    if message.revision <= drawing.revision {
                        return Err(Error::Protocol("invalid annotation revision"));
                    }
                    match message.action {
                        Some(Action::Clear(clear)) => {
                            drawing.reset();
                            drawing.revision = message.revision;
                            drawing.remote_available = clear.available;
                            drawing.ink_in_video = clear.ink_in_video;
                            drawing.awaiting_reset = false;
                        }
                        Some(Action::Close(_)) => {
                            status.0.send_modify(|state| {
                                state.closed = true;
                                state.available = false;
                                state.ink_in_video = false;
                                state.revision = message.revision;
                            });
                            return Ok(());
                        }
                        _ => return Err(Error::Protocol("device sent annotation stroke")),
                    }
                }
                _ = sleep_until(deadline.unwrap_or_else(Instant::now)), if available && deadline.is_some() => {
                    drawing.batch.flush(&sender, drawing.revision).await?;
                }
                request = self.commands.recv() => {
                    let Some(request) = request else { return Ok(()); };
                    if let Command::Clear(scope) = request.command
                        && self.ink.is_some()
                    {
                        if request.revision != drawing.revision || drawing.revision == 0 {
                            let _ = request.reply.send(Err(Error::Unavailable));
                        } else if clearing.as_ref().is_some_and(|(_, reply)| !reply.is_closed()) {
                            let _ = request.reply.send(Err(Error::QueueFull));
                        } else {
                            next_clear += 1;
                            drawing.batch.flush(&sender, drawing.revision).await?;
                            sender.send(packet(drawing.revision, Action::Clear(wire::AnnotationClear {
                                scope: scope as i32, request_id: next_clear, ..Default::default()
                            }))).await?;
                            clearing = Some((next_clear, request.reply));
                        }
                        continue;
                    }
                    let result = if available && request.revision == drawing.revision {
                        drawing.send(&sender, request.command).await
                    } else {
                        Err(Error::PermissionDenied)
                    };
                    let _ = request.reply.send(result);
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn points_within_one_interval_share_a_batch_and_keep_the_first_deadline() {
        let mut batch = Batch::default();
        let now = Instant::now();
        let a = wire::AnnotationPoint { x: 0.1, y: 0.2 };
        let b = wire::AnnotationPoint { x: 0.3, y: 0.4 };
        batch.extend(vec![a], now);
        batch.extend(vec![b], now + Duration::from_millis(5));
        assert_eq!(batch.deadline, Some(now + BATCH_TIME));
        assert_eq!(
            batch.take(),
            Some(Action::Points(wire::AnnotationPoints {
                points: vec![a, b]
            }))
        );
        assert!(batch.deadline.is_none());
        assert!(batch.take().is_none());
    }
}
