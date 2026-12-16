use std::{
    future::Future,
    io,
    net::{SocketAddr, UdpSocket},
    pin::Pin,
    sync::{Arc, Mutex},
    time::Duration,
};

use quinn::{AsyncTimer, AsyncUdpSocket, Runtime, TokioRuntime};
use tokio::{
    runtime::Handle,
    sync::{oneshot, watch},
    task::JoinHandle,
    time::Instant,
};

use super::EndpointState;
use crate::udp::{MonitoredSocket, bind_socket};

const MIN_REBUILD_INTERVAL: Duration = Duration::from_secs(5);

pub(super) fn start(
    addr: SocketAddr,
    server: quinn::ServerConfig,
) -> io::Result<(watch::Receiver<EndpointState>, SocketAddr)> {
    let runtime = Handle::try_current().map_err(io::Error::other)?;
    let active = Binding::new(addr, &server, &runtime)?;
    let addr = active.socket.local_addr()?;
    Ok((supervise(active, addr, server, runtime), addr))
}

fn supervise(
    active: Binding,
    addr: SocketAddr,
    server: quinn::ServerConfig,
    runtime: Handle,
) -> watch::Receiver<EndpointState> {
    let (current, endpoint) = watch::channel(EndpointState {
        endpoint: active.endpoint.clone(),
        generation: 0,
    });
    runtime.spawn(recover(active, addr, server, runtime.clone(), current));
    endpoint
}

struct Binding {
    endpoint: quinn::Endpoint,
    socket: Arc<MonitoredSocket>,
    driver: JoinHandle<()>,
    send_failed: oneshot::Receiver<io::Error>,
}

impl Binding {
    fn new(addr: SocketAddr, server: &quinn::ServerConfig, runtime: &Handle) -> io::Result<Self> {
        let (report_failure, send_failed) = oneshot::channel();
        let socket = Arc::new(MonitoredSocket::new(bind_socket(addr)?, report_failure)?);
        let (driver_task, mut driver) = oneshot::channel();
        let endpoint = quinn::Endpoint::new_with_abstract_socket(
            quinn::EndpointConfig::default(),
            Some(server.clone()),
            socket.clone(),
            Arc::new(DriverRuntime {
                runtime: runtime.clone(),
                driver_task: Mutex::new(Some(driver_task)),
            }),
        )?;
        let driver = driver.try_recv().map_err(io::Error::other)?;
        Ok(Self {
            endpoint,
            socket,
            driver,
            send_failed,
        })
    }

    fn retire(self) {
        self.endpoint.close(0u32.into(), b"UDP endpoint replaced");
        self.driver.abort();
        self.socket.release();
    }
}

#[derive(Debug)]
struct DriverRuntime {
    runtime: Handle,
    driver_task: Mutex<Option<oneshot::Sender<JoinHandle<()>>>>,
}

impl Runtime for DriverRuntime {
    fn spawn(&self, future: Pin<Box<dyn Future<Output = ()> + Send>>) {
        let task = self.runtime.spawn(future);
        // Quinn spawns the endpoint driver during construction, before any connections exist.
        if let Some(driver) = self
            .driver_task
            .lock()
            .expect("QUIC driver lock poisoned")
            .take()
        {
            let _ = driver.send(task);
        }
    }

    fn new_timer(&self, deadline: std::time::Instant) -> Pin<Box<dyn AsyncTimer>> {
        let _entered = self.runtime.enter();
        TokioRuntime.new_timer(deadline)
    }

    fn wrap_udp_socket(&self, socket: UdpSocket) -> io::Result<Arc<dyn AsyncUdpSocket>> {
        let _entered = self.runtime.enter();
        TokioRuntime.wrap_udp_socket(socket)
    }

    fn now(&self) -> std::time::Instant {
        // Connection methods can be called from a runtime with a different clock.
        let _entered = self.runtime.enter();
        TokioRuntime.now()
    }
}

async fn recover(
    mut active: Binding,
    addr: SocketAddr,
    server: quinn::ServerConfig,
    runtime: Handle,
    current: watch::Sender<EndpointState>,
) {
    let mut next_rebuild = Instant::now();
    loop {
        let reason = tokio::select! {
            biased;
            _ = current.closed() => return,
            result = &mut active.driver => {
                if let Err(error) = result {
                    tracing::warn!(%error, local_addr = %addr, "QUIC endpoint driver task stopped");
                }
                "QUIC endpoint driver stopped".into()
            },
            Ok(error) = &mut active.send_failed => format!("UDP send failed on the local socket: {error}"),
        };
        // Old links and concurrent attempts can still hold the old Quinn handle.
        // Release its socket before binding, so the advertised port stays valid.
        active.retire();

        let mut retry = Duration::from_secs(1);
        loop {
            tokio::select! {
                biased;
                _ = current.closed() => return,
                _ = tokio::time::sleep_until(next_rebuild) => {},
            }
            match Binding::new(addr, &server, &runtime) {
                Ok(binding) => {
                    let generation = current.borrow().generation + 1;
                    current.send_replace(EndpointState {
                        endpoint: binding.endpoint.clone(),
                        generation,
                    });
                    tracing::info!(%reason, local_addr = %addr, "QUIC endpoint rebuilt");
                    active = binding;
                    next_rebuild = Instant::now() + MIN_REBUILD_INTERVAL;
                    break;
                }
                Err(error) => {
                    if retry == Duration::from_secs(1) {
                        tracing::warn!(%error, %reason, local_addr = %addr, "could not rebuild QUIC endpoint; retrying");
                    }
                    next_rebuild = Instant::now() + retry;
                    retry = (retry * 2).min(Duration::from_secs(30));
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use std::{net::Ipv4Addr, sync::atomic::Ordering};

    use bytes::Bytes;
    use tokio::task::AbortHandle;

    use super::*;
    use crate::{
        Link,
        quic::{QuicEndpoint, QuicLink, QuicOptions},
    };

    fn recovering(addr: &str) -> (QuicEndpoint, Arc<MonitoredSocket>, AbortHandle) {
        let (identity, transport, server) =
            QuicEndpoint::configuration([41; 32], QuicOptions::default()).unwrap();
        let runtime = Handle::current();
        let binding = Binding::new(addr.parse().unwrap(), &server, &runtime).unwrap();
        let socket = binding.socket.clone();
        let driver = binding.driver.abort_handle();
        let local_addr = socket.local_addr().unwrap();
        let endpoint = QuicEndpoint {
            endpoint: supervise(binding, local_addr, server, runtime),
            local_addr,
            identity,
            transport,
        };
        (endpoint, socket, driver)
    }

    fn peer() -> QuicEndpoint {
        QuicEndpoint::bind(
            "127.0.0.1:0".parse().unwrap(),
            [42; 32],
            QuicOptions::default(),
        )
        .unwrap()
    }

    fn ipv4_address(endpoint: &QuicEndpoint) -> SocketAddr {
        (Ipv4Addr::LOCALHOST, endpoint.local_addr().unwrap().port()).into()
    }

    async fn connect(dialer: &QuicEndpoint, listener: &QuicEndpoint) -> (QuicLink, QuicLink) {
        let (outgoing, incoming) = tokio::join!(
            dialer.connect(ipv4_address(listener), listener.public_key()),
            listener.accept(),
        );
        let (outgoing, incoming) = (outgoing.unwrap(), incoming.unwrap());
        assert_eq!(incoming.peer_public_key(), dialer.public_key());
        assert_eq!(outgoing.peer_public_key(), listener.public_key());
        assert_eq!(outgoing.metrics().local_addr, Some(dialer.local_addr));
        (outgoing, incoming)
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn driver_exit_rebuilds_on_the_same_port_while_old_links_are_held() {
        tokio::time::timeout(Duration::from_secs(5), async {
            let (endpoint, _old_socket, driver) = recovering("[::]:0");
            let peer = peer();
            let old_links = connect(&peer, &endpoint).await;
            let addr = ipv4_address(&endpoint);
            let accepting_clone = endpoint.clone();
            let accepting = accepting_clone.accept();
            tokio::pin!(accepting);
            assert!(futures::poll!(&mut accepting).is_pending());

            driver.abort();
            assert_eq!(endpoint.wait_for_recovery(0).await, Some(1));
            let (outgoing, incoming) =
                tokio::join!(peer.connect(addr, endpoint.public_key()), &mut accepting);
            assert_eq!(incoming.unwrap().peer_public_key(), peer.public_key());
            assert_eq!(outgoing.unwrap().metrics().peer_addr, Some(addr));
            connect(&endpoint, &peer).await;
            old_links.1.closed().await;
            assert_eq!(ipv4_address(&endpoint), addr);
        })
        .await
        .expect("endpoint should recover after the driver exits");
    }

    #[tokio::test]
    async fn persistent_send_failure_rebuilds_and_new_links_exchange_data() {
        tokio::time::timeout(Duration::from_secs(5), async {
            let (endpoint, socket, _driver) = recovering("127.0.0.1:0");
            let peer = peer();
            let old_addr = endpoint.local_addr().unwrap();
            let (old_link, _peer_link) = connect(&endpoint, &peer).await;
            socket.fail_sends.store(true, Ordering::Relaxed);
            let send = async {
                loop {
                    let _ = old_link.send_datagram(Bytes::from_static(b"probe")).await;
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
            };
            tokio::select! {
                generation = endpoint.wait_for_recovery(0) => assert_eq!(generation, Some(1)),
                _ = send => unreachable!(),
            }
            assert_eq!(endpoint.local_addr().unwrap(), old_addr);
            let (outgoing, incoming) = connect(&peer, &endpoint).await;
            incoming
                .send_datagram(Bytes::from_static(b"recovered"))
                .await
                .unwrap();
            assert_eq!(outgoing.recv_datagram().await.unwrap(), &b"recovered"[..]);
        })
        .await
        .expect("endpoint should recover after the socket loses the ability to send");
    }
}
