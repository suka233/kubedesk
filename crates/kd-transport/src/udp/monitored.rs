use std::{
    future::Future,
    io::{self, IoSliceMut},
    net::{Ipv4Addr, SocketAddr, UdpSocket},
    pin::Pin,
    sync::{Arc, Mutex, RwLock},
    task::{Context, Poll, Wake, Waker, ready},
    time::{Duration, Instant},
};

use quinn::{
    AsyncUdpSocket, UdpPoller,
    udp::{RecvMeta, Transmit, UdpSocketState},
};
use tokio::{
    io::Interest,
    sync::{Notify, futures::OwnedNotified, oneshot},
};

const SEND_FAILURE_INTERVAL: Duration = Duration::from_secs(1);
const SEND_LOG_INTERVAL: Duration = Duration::from_secs(60);
static LAST_SEND_WARNING: Mutex<Option<Instant>> = Mutex::new(None);
static LAST_UNREACHABLE_LOG: Mutex<Option<Instant>> = Mutex::new(None);
#[cfg(target_os = "macos")]
static LOCAL_NETWORK_WARNING: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

/// Keeps socket ownership separate from the Quinn connections that use it.
#[derive(Debug)]
pub(crate) struct MonitoredSocket {
    io: RwLock<Option<tokio::net::UdpSocket>>,
    state: UdpSocketState,
    addr: SocketAddr,
    probe_addr: SocketAddr,
    writable: Arc<Notify>,
    write_waker: Waker,
    failures: Mutex<SendFailures>,
    #[cfg(test)]
    pub(crate) fail_sends: std::sync::atomic::AtomicBool,
}

#[derive(Debug)]
struct SendFailures {
    first: Option<Instant>,
    count: u32,
    notify: Option<oneshot::Sender<io::Error>>,
}

impl MonitoredSocket {
    pub(crate) fn new(socket: UdpSocket, failed: oneshot::Sender<io::Error>) -> io::Result<Self> {
        let addr = socket.local_addr()?;
        let probe_addr = if addr.ip().is_unspecified() {
            let loopback = Ipv4Addr::LOCALHOST;
            let ip = if addr.is_ipv6() {
                loopback.to_ipv6_mapped().into()
            } else {
                loopback.into()
            };
            SocketAddr::new(ip, addr.port())
        } else {
            addr
        };
        let writable = Arc::new(Notify::new());
        Ok(Self {
            state: UdpSocketState::new((&socket).into())?,
            io: RwLock::new(Some(tokio::net::UdpSocket::from_std(socket)?)),
            addr,
            probe_addr,
            write_waker: Waker::from(Arc::new(WriteWake(writable.clone()))),
            writable,
            failures: Mutex::new(SendFailures {
                first: None,
                count: 0,
                notify: Some(failed),
            }),
            #[cfg(test)]
            fail_sends: std::sync::atomic::AtomicBool::new(false),
        })
    }

    pub(crate) fn release(&self) {
        self.io.write().expect("UDP socket lock poisoned").take();
        self.writable.notify_waiters();
    }

    fn poll_send_ready(&self) -> Poll<io::Result<()>> {
        let io = self.io.read().expect("UDP socket lock poisoned");
        let socket = io.as_ref().ok_or_else(socket_closed)?;
        socket.poll_send_ready(&mut Context::from_waker(&self.write_waker))
    }

    fn send(&self, socket: &tokio::net::UdpSocket, transmit: &Transmit<'_>) -> io::Result<()> {
        #[cfg(test)]
        if self.fail_sends.load(std::sync::atomic::Ordering::Relaxed) {
            return Err(io::ErrorKind::AddrNotAvailable.into());
        }
        self.state.try_send(socket.into(), transmit)
    }

    fn record_failure(
        &self,
        socket: &tokio::net::UdpSocket,
        transmit: &Transmit<'_>,
        error: io::Error,
    ) {
        #[cfg(target_os = "macos")]
        if local_network_unreachable(transmit.destination, &error)
            && !LOCAL_NETWORK_WARNING.swap(true, std::sync::atomic::Ordering::Relaxed)
        {
            tracing::warn!(target: "quinn_udp", %error, destination = %transmit.destination,
                source_ip = ?transmit.src_ip, "UDP send failed; macOS local network permission may be denied");
        }

        let now = Instant::now();
        let unreachable = unreachable_ula(transmit.destination, error.kind());
        let last_logged = if unreachable {
            &LAST_UNREACHABLE_LOG
        } else {
            &LAST_SEND_WARNING
        };
        let mut last_logged = last_logged.lock().expect("send warning lock poisoned");
        if last_logged.is_none_or(|last| now.duration_since(last) >= SEND_LOG_INTERVAL) {
            *last_logged = Some(now);
            if unreachable {
                tracing::debug!(target: "quinn_udp", %error, errno = error.raw_os_error(),
                    local_addr = %self.addr, destination = %transmit.destination,
                    source_ip = ?transmit.src_ip, bytes = transmit.contents.len(), "UDP destination unreachable");
            } else {
                tracing::warn!(target: "quinn_udp", %error, errno = error.raw_os_error(),
                    local_addr = %self.addr, destination = %transmit.destination,
                    source_ip = ?transmit.src_ip, bytes = transmit.contents.len(), "UDP send failed");
            }
        }
        drop(last_logged);

        let mut failures = self.failures.lock().expect("send failure lock poisoned");
        let first = *failures.first.get_or_insert(now);
        failures.count = failures.count.saturating_add(1);
        if failures.count < 3 || now.duration_since(first) < SEND_FAILURE_INTERVAL {
            return;
        }
        failures.first = None;
        failures.count = 0;

        // An unreachable peer or an MTU probe can fail on a working socket.
        // Confirm with a small packet sent from this socket to its own address.
        let probe = Transmit {
            destination: self.probe_addr,
            ecn: None,
            contents: &[0],
            segment_size: None,
            src_ip: Some(self.probe_addr.ip().to_canonical()),
        };
        if let Err(probe_error) = self.send(socket, &probe)
            && probe_error.kind() != io::ErrorKind::WouldBlock
            && let Some(notify) = failures.notify.take()
        {
            let _ = notify.send(probe_error);
        }
    }
}

#[cfg(target_os = "macos")]
fn local_network_unreachable(destination: SocketAddr, error: &io::Error) -> bool {
    // Darwin's EHOSTUNREACH. Inspect the errno before classifying the destination.
    const EHOSTUNREACH: i32 = 65;
    error.raw_os_error() == Some(EHOSTUNREACH)
        && match destination.ip().to_canonical() {
            std::net::IpAddr::V4(ip) => ip.is_private() || ip.is_link_local(),
            // ULAs are left out: overlay networks use them and fail with the same errno when down.
            std::net::IpAddr::V6(ip) => ip.is_unicast_link_local(),
        }
}

fn unreachable_ula(destination: SocketAddr, kind: io::ErrorKind) -> bool {
    matches!(destination.ip(), std::net::IpAddr::V6(ip) if ip.is_unique_local())
        && matches!(
            kind,
            io::ErrorKind::NetworkUnreachable | io::ErrorKind::HostUnreachable
        )
}

fn socket_closed() -> io::Error {
    io::Error::new(io::ErrorKind::NotConnected, "UDP socket replaced")
}

impl AsyncUdpSocket for MonitoredSocket {
    fn create_io_poller(self: Arc<Self>) -> Pin<Box<dyn UdpPoller>> {
        Box::pin(WritePoller {
            socket: self,
            ready: None,
        })
    }

    fn try_send(&self, transmit: &Transmit<'_>) -> io::Result<()> {
        let io = self.io.read().expect("UDP socket lock poisoned");
        let socket = io.as_ref().ok_or_else(socket_closed)?;
        socket.try_io(Interest::WRITABLE, || match self.send(socket, transmit) {
            Ok(()) => {
                let mut failures = self.failures.lock().expect("send failure lock poisoned");
                failures.first = None;
                failures.count = 0;
                Ok(())
            }
            Err(error) if error.kind() == io::ErrorKind::WouldBlock => Err(error),
            Err(error) => {
                self.record_failure(socket, transmit, error);
                // Let QUIC retransmit failed datagrams while checking the shared socket.
                Ok(())
            }
        })
    }

    fn poll_recv(
        &self,
        cx: &mut Context<'_>,
        bufs: &mut [IoSliceMut<'_>],
        meta: &mut [RecvMeta],
    ) -> Poll<io::Result<usize>> {
        let io = self.io.read().expect("UDP socket lock poisoned");
        let socket = io.as_ref().ok_or_else(socket_closed)?;
        loop {
            ready!(socket.poll_recv_ready(cx))?;
            match socket.try_io(Interest::READABLE, || {
                self.state.recv(socket.into(), bufs, meta)
            }) {
                Err(error)
                    if matches!(
                        error.kind(),
                        io::ErrorKind::WouldBlock | io::ErrorKind::ConnectionRefused
                    ) =>
                {
                    continue;
                }
                result => return Poll::Ready(result),
            }
        }
    }

    fn local_addr(&self) -> io::Result<SocketAddr> {
        Ok(self.addr)
    }

    fn max_transmit_segments(&self) -> usize {
        self.state.max_gso_segments()
    }

    fn max_receive_segments(&self) -> usize {
        self.state.gro_segments()
    }

    fn may_fragment(&self) -> bool {
        self.state.may_fragment()
    }
}

#[derive(Debug)]
struct WriteWake(Arc<Notify>);

impl Wake for WriteWake {
    fn wake(self: Arc<Self>) {
        self.wake_by_ref();
    }

    fn wake_by_ref(self: &Arc<Self>) {
        self.0.notify_waiters();
    }
}

#[derive(Debug)]
struct WritePoller {
    socket: Arc<MonitoredSocket>,
    ready: Option<Pin<Box<OwnedNotified>>>,
}

impl UdpPoller for WritePoller {
    fn poll_writable(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        let this = self.get_mut();
        loop {
            if let Poll::Ready(result) = this.socket.poll_send_ready() {
                this.ready = None;
                return Poll::Ready(result);
            }
            // Tokio's manual readiness API keeps just one write waker. Fan it
            // out to each Quinn connection without retaining the old UDP socket.
            let waiter = this
                .ready
                .get_or_insert_with(|| Box::pin(this.socket.writable.clone().notified_owned()));
            if waiter.as_mut().poll(cx).is_ready() {
                this.ready = None;
                continue;
            }
            let result = this.socket.poll_send_ready();
            if result.is_ready() {
                this.ready = None;
            }
            return result;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unreachable_ula_is_logged_as_a_route_failure() {
        let ula = std::net::Ipv6Addr::from_bits(0xfdu128 << 120);
        assert!(unreachable_ula(
            (ula, 9).into(),
            io::ErrorKind::NetworkUnreachable
        ));
        assert!(unreachable_ula(
            (ula, 9).into(),
            io::ErrorKind::HostUnreachable
        ));
        assert!(!unreachable_ula(
            (ula, 9).into(),
            io::ErrorKind::AddrNotAvailable
        ));
        assert!(!unreachable_ula(
            (Ipv4Addr::LOCALHOST, 9).into(),
            io::ErrorKind::NetworkUnreachable
        ));
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn local_permission_warning_requires_a_local_peer_and_host_unreachable_errno() {
        use std::net::{IpAddr, Ipv6Addr};

        let error = io::Error::from_raw_os_error(65);
        for ip in [
            IpAddr::V4(Ipv4Addr::from_bits(10 << 24)),
            IpAddr::V4(Ipv4Addr::from_bits(0xa9fe << 16)),
            IpAddr::V6(Ipv4Addr::from_bits(10 << 24).to_ipv6_mapped()),
            IpAddr::V6(Ipv6Addr::from_bits(0xfe80 << 112)),
        ] {
            let destination = SocketAddr::new(ip, 9);
            assert!(local_network_unreachable(destination, &error));
            assert!(!local_network_unreachable(
                destination,
                &io::Error::from_raw_os_error(51)
            ));
        }
        for destination in [
            "192.0.2.1:9",
            "127.0.0.1:9",
            "[::1]:9",
            "[fd7a:115c:a1e0::1]:9",
        ] {
            assert!(!local_network_unreachable(
                destination.parse().unwrap(),
                &error
            ));
        }
    }

    #[tokio::test]
    async fn repeated_peer_errors_do_not_replace_a_working_socket() {
        for addr in ["127.0.0.1:0", "[::]:0"] {
            let (notify, mut failure) = oneshot::channel();
            let socket = MonitoredSocket::new(
                super::super::bind_socket(addr.parse().unwrap()).unwrap(),
                notify,
            )
            .unwrap();
            {
                let mut failures = socket.failures.lock().unwrap();
                failures.first = Some(Instant::now() - SEND_FAILURE_INTERVAL);
                failures.count = 2;
            }
            let transmit = Transmit {
                destination: "192.0.2.1:9".parse().unwrap(),
                src_ip: None,
                ecn: None,
                contents: &[0],
                segment_size: None,
            };
            let io = socket.io.read().unwrap();
            socket.record_failure(
                io.as_ref().unwrap(),
                &transmit,
                io::ErrorKind::NetworkUnreachable.into(),
            );
            assert!(
                matches!(failure.try_recv(), Err(oneshot::error::TryRecvError::Empty)),
                "{addr}"
            );
        }
    }
}
