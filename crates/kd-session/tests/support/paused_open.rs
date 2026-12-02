use async_trait::async_trait;
use bytes::Bytes;
use kd_transport::{BoxRecvStream, BoxSendStream, Link, LinkMetrics, Result};
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};
use tokio::sync::Notify;

#[derive(Default)]
pub struct OpenGate {
    pub armed: AtomicBool,
    pub entered: Notify,
    pub resume: Notify,
}

pub struct PausedOpen {
    pub link: Box<dyn Link>,
    pub gate: Arc<OpenGate>,
}

#[async_trait]
impl Link for PausedOpen {
    async fn open_stream(&self) -> Result<(BoxSendStream, BoxRecvStream)> {
        if self.gate.armed.swap(false, Ordering::SeqCst) {
            self.gate.entered.notify_one();
            self.gate.resume.notified().await;
        }
        self.link.open_stream().await
    }
    async fn accept_stream(&self) -> Result<(BoxSendStream, BoxRecvStream)> {
        self.link.accept_stream().await
    }
    fn max_datagram_size(&self) -> Option<usize> {
        self.link.max_datagram_size()
    }
    async fn send_datagram(&self, data: Bytes) -> Result<()> {
        self.link.send_datagram(data).await
    }
    async fn recv_datagram(&self) -> Result<Bytes> {
        self.link.recv_datagram().await
    }
    fn metrics(&self) -> LinkMetrics {
        self.link.metrics()
    }
    fn close(&self, reason: &str) {
        self.link.close(reason);
    }
    async fn closed(&self) {
        self.link.closed().await;
    }
}
