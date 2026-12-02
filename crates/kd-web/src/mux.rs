use std::collections::{BTreeMap, VecDeque};

use bytes::{Buf, Bytes, BytesMut};
use kd_transport::mux_codec::{self, Frame, FrameKind, MAX_DATA_SIZE, STREAM_WINDOW};

use crate::{Error, Result};

const MAX_STREAMS: usize = 32;
const MAX_QUEUED: usize = 1024 * 1024;

struct Stream {
    credit: usize,
    remaining: usize,
    pending: BytesMut,
    local_fin: bool,
    remote_fin: bool,
    reset: bool,
}

impl Default for Stream {
    fn default() -> Self {
        Self {
            credit: STREAM_WINDOW,
            remaining: STREAM_WINDOW,
            pending: BytesMut::new(),
            local_fin: false,
            remote_fin: false,
            reset: false,
        }
    }
}

/// A browser owns one client-side multiplexer per WebSocket.
pub(crate) struct Mux {
    streams: BTreeMap<u32, Stream>,
    next: u32,
    last_peer: u32,
    outgoing: VecDeque<Vec<u8>>,
    queued: usize,
}

impl Mux {
    pub fn new() -> Self {
        Self {
            streams: BTreeMap::new(),
            next: 1,
            last_peer: 0,
            outgoing: VecDeque::new(),
            queued: 0,
        }
    }

    fn frame(&mut self, kind: FrameKind, id: u32, payload: Bytes) -> Result<()> {
        let bytes = mux_codec::encode(&Frame {
            kind,
            stream_id: id,
            payload,
        })?;
        if self.queued + bytes.len() > MAX_QUEUED {
            return Err(Error::QueueFull);
        }
        self.queued += bytes.len();
        self.outgoing.push_back(bytes.to_vec());
        Ok(())
    }

    pub fn open(&mut self) -> Result<u32> {
        if self.streams.len() >= MAX_STREAMS {
            return Err(Error::Protocol("too many streams"));
        }
        let id = self.next;
        self.next = id
            .checked_add(2)
            .ok_or(Error::Protocol("stream IDs exhausted"))?;
        self.streams.insert(id, Stream::default());
        self.frame(FrameKind::Open, id, Bytes::new())?;
        Ok(id)
    }

    pub fn write(&mut self, id: u32, bytes: &[u8]) -> Result<()> {
        let queued: usize = self
            .streams
            .values()
            .map(|stream| stream.pending.len())
            .sum();
        if queued + bytes.len() + self.queued > MAX_QUEUED {
            return Err(Error::QueueFull);
        }
        let stream = self
            .streams
            .get_mut(&id)
            .ok_or(Error::Protocol("unknown stream"))?;
        if stream.local_fin || stream.reset {
            return Err(Error::Closed);
        }
        stream.pending.extend_from_slice(bytes);
        self.flush(id)
    }

    fn flush(&mut self, id: u32) -> Result<()> {
        loop {
            let stream = self.streams.get_mut(&id).expect("registered stream");
            let size = stream.credit.min(stream.pending.len()).min(MAX_DATA_SIZE);
            if size == 0 {
                return Ok(());
            }
            stream.credit -= size;
            let bytes = stream.pending.split_to(size).freeze();
            self.frame(FrameKind::Data, id, bytes)?;
        }
    }

    pub fn fin(&mut self, id: u32) -> Result<()> {
        let stream = self
            .streams
            .get_mut(&id)
            .ok_or(Error::Protocol("unknown stream"))?;
        if !stream.pending.is_empty() || stream.local_fin {
            return Err(Error::Protocol("premature or repeated FIN"));
        }
        stream.local_fin = true;
        self.frame(FrameKind::Fin, id, Bytes::new())
    }

    pub fn reset(&mut self, id: u32) -> Result<()> {
        if let Some(stream) = self.streams.get_mut(&id) {
            stream.reset = true;
            stream.pending.clear();
        }
        self.frame(FrameKind::Reset, id, Bytes::new())
    }

    /// Returns a validated frame. DATA is consumed before credit is returned.
    pub fn receive(&mut self, bytes: &[u8]) -> Result<Option<Frame>> {
        let frame = mux_codec::decode(bytes)?;
        let id = frame.stream_id;
        match frame.kind {
            FrameKind::Open => {
                if id % 2 != 0 || id <= self.last_peer || self.streams.len() >= MAX_STREAMS {
                    return Err(Error::Protocol("invalid peer stream ID or stream limit"));
                }
                self.last_peer = id;
                self.streams.insert(id, Stream::default());
            }
            FrameKind::Datagram | FrameKind::Ping => {}
            _ => {
                let stream = self
                    .streams
                    .get_mut(&id)
                    .ok_or(Error::Protocol("unknown stream"))?;
                if stream.reset {
                    return Ok(None);
                }
                match frame.kind {
                    FrameKind::Data => {
                        if stream.remote_fin || frame.payload.len() > stream.remaining {
                            return Err(Error::Protocol(
                                "data after FIN or receive window exceeded",
                            ));
                        }
                        stream.remaining -= frame.payload.len();
                    }
                    FrameKind::Window => {
                        let credit = frame.payload.as_ref().get_u32() as usize;
                        if credit > STREAM_WINDOW - stream.credit {
                            return Err(Error::Protocol("excess stream credit"));
                        }
                        stream.credit += credit;
                        self.flush(id)?;
                    }
                    FrameKind::Fin => {
                        if stream.remote_fin {
                            return Err(Error::Protocol("repeated FIN"));
                        }
                        stream.remote_fin = true;
                    }
                    FrameKind::Reset => {
                        stream.reset = true;
                        stream.pending.clear();
                    }
                    _ => unreachable!(),
                }
            }
        }
        Ok(Some(frame))
    }

    pub fn consumed(&mut self, id: u32, size: usize) -> Result<()> {
        if size == 0 {
            return Ok(());
        }
        let stream = self
            .streams
            .get_mut(&id)
            .ok_or(Error::Protocol("unknown stream"))?;
        if size > STREAM_WINDOW - stream.remaining {
            return Err(Error::Protocol("invalid consumed credit"));
        }
        stream.remaining += size;
        // Every accepted DATA frame is synchronously consumed by the bounded
        // protocol parser before advertising the same amount of new credit.
        self.frame(
            FrameKind::Window,
            id,
            Bytes::copy_from_slice(&(size as u32).to_be_bytes()),
        )
    }

    pub fn take_output(&mut self) -> Option<Vec<u8>> {
        let bytes = self.outgoing.pop_front()?;
        self.queued -= bytes.len();
        Some(bytes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(kind: FrameKind, id: u32, payload: Bytes) -> Bytes {
        mux_codec::encode(&Frame {
            kind,
            stream_id: id,
            payload,
        })
        .unwrap()
    }

    #[test]
    fn writes_stop_at_credit_and_resume_only_after_valid_window() {
        let mut mux = Mux::new();
        let id = mux.open().unwrap();
        mux.write(id, &vec![9; STREAM_WINDOW + 32]).unwrap();
        let mut count = 0;
        while let Some(bytes) = mux.take_output() {
            let frame = mux_codec::decode(&bytes).unwrap();
            if frame.kind == FrameKind::Data {
                count += frame.payload.len();
            }
        }
        assert_eq!(count, STREAM_WINDOW);
        assert!(mux.fin(id).is_err());
        mux.receive(&frame(
            FrameKind::Window,
            id,
            Bytes::copy_from_slice(&64_u32.to_be_bytes()),
        ))
        .unwrap();
        assert_eq!(
            mux_codec::decode(&mux.take_output().unwrap())
                .unwrap()
                .payload
                .len(),
            32
        );
        assert!(
            mux.receive(&frame(
                FrameKind::Window,
                id,
                Bytes::copy_from_slice(&(STREAM_WINDOW as u32).to_be_bytes())
            ))
            .is_err()
        );
    }

    #[test]
    fn receiver_cannot_exceed_its_window_or_write_after_fin() {
        let mut mux = Mux::new();
        mux.receive(&frame(FrameKind::Open, 2, Bytes::new()))
            .unwrap();
        let data = frame(FrameKind::Data, 2, Bytes::from(vec![1; MAX_DATA_SIZE]));
        for _ in 0..STREAM_WINDOW / MAX_DATA_SIZE {
            mux.receive(&data).unwrap();
        }
        assert!(mux.receive(&data).is_err());
        mux.consumed(2, MAX_DATA_SIZE).unwrap();
        mux.receive(&data).unwrap();
        mux.receive(&frame(FrameKind::Fin, 2, Bytes::new()))
            .unwrap();
        assert!(mux.receive(&data).is_err());
        assert!(
            mux.receive(&frame(FrameKind::Open, 2, Bytes::new()))
                .is_err()
        );
    }

    #[test]
    fn unknown_streams_and_excess_queueing_are_rejected() {
        let mut mux = Mux::new();
        assert!(
            mux.receive(&frame(FrameKind::Data, 2, Bytes::new()))
                .is_err()
        );
        let id = mux.open().unwrap();
        assert!(matches!(
            mux.write(id, &vec![0; MAX_QUEUED + 1]),
            Err(Error::QueueFull)
        ));
        mux.reset(id).unwrap();
        assert!(
            mux.receive(&frame(FrameKind::Data, id, Bytes::new()))
                .unwrap()
                .is_none()
        );
    }
}
