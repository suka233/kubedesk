//! Bounded stream multiplexing for message transports and test links.
//!
//! Frames are `[u8 type][u32 stream ID][u32 payload length][payload]`, with
//! integers in network byte order. Clients allocate odd IDs, servers even IDs.
//! IDs increase monotonically. OPEN/FIN/RESET have no payload; WINDOW contains
//! a nonzero u32 credit increment; PING contains a u64 opaque token. DATAGRAM
//! and PING use stream ID zero. Each direction starts with 256 KiB of credit.

use std::{
    collections::HashMap,
    io,
    pin::Pin,
    sync::{Arc, Mutex},
    task::{Context, Poll},
};

use async_trait::async_trait;
use bytes::{Buf, Bytes, BytesMut};
use futures::{Sink, SinkExt, Stream, StreamExt, task::AtomicWaker};
use tokio::{
    io::{AsyncRead, AsyncWrite, ReadBuf},
    sync::{mpsc, oneshot, watch},
};
use tokio_util::sync::PollSender;

use crate::{BoxRecvStream, BoxSendStream, Error, Link, LinkMetrics, MAX_DATAGRAM_SIZE, Result};

pub use crate::mux_codec::{
    Frame, FrameKind, MAX_DATA_SIZE, MAX_FRAME_SIZE, Role, STREAM_WINDOW, decode, encode,
};

const QUEUE_SIZE: usize = 64;
const STREAM_LIMIT: usize = 128;

enum Command {
    Frame(Frame),
    Flush(oneshot::Sender<()>),
}

struct StreamInner {
    credit: usize,
    remaining: usize,
    incoming: BytesMut,
    local_fin: bool,
    remote_fin: bool,
    reset: bool,
}

struct StreamState {
    inner: Mutex<StreamInner>,
    reader: AtomicWaker,
    writer: AtomicWaker,
}

impl StreamState {
    fn new() -> Self {
        Self {
            inner: Mutex::new(StreamInner {
                credit: STREAM_WINDOW,
                remaining: STREAM_WINDOW,
                incoming: BytesMut::new(),
                local_fin: false,
                remote_fin: false,
                reset: false,
            }),
            reader: AtomicWaker::new(),
            writer: AtomicWaker::new(),
        }
    }
}

type StreamPair = (BoxSendStream, BoxRecvStream);

struct Registry {
    streams: HashMap<u32, Arc<StreamState>>,
    next_local: Option<u32>,
    local_parity: u32,
    last_peer: u32,
}

struct State {
    runtime: tokio::runtime::Handle,
    registry: Mutex<Registry>,
    outgoing: mpsc::Sender<Command>,
    accepted: mpsc::Sender<StreamPair>,
    datagrams: mpsc::Sender<Bytes>,
    closed: watch::Sender<Option<String>>,
}

impl State {
    fn close(&self, reason: String) {
        self.closed.send_if_modified(|current| {
            if current.is_some() {
                false
            } else {
                *current = Some(reason);
                true
            }
        });
        for stream in self
            .registry
            .lock()
            .expect("registry lock")
            .streams
            .values()
        {
            stream.reader.wake();
            stream.writer.wake();
        }
    }

    fn check_open(&self) -> Result<()> {
        if let Some(reason) = self.closed.borrow().as_ref() {
            return Err(Error::Closed(reason.clone()));
        }
        Ok(())
    }

    fn stream_pair(self: &Arc<Self>, id: u32, stream: Arc<StreamState>) -> StreamPair {
        (
            Box::new(SendStream {
                id,
                stream: stream.clone(),
                state: self.clone(),
                sender: PollSender::new(self.outgoing.clone()),
                flush: None,
                finished: false,
            }),
            Box::new(RecvStream {
                id,
                stream,
                state: self.clone(),
                sender: PollSender::new(self.outgoing.clone()),
            }),
        )
    }

    fn retire(&self, id: u32, stream: &StreamState) {
        let finished = {
            let inner = stream.inner.lock().expect("stream lock");
            inner.reset || (inner.local_fin && inner.remote_fin)
        };
        if finished {
            self.registry
                .lock()
                .expect("registry lock")
                .streams
                .remove(&id);
        }
    }

    fn reset(&self, id: u32, stream: &StreamState) {
        {
            let mut inner = stream.inner.lock().expect("stream lock");
            if inner.reset || (inner.local_fin && inner.remote_fin) {
                return;
            }
            inner.reset = true;
            inner.incoming.clear();
        }
        self.retire(id, stream);
        stream.reader.wake();
        stream.writer.wake();
        let outgoing = self.outgoing.clone();
        let mut closed = self.closed.subscribe();
        // One reset task per live stream; never lose a reset to a full queue.
        self.runtime.spawn(async move {
            tokio::select! {
                _ = wait_closed(&mut closed) => {}
                _ = outgoing.send(Command::Frame(Frame::empty(FrameKind::Reset, id))) => {}
            }
        });
    }

    fn receive(self: &Arc<Self>, frame: Frame) -> Result<()> {
        frame.validate()?;
        match frame.kind {
            FrameKind::Open => {
                let mut registry = self.registry.lock().expect("registry lock");
                if frame.stream_id % 2 == registry.local_parity
                    || frame.stream_id <= registry.last_peer
                {
                    return Err(Error::Protocol("reused or invalid peer stream ID".into()));
                }
                if registry.streams.len() >= STREAM_LIMIT {
                    return Err(Error::StreamLimit);
                }
                registry.last_peer = frame.stream_id;
                let stream = Arc::new(StreamState::new());
                registry.streams.insert(frame.stream_id, stream.clone());
                // Rejected stream pairs run drop handlers, which also lock the registry.
                drop(registry);
                self.accepted
                    .try_send(self.stream_pair(frame.stream_id, stream))
                    .map_err(|_| Error::StreamLimit)?;
            }
            FrameKind::Datagram => {
                // Unreliable traffic must never block reliable stream processing.
                let _ = self.datagrams.try_send(frame.payload);
            }
            FrameKind::Ping => {}
            _ => {
                let stream = self
                    .registry
                    .lock()
                    .expect("registry lock")
                    .streams
                    .get(&frame.stream_id)
                    .cloned();
                let Some(stream) = stream else {
                    // Messages can already be in flight when a stream is reset or finished.
                    let registry = self.registry.lock().expect("registry lock");
                    let last_local = registry
                        .next_local
                        .map_or(u32::MAX, |id| id.saturating_sub(2));
                    let known = if frame.stream_id % 2 == registry.local_parity {
                        frame.stream_id <= last_local
                    } else {
                        frame.stream_id <= registry.last_peer
                    };
                    return if known {
                        Ok(())
                    } else {
                        Err(Error::Protocol("unknown stream ID".into()))
                    };
                };
                let mut inner = stream.inner.lock().expect("stream lock");
                match frame.kind {
                    FrameKind::Data => {
                        if inner.remote_fin || frame.payload.len() > inner.remaining {
                            return Err(Error::Protocol(
                                "stream receive window exceeded or data after FIN".into(),
                            ));
                        }
                        inner.remaining -= frame.payload.len();
                        inner.incoming.extend_from_slice(&frame.payload);
                    }
                    FrameKind::Fin => {
                        if inner.remote_fin {
                            return Err(Error::Protocol("duplicate FIN".into()));
                        }
                        inner.remote_fin = true;
                    }
                    FrameKind::Reset => {
                        inner.reset = true;
                        inner.incoming.clear();
                    }
                    FrameKind::Window => {
                        let increment = (&frame.payload[..]).get_u32() as usize;
                        if increment > STREAM_WINDOW - inner.credit {
                            return Err(Error::Protocol("excess stream credit".into()));
                        }
                        inner.credit += increment;
                    }
                    _ => unreachable!(),
                }
                drop(inner);
                self.retire(frame.stream_id, &stream);
                stream.reader.wake();
                stream.writer.wake();
            }
        }
        Ok(())
    }
}

async fn wait_closed(closed: &mut watch::Receiver<Option<String>>) {
    loop {
        if closed.borrow().is_some() {
            return;
        }
        if closed.changed().await.is_err() {
            return;
        }
    }
}

struct MuxLink {
    state: Arc<State>,
    accepted: tokio::sync::Mutex<mpsc::Receiver<StreamPair>>,
    datagrams: tokio::sync::Mutex<mpsc::Receiver<Bytes>>,
    metrics: LinkMetrics,
}

impl Drop for MuxLink {
    fn drop(&mut self) {
        self.state.close("link dropped".into());
    }
}

#[async_trait]
impl Link for MuxLink {
    async fn open_stream(&self) -> Result<StreamPair> {
        self.state.check_open()?;
        let mut closed = self.state.closed.subscribe();
        // Reserve before allocating an ID, so cancelled opens leave no ghost stream.
        let permit = tokio::select! {
            _ = wait_closed(&mut closed) => return Err(Error::Closed("link closed".into())),
            permit = self.state.outgoing.reserve() => permit.map_err(|_| Error::Closed("writer stopped".into()))?,
        };
        let mut registry = self.state.registry.lock().expect("registry lock");
        if registry.streams.len() >= STREAM_LIMIT {
            return Err(Error::StreamLimit);
        }
        let id = registry.next_local.ok_or(Error::StreamLimit)?;
        registry.next_local = id.checked_add(2);
        let stream = Arc::new(StreamState::new());
        registry.streams.insert(id, stream.clone());
        permit.send(Command::Frame(Frame::empty(FrameKind::Open, id)));
        Ok(self.state.stream_pair(id, stream))
    }

    async fn accept_stream(&self) -> Result<StreamPair> {
        let mut closed = self.state.closed.subscribe();
        tokio::select! {
            biased;
            _ = wait_closed(&mut closed) => Err(Error::Closed("link closed".into())),
            value = async { self.accepted.lock().await.recv().await } => value.ok_or_else(|| Error::Closed("accept queue ended".into())),
        }
    }

    fn max_datagram_size(&self) -> Option<usize> {
        None
    }

    async fn send_datagram(&self, data: Bytes) -> Result<()> {
        self.state.check_open()?;
        if data.len() > MAX_DATAGRAM_SIZE {
            return Err(Error::DatagramTooLarge {
                size: data.len(),
                max: MAX_DATAGRAM_SIZE,
            });
        }
        match self.state.outgoing.try_send(Command::Frame(Frame {
            kind: FrameKind::Datagram,
            stream_id: 0,
            payload: data,
        })) {
            Ok(()) | Err(mpsc::error::TrySendError::Full(_)) => Ok(()),
            Err(mpsc::error::TrySendError::Closed(_)) => {
                Err(Error::Closed("writer stopped".into()))
            }
        }
    }

    async fn recv_datagram(&self) -> Result<Bytes> {
        let mut closed = self.state.closed.subscribe();
        tokio::select! {
            biased;
            _ = wait_closed(&mut closed) => Err(Error::Closed("link closed".into())),
            value = async { self.datagrams.lock().await.recv().await } => value.ok_or_else(|| Error::Closed("datagram queue ended".into())),
        }
    }

    fn metrics(&self) -> LinkMetrics {
        self.metrics.clone()
    }
    fn close(&self, reason: &str) {
        self.state.close(reason.into());
    }
    async fn closed(&self) {
        wait_closed(&mut self.state.closed.subscribe()).await;
    }
}

/// Wraps a bounded frame transport. Dropping the returned link closes its drivers.
///
/// Incoming frames are validated again, including flow control and ID ordering.
/// The transport must preserve frame order and end its stream when its peer closes.
pub fn from_frame_io<R, W>(
    incoming: R,
    outgoing: W,
    role: Role,
    metrics: LinkMetrics,
) -> Box<dyn Link>
where
    R: Stream<Item = Result<Frame>> + Send + Unpin + 'static,
    W: Sink<Frame, Error = Error> + Send + Unpin + 'static,
{
    let (commands, mut command_rx) = mpsc::channel(QUEUE_SIZE);
    let (accepted, accept_rx) = mpsc::channel(STREAM_LIMIT);
    let (datagrams, datagram_rx) = mpsc::channel(QUEUE_SIZE);
    let (closed, _) = watch::channel(None);
    let state = Arc::new(State {
        runtime: tokio::runtime::Handle::current(),
        registry: Mutex::new(Registry {
            streams: HashMap::new(),
            next_local: Some(match role {
                Role::Client => 1,
                Role::Server => 2,
            }),
            local_parity: match role {
                Role::Client => 1,
                Role::Server => 0,
            },
            last_peer: 0,
        }),
        outgoing: commands,
        accepted,
        datagrams,
        closed,
    });
    let writer = state.clone();
    tokio::spawn(async move {
        let mut outgoing = outgoing;
        let mut closed = writer.closed.subscribe();
        loop {
            let command = tokio::select! {
                biased;
                _ = wait_closed(&mut closed) => break,
                command = command_rx.recv() => command,
            };
            let operation = async {
                match command {
                    Some(Command::Frame(frame)) => outgoing.send(frame).await,
                    Some(Command::Flush(done)) => {
                        outgoing.flush().await?;
                        let _ = done.send(());
                        Ok(())
                    }
                    None => Err(Error::Closed("send queue ended".into())),
                }
            };
            let result = tokio::select! {
                _ = wait_closed(&mut closed) => break,
                result = operation => result,
            };
            if let Err(error) = result {
                writer.close(error.to_string());
                // A sink may become unusable after its first error. In
                // particular, error-mapping adapters cannot be polled again.
                return;
            }
        }
        let _ = tokio::time::timeout(std::time::Duration::from_millis(100), outgoing.close()).await;
    });
    let reader = state.clone();
    tokio::spawn(async move {
        let mut incoming = incoming;
        let mut closed = reader.closed.subscribe();
        loop {
            let frame = tokio::select! {
                biased;
                _ = wait_closed(&mut closed) => break,
                frame = incoming.next() => frame,
            };
            let result = match frame {
                Some(Ok(frame)) => reader.receive(frame),
                Some(Err(error)) => Err(error),
                None => Err(Error::Closed("peer closed transport".into())),
            };
            if let Err(error) = result {
                tracing::debug!(%error, "frame transport closed");
                reader.close(error.to_string());
                break;
            }
        }
    });
    Box::new(MuxLink {
        state,
        accepted: tokio::sync::Mutex::new(accept_rx),
        datagrams: tokio::sync::Mutex::new(datagram_rx),
        metrics,
    })
}

fn closed_io() -> io::Error {
    io::Error::new(io::ErrorKind::BrokenPipe, "link or stream closed")
}

struct SendStream {
    id: u32,
    stream: Arc<StreamState>,
    state: Arc<State>,
    sender: PollSender<Command>,
    flush: Option<oneshot::Receiver<()>>,
    finished: bool,
}

impl AsyncWrite for SendStream {
    fn poll_write(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        data: &[u8],
    ) -> Poll<io::Result<usize>> {
        self.stream.writer.register(cx.waker());
        if self.finished || self.state.check_open().is_err() {
            return Poll::Ready(Err(closed_io()));
        }
        if data.is_empty() {
            return Poll::Ready(Ok(0));
        }
        let n = {
            let inner = self.stream.inner.lock().expect("stream lock");
            if inner.reset {
                return Poll::Ready(Err(closed_io()));
            }
            if inner.credit == 0 {
                return Poll::Pending;
            }
            data.len().min(MAX_DATA_SIZE).min(inner.credit)
        };
        std::task::ready!(self.sender.poll_reserve(cx)).map_err(|_| closed_io())?;
        self.stream.inner.lock().expect("stream lock").credit -= n;
        let frame = Frame {
            kind: FrameKind::Data,
            stream_id: self.id,
            payload: Bytes::copy_from_slice(&data[..n]),
        };
        self.sender
            .send_item(Command::Frame(frame))
            .map_err(|_| closed_io())?;
        Poll::Ready(Ok(n))
    }

    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        if self.state.check_open().is_err() {
            return Poll::Ready(Err(closed_io()));
        }
        if self.flush.is_none() {
            std::task::ready!(self.sender.poll_reserve(cx)).map_err(|_| closed_io())?;
            let (done, receiver) = oneshot::channel();
            self.sender
                .send_item(Command::Flush(done))
                .map_err(|_| closed_io())?;
            self.flush = Some(receiver);
        }
        let result =
            std::task::ready!(Pin::new(self.flush.as_mut().expect("flush receiver")).poll(cx));
        self.flush = None;
        Poll::Ready(result.map_err(|_| closed_io()))
    }

    fn poll_shutdown(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        if !self.finished {
            if self.state.check_open().is_err() {
                return Poll::Ready(Err(closed_io()));
            }
            std::task::ready!(self.sender.poll_reserve(cx)).map_err(|_| closed_io())?;
            let frame = Frame::empty(FrameKind::Fin, self.id);
            self.sender
                .send_item(Command::Frame(frame))
                .map_err(|_| closed_io())?;
            self.finished = true;
            self.stream.inner.lock().expect("stream lock").local_fin = true;
            self.state.retire(self.id, &self.stream);
        }
        self.poll_flush(cx)
    }
}

impl Drop for SendStream {
    fn drop(&mut self) {
        if !self.finished {
            self.state.reset(self.id, &self.stream);
        }
    }
}

struct RecvStream {
    id: u32,
    stream: Arc<StreamState>,
    state: Arc<State>,
    sender: PollSender<Command>,
}

impl AsyncRead for RecvStream {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        self.stream.reader.register(cx.waker());
        if buf.remaining() == 0 {
            return Poll::Ready(Ok(()));
        }
        if self.state.check_open().is_err() {
            return Poll::Ready(Err(closed_io()));
        }
        {
            let inner = self.stream.inner.lock().expect("stream lock");
            if inner.reset {
                return Poll::Ready(Err(closed_io()));
            }
            if inner.incoming.is_empty() {
                if inner.remote_fin {
                    return Poll::Ready(Ok(()));
                }
                return Poll::Pending;
            }
        }
        std::task::ready!(self.sender.poll_reserve(cx)).map_err(|_| closed_io())?;
        let n = {
            let mut inner = self.stream.inner.lock().expect("stream lock");
            // A RESET can arrive while waiting for space in the outgoing queue.
            if inner.reset {
                return Poll::Ready(Err(closed_io()));
            }
            let n = inner.incoming.len().min(buf.remaining());
            buf.put_slice(&inner.incoming.split_to(n));
            inner.remaining += n;
            n
        };
        let frame = Frame {
            kind: FrameKind::Window,
            stream_id: self.id,
            payload: Bytes::copy_from_slice(&(n as u32).to_be_bytes()),
        };
        self.sender
            .send_item(Command::Frame(frame))
            .map_err(|_| closed_io())?;
        Poll::Ready(Ok(()))
    }
}

impl Drop for RecvStream {
    fn drop(&mut self) {
        let remote_fin = self.stream.inner.lock().expect("stream lock").remote_fin;
        if !remote_fin {
            self.state.reset(self.id, &self.stream);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn failed_writer_drops_its_sink_without_polling_close_after_error() {
        use std::sync::atomic::{AtomicBool, Ordering};
        struct FailedSink {
            closed: Arc<AtomicBool>,
            dropped: Option<oneshot::Sender<()>>,
        }
        impl Sink<Frame> for FailedSink {
            type Error = Error;
            fn poll_ready(self: Pin<&mut Self>, _: &mut Context<'_>) -> Poll<Result<()>> {
                Poll::Ready(Err(Error::Closed("test sink failed".into())))
            }
            fn start_send(self: Pin<&mut Self>, _: Frame) -> Result<()> {
                Err(Error::Closed("test sink failed".into()))
            }
            fn poll_flush(self: Pin<&mut Self>, _: &mut Context<'_>) -> Poll<Result<()>> {
                Poll::Ready(Err(Error::Closed("test sink failed".into())))
            }
            fn poll_close(self: Pin<&mut Self>, _: &mut Context<'_>) -> Poll<Result<()>> {
                self.closed.store(true, Ordering::SeqCst);
                Poll::Ready(Ok(()))
            }
        }
        impl Drop for FailedSink {
            fn drop(&mut self) {
                if let Some(done) = self.dropped.take() {
                    let _ = done.send(());
                }
            }
        }
        let closed = Arc::new(AtomicBool::new(false));
        let (done, dropped) = oneshot::channel();
        let link = from_frame_io(
            futures::stream::pending(),
            FailedSink {
                closed: closed.clone(),
                dropped: Some(done),
            },
            Role::Client,
            LinkMetrics {
                rtt: None,
                loss_rate: None,
                estimated_bandwidth: None,
                local_addr: None,
                peer_addr: None,
                kind: crate::TransportKind::Memory,
            },
        );
        let _stream = link.open_stream().await.unwrap();
        tokio::time::timeout(std::time::Duration::from_secs(1), link.closed())
            .await
            .unwrap();
        dropped.await.unwrap();
        assert!(!closed.load(Ordering::SeqCst));
    }

    #[test]
    fn codec_roundtrips_all_types() {
        let frames = [
            Frame::empty(FrameKind::Open, 1),
            Frame {
                kind: FrameKind::Data,
                stream_id: 2,
                payload: Bytes::from_static(b"payload"),
            },
            Frame::empty(FrameKind::Fin, 1),
            Frame::empty(FrameKind::Reset, 2),
            Frame {
                kind: FrameKind::Datagram,
                stream_id: 0,
                payload: Bytes::new(),
            },
            Frame {
                kind: FrameKind::Window,
                stream_id: 1,
                payload: Bytes::from_static(&[0, 4, 0, 0]),
            },
            Frame {
                kind: FrameKind::Ping,
                stream_id: 0,
                payload: Bytes::from_static(&[0; 8]),
            },
        ];
        for frame in frames {
            assert_eq!(decode(&encode(&frame).unwrap()).unwrap(), frame);
        }
        assert_eq!(
            encode(&Frame::empty(FrameKind::Open, 1)).unwrap().as_ref(),
            &[1, 0, 0, 0, 1, 0, 0, 0, 0]
        );
    }

    #[test]
    fn codec_rejects_untrusted_lengths_types_and_ids() {
        for input in [
            vec![],
            vec![0; 9],
            vec![8, 0, 0, 0, 1, 0, 0, 0, 0],
            vec![1, 0, 0, 0, 1, 255, 255, 255, 255],
            vec![1, 0, 0, 0, 1, 0, 0, 0, 0, 0],
        ] {
            assert!(decode(&input).is_err());
        }
        for frame in [
            Frame::empty(FrameKind::Open, 0),
            Frame::empty(FrameKind::Datagram, 1),
            Frame::empty(FrameKind::Window, 1),
            Frame {
                kind: FrameKind::Window,
                stream_id: 1,
                payload: Bytes::from_static(&[0; 4]),
            },
            Frame {
                kind: FrameKind::Data,
                stream_id: 1,
                payload: Bytes::from(vec![0; MAX_DATA_SIZE + 1]),
            },
            Frame {
                kind: FrameKind::Datagram,
                stream_id: 0,
                payload: Bytes::from(vec![0; MAX_DATAGRAM_SIZE + 1]),
            },
            Frame {
                kind: FrameKind::Fin,
                stream_id: 1,
                payload: Bytes::from_static(b"x"),
            },
        ] {
            assert!(encode(&frame).is_err());
        }
    }

    fn raw_link() -> (Box<dyn Link>, futures::channel::mpsc::Sender<Frame>) {
        let (sender, receiver) = futures::channel::mpsc::channel(4);
        let outgoing = futures::sink::drain().sink_map_err(|never| match never {});
        let link = from_frame_io(
            receiver.map(Ok),
            outgoing,
            Role::Server,
            LinkMetrics {
                rtt: None,
                loss_rate: None,
                estimated_bandwidth: None,
                local_addr: None,
                peer_addr: None,
                kind: crate::TransportKind::Memory,
            },
        );
        (link, sender)
    }

    #[tokio::test]
    async fn invalid_stream_sequences_close_the_link() {
        let data = || Frame {
            kind: FrameKind::Data,
            stream_id: 1,
            payload: Bytes::from_static(b"x"),
        };
        for frames in [
            vec![Frame::empty(FrameKind::Open, 2)],
            vec![
                Frame::empty(FrameKind::Open, 1),
                Frame::empty(FrameKind::Open, 1),
            ],
            vec![
                Frame::empty(FrameKind::Open, 1),
                Frame {
                    kind: FrameKind::Window,
                    stream_id: 1,
                    payload: Bytes::from_static(&[0, 0, 0, 1]),
                },
            ],
            vec![
                Frame::empty(FrameKind::Open, 1),
                Frame::empty(FrameKind::Fin, 1),
                data(),
            ],
            vec![data()],
        ] {
            let (link, mut peer) = raw_link();
            for frame in frames {
                peer.send(frame).await.unwrap();
            }
            tokio::time::timeout(std::time::Duration::from_secs(1), link.closed())
                .await
                .unwrap();
            assert!(link.open_stream().await.is_err());
        }
    }

    #[tokio::test]
    async fn a_peer_cannot_exceed_its_receive_window() {
        let (link, mut peer) = raw_link();
        peer.send(Frame::empty(FrameKind::Open, 1)).await.unwrap();
        for _ in 0..(STREAM_WINDOW / MAX_DATA_SIZE) {
            peer.send(Frame {
                kind: FrameKind::Data,
                stream_id: 1,
                payload: Bytes::from(vec![0; MAX_DATA_SIZE]),
            })
            .await
            .unwrap();
        }
        peer.send(Frame {
            kind: FrameKind::Data,
            stream_id: 1,
            payload: Bytes::from_static(b"x"),
        })
        .await
        .unwrap();
        tokio::time::timeout(std::time::Duration::from_secs(1), link.closed())
            .await
            .unwrap();
    }

    #[test]
    fn stream_halves_can_be_dropped_after_their_runtime() {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let (link, send, recv, peer) = runtime.block_on(async {
            let (link, peer) = raw_link();
            let (send, recv) = link.open_stream().await.unwrap();
            (link, send, recv, peer)
        });
        drop(runtime);
        drop((send, recv, link, peer));
    }
}
