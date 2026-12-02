use async_trait::async_trait;
use bytes::Bytes;
use futures::{FutureExt, task::AtomicWaker};
use kd_transport::{BoxRecvStream, BoxSendStream, Link, LinkMetrics};
use std::{
    pin::Pin,
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicU8, Ordering},
    },
    task::{Context, Poll},
};
use tokio::{
    io::{AsyncRead, AsyncWrite, ReadBuf},
    sync::Notify,
};

#[derive(Default)]
pub struct Gate {
    pub stage: AtomicU8,
    pub entered: Notify,
    pub completed: Notify,
    released: AtomicBool,
    waker: AtomicWaker,
}
impl Gate {
    pub fn arm(&self, stage: u8) {
        let _ = self.completed.notified().now_or_never();
        self.released.store(false, Ordering::SeqCst);
        self.stage.store(stage, Ordering::SeqCst);
    }
    pub fn release(&self) {
        self.released.store(true, Ordering::SeqCst);
        self.waker.wake();
    }
    fn poll(&self, cx: &mut Context<'_>) -> Poll<()> {
        self.waker.register(cx.waker());
        if self.released.load(Ordering::SeqCst) {
            Poll::Ready(())
        } else {
            self.entered.notify_one();
            Poll::Pending
        }
    }
}
pub struct GatedLink {
    pub link: Box<dyn Link>,
    pub gate: Arc<Gate>,
}
struct Reader {
    inner: BoxRecvStream,
    gate: Arc<Gate>,
}
impl AsyncRead for Reader {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buffer: &mut ReadBuf<'_>,
    ) -> Poll<std::io::Result<()>> {
        if self.gate.poll(cx).is_pending() {
            return Poll::Pending;
        }
        Pin::new(&mut self.inner).poll_read(cx, buffer)
    }
}
struct Writer {
    inner: BoxSendStream,
    gate: Arc<Gate>,
    stage: u8,
    written: usize,
}
impl AsyncWrite for Writer {
    fn poll_write(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        bytes: &[u8],
    ) -> Poll<std::io::Result<usize>> {
        if (self.stage == 2 || (self.stage == 3 && self.written >= 6))
            && self.gate.poll(cx).is_pending()
        {
            return Poll::Pending;
        }
        let bytes = if self.stage == 3 && self.written < 6 {
            &bytes[..bytes.len().min(6 - self.written)]
        } else {
            bytes
        };
        match Pin::new(&mut self.inner).poll_write(cx, bytes) {
            Poll::Ready(Ok(count)) => {
                self.written += count;
                Poll::Ready(Ok(count))
            }
            other => other,
        }
    }
    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        if self.stage == 4 && self.gate.poll(cx).is_pending() {
            return Poll::Pending;
        }
        let result = Pin::new(&mut self.inner).poll_flush(cx);
        if result.is_ready() {
            self.gate.completed.notify_one();
        }
        result
    }
    fn poll_shutdown(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.inner).poll_shutdown(cx)
    }
}
#[async_trait]
impl Link for GatedLink {
    async fn open_stream(&self) -> kd_transport::Result<(BoxSendStream, BoxRecvStream)> {
        let stage = self.gate.stage.swap(0, Ordering::SeqCst);
        if stage == 1 {
            futures::future::poll_fn(|cx| self.gate.poll(cx)).await;
        }
        let (writer, reader) = self.link.open_stream().await?;
        if stage == 0 {
            Ok((writer, reader))
        } else {
            Ok((
                Box::new(Writer {
                    inner: writer,
                    gate: self.gate.clone(),
                    stage,
                    written: 0,
                }),
                reader,
            ))
        }
    }
    async fn accept_stream(&self) -> kd_transport::Result<(BoxSendStream, BoxRecvStream)> {
        let (send, recv) = self.link.accept_stream().await?;
        if self
            .gate
            .stage
            .compare_exchange(5, 0, Ordering::SeqCst, Ordering::SeqCst)
            .is_ok()
        {
            Ok((
                send,
                Box::new(Reader {
                    inner: recv,
                    gate: self.gate.clone(),
                }),
            ))
        } else {
            Ok((send, recv))
        }
    }
    fn max_datagram_size(&self) -> Option<usize> {
        self.link.max_datagram_size()
    }
    async fn send_datagram(&self, bytes: Bytes) -> kd_transport::Result<()> {
        self.link.send_datagram(bytes).await
    }
    async fn recv_datagram(&self) -> kd_transport::Result<Bytes> {
        self.link.recv_datagram().await
    }
    fn metrics(&self) -> LinkMetrics {
        self.link.metrics()
    }
    fn close(&self, reason: &str) {
        self.link.close(reason)
    }
    async fn closed(&self) {
        self.link.closed().await
    }
}
