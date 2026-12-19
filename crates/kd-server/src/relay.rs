use base64::{Engine, prelude::BASE64_URL_SAFE_NO_PAD};
use std::{
    collections::HashMap,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use futures::{FutureExt, StreamExt};
use kd_crypto::PublicIdentity;
use kd_proto::v1::{PeerRole, RelayBind, RelayBound, rendezvous_message::Payload};
use kd_transport::{BoxRecvStream, BoxSendStream, Link};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    sync::{Mutex, oneshot, watch},
    task::JoinSet,
    time::Instant,
};

use crate::{State, platform::RelayTraffic, wire::Channel};

type Token = [u8; 16];

struct Ticket {
    expires: Instant,
    peers: [PublicIdentity; 2],
    claimed: [bool; 2],
    managed: bool,
}

#[derive(Default)]
struct TicketBook {
    tickets: HashMap<Token, Ticket>,
}

impl TicketBook {
    fn issue(
        &mut self,
        controller: PublicIdentity,
        device: PublicIdentity,
        managed: bool,
        now: Instant,
    ) -> Result<Token> {
        let token = loop {
            let mut token = [0; 16];
            getrandom::getrandom(&mut token)
                .map_err(|_| anyhow::anyhow!("random source unavailable"))?;
            if !self.tickets.contains_key(&token) {
                break token;
            }
        };
        self.tickets.insert(
            token,
            Ticket {
                expires: now + Duration::from_secs(60),
                peers: [controller, device],
                claimed: [false; 2],
                managed,
            },
        );
        Ok(token)
    }

    // Claims are atomic with insertion/removal of the waiting link by the caller.
    fn claim(
        &mut self,
        token: &Token,
        role: PeerRole,
        key: PublicIdentity,
        now: Instant,
    ) -> Result<Option<Ticket>> {
        let slot = match role {
            PeerRole::Controller => 0,
            PeerRole::Device => 1,
            PeerRole::Unspecified => bail!("invalid relay role"),
        };
        let ticket = self
            .tickets
            .get_mut(token)
            .context("unknown or consumed relay token")?;
        ensure!(now < ticket.expires, "expired relay token");
        ensure!(
            key == ticket.peers[slot],
            "relay identity does not own this role"
        );
        ensure!(!ticket.claimed[slot], "relay role already bound");
        ticket.claimed[slot] = true;
        if ticket.claimed.iter().all(|claimed| *claimed) {
            Ok(self.tickets.remove(token))
        } else {
            ticket.expires = ticket.expires.min(now + Duration::from_secs(30));
            Ok(None)
        }
    }
}

struct Waiting {
    channel: Channel,
    /// Signalled when the second peer claims the token and forwarding starts.
    paired: oneshot::Sender<()>,
    /// Signalled when forwarding has finished.
    complete: oneshot::Sender<()>,
}

#[derive(Default)]
pub(crate) struct Relays {
    book: TicketBook,
    waiting: HashMap<Token, Waiting>,
}

impl Relays {
    pub fn issue(
        &mut self,
        controller: PublicIdentity,
        device: PublicIdentity,
        managed: bool,
    ) -> Result<Token> {
        // A bounded cache also limits unaffiliated, unconsumed connection plans.
        self.expire(Instant::now());
        ensure!(
            self.book.tickets.len() < 4096,
            "relay ticket capacity reached"
        );
        self.book.issue(controller, device, managed, Instant::now())
    }

    pub fn cancel(&mut self, token: &Token) {
        self.book.tickets.remove(token);
        if let Some(waiting) = self.waiting.remove(token) {
            waiting.channel.link.close("relay reservation ended");
        }
    }

    pub fn expire(&mut self, now: Instant) {
        let expired: Vec<Token> = self
            .book
            .tickets
            .iter()
            .filter(|(_, ticket)| now >= ticket.expires)
            .map(|(token, _)| *token)
            .collect();
        for token in expired {
            self.cancel(&token);
        }
    }

    pub fn close(&mut self) {
        for (_, waiting) in self.waiting.drain() {
            waiting.channel.link.close("server shutdown");
        }
        self.book.tickets.clear();
    }
}

pub(crate) async fn bind(state: &Arc<State>, channel: Channel, bind: RelayBind) -> Result<()> {
    let token: Token = bind
        .token
        .as_slice()
        .try_into()
        .context("invalid relay token length")?;
    let role = PeerRole::try_from(bind.role).context("invalid relay role")?;
    let link = channel.link.clone();
    let key = channel.noise.peer_identity();
    let mut shutdown = state.shutdown.subscribe();
    let mut relays = state.relays.lock().await;
    relays.expire(Instant::now());
    if let Some(ticket) = relays.book.claim(&token, role, key, Instant::now())? {
        let waiting = relays
            .waiting
            .remove(&token)
            .context("relay reservation missing")?;
        drop(relays);
        let Waiting {
            channel: waiting_channel,
            paired,
            complete,
        } = waiting;
        let _ = paired.send(());
        let session_id = BASE64_URL_SAFE_NO_PAD.encode(token);
        let mut sessions = state.sessions.lock().await;
        // A relay candidate may lose to a direct path. With platform accounting,
        // the authenticated device report confirms the selected path.
        let updated = sqlx::query(
            "UPDATE sessions SET path = 'relay', confirmed = ? WHERE id = ? AND ended_at IS NULL AND confirmed = 0",
        )
        .bind(state.platform.is_none())
        .bind(&session_id)
        .execute(&state.store.pool)
        .await?
        .rows_affected();
        ensure!(updated == 1, "session is no longer available for relay");
        let (aggregate, session, traffic) = if let Some(runtime) = &state.platform {
            (
                runtime.aggregate_limit.clone(),
                (!ticket.managed).then(|| RateLimiter::with_rate(runtime.session_rate.clone())),
                Some(runtime.relay.clone()),
            )
        } else {
            let rate = state.relay_rate.load(Ordering::Relaxed);
            (Arc::new(RateLimiter::new(rate)), None, None)
        };
        let limiter = Arc::new(SessionBudget {
            aggregate,
            session,
            bytes: Arc::new(AtomicU64::new(0)),
            traffic,
        });
        sessions.links.insert(
            session_id.clone(),
            crate::SessionLinks {
                a: waiting_channel.link.clone(),
                b: channel.link.clone(),
                bytes: limiter.bytes.clone(),
                ended: watch::channel(false).0,
                tenant_termination: false,
            },
        );
        drop(sessions);
        let result = pair(waiting_channel, channel, limiter.clone(), &mut shutdown).await;
        let shutting_down = *shutdown.borrow();
        if let Err(error) = crate::api::activity::finish_relay(
            state,
            &session_id,
            limiter.bytes.load(Ordering::Relaxed),
            shutting_down,
        )
        .await
        {
            tracing::error!(%error,"relay accounting failed");
        }
        let _ = complete.send(());
        result
    } else {
        let (complete, done) = oneshot::channel();
        let (paired_tx, paired) = oneshot::channel();
        relays.waiting.insert(
            token,
            Waiting {
                channel,
                paired: paired_tx,
                complete,
            },
        );
        drop(relays);
        // The pairing deadline applies only until the other peer arrives; after
        // that the forwarding task owns this link until the session ends.
        let matched = tokio::select! {
            result = paired => result.is_ok(),
            _ = link.closed() => false,
            _ = shutdown.changed() => false,
            _ = tokio::time::sleep(Duration::from_secs(30)) => false,
        };
        if matched {
            tokio::select! {
                _ = done => {},
                _ = shutdown.changed() => {},
            }
        } else {
            state.relays.lock().await.cancel(&token);
        }
        link.close("relay finished");
        Ok(())
    }
}

struct Bucket {
    rate: u64,
    available: f64,
    updated: Instant,
}

impl Bucket {
    fn wait_for(&mut self, bytes: usize, rate: u64, now: Instant) -> Duration {
        let capacity = RateLimiter::capacity(rate) as f64;
        let elapsed = now.duration_since(self.updated).as_secs_f64();
        self.available = if self.rate == 0 {
            capacity
        } else {
            (self.available + elapsed * self.rate as f64).min(capacity)
        };
        self.updated = now;
        self.rate = rate;
        if rate == 0 || self.available >= bytes as f64 {
            Duration::ZERO
        } else {
            Duration::from_secs_f64((bytes as f64 - self.available) / rate as f64)
                .max(Duration::from_nanos(1))
        }
    }

    fn consume(&mut self, bytes: usize) {
        if self.rate != 0 {
            self.available -= bytes as f64;
        }
    }
}

pub(crate) struct RateLimiter {
    rate: Arc<watch::Sender<u64>>,
    bucket: Mutex<Bucket>,
}

impl RateLimiter {
    pub fn new(rate: u64) -> Self {
        Self::with_rate(Arc::new(watch::channel(rate).0))
    }

    fn with_rate(rate: Arc<watch::Sender<u64>>) -> Self {
        let initial = *rate.borrow();
        Self {
            rate,
            bucket: Mutex::new(Bucket {
                rate: initial,
                available: Self::capacity(initial) as f64,
                updated: Instant::now(),
            }),
        }
    }

    pub fn set_rate(&self, rate: u64) {
        self.rate.send_replace(rate);
    }

    fn capacity(rate: u64) -> usize {
        rate.max(kd_transport::MAX_DATAGRAM_SIZE as u64)
            .min(usize::MAX as u64) as usize
    }

    fn quantum(&self) -> usize {
        match *self.rate.borrow() {
            0 => 16 * 1024,
            rate => Self::capacity(rate).min(16 * 1024),
        }
    }

    async fn acquire(&self, bytes: usize, session: Option<&Self>) -> usize {
        if *self.rate.borrow() == 0 && session.is_none_or(|limit| *limit.rate.borrow() == 0) {
            return bytes;
        }
        let mut updates = self.rate.subscribe();
        let mut session_updates = session.map(|limit| limit.rate.subscribe());
        loop {
            let wait = {
                // Charge both budgets together. Otherwise a session could accumulate
                // reservations while waiting for the aggregate bucket.
                let mut total = self.bucket.lock().await;
                let mut local = match session {
                    Some(limit) => Some(limit.bucket.lock().await),
                    None => None,
                };
                let rate = *updates.borrow_and_update();
                let session_rate = session_updates
                    .as_mut()
                    .map_or(0, |rate| *rate.borrow_and_update());
                let quantum = |rate| {
                    if rate == 0 {
                        usize::MAX
                    } else {
                        Self::capacity(rate)
                    }
                };
                let chunk = bytes.min(quantum(rate)).min(quantum(session_rate));
                let now = Instant::now();
                let wait = total.wait_for(chunk, rate, now).max(
                    local.as_mut().map_or(Duration::ZERO, |bucket| {
                        bucket.wait_for(chunk, session_rate, now)
                    }),
                );
                if wait.is_zero() {
                    total.consume(chunk);
                    if let Some(bucket) = local.as_mut() {
                        bucket.consume(chunk);
                    }
                    return chunk;
                }
                wait
            };
            tokio::select! {
                _ = tokio::time::sleep(wait) => {},
                _ = updates.changed() => {},
                _ = async {
                    match &mut session_updates {
                        Some(updates) => { let _ = updates.changed().await; }
                        None => std::future::pending::<()>().await,
                    }
                } => {},
            }
        }
    }
}

struct SessionBudget {
    aggregate: Arc<RateLimiter>,
    session: Option<RateLimiter>,
    bytes: Arc<AtomicU64>,
    traffic: Option<Arc<RelayTraffic>>,
}

impl SessionBudget {
    fn quantum(&self) -> usize {
        let aggregate = self.aggregate.quantum();
        self.session
            .as_ref()
            .map_or(aggregate, |limit| aggregate.min(limit.quantum()))
    }

    async fn acquire(&self, bytes: usize) -> usize {
        self.aggregate.acquire(bytes, self.session.as_ref()).await
    }

    fn count(&self, bytes: usize) {
        let _ = self
            .bytes
            .fetch_update(Ordering::Relaxed, Ordering::Relaxed, |old| {
                Some(old.saturating_add(bytes as u64))
            });
        if let Some(traffic) = &self.traffic {
            traffic.record(bytes as u64);
        }
    }
}

async fn finish_bootstrap(channel: &mut Channel) -> Result<()> {
    channel.send(Payload::RelayBound(RelayBound {})).await?;
    channel.writer.shutdown().await?;
    ensure!(
        channel.reader.next().await.transpose()?.is_none(),
        "unexpected relay bootstrap data"
    );
    Ok(())
}

async fn pair(
    mut a: Channel,
    mut b: Channel,
    limiter: Arc<SessionBudget>,
    shutdown: &mut watch::Receiver<bool>,
) -> Result<()> {
    let result = async {
        tokio::time::timeout(Duration::from_secs(5), async {
            tokio::try_join!(finish_bootstrap(&mut a), finish_bootstrap(&mut b))?;
            Ok::<_, anyhow::Error>(())
        })
        .await??;
        forward(a.link.clone(), b.link.clone(), limiter, shutdown).await
    }
    .await;
    a.link.close("relay pair ended");
    b.link.close("relay pair ended");
    result
}

async fn forward(
    a: Arc<dyn Link>,
    b: Arc<dyn Link>,
    limiter: Arc<SessionBudget>,
    shutdown: &mut watch::Receiver<bool>,
) -> Result<()> {
    let mut bridges = Bridges {
        legs: [a.clone(), b.clone()],
        streams: JoinSet::new(),
    };
    let streams = &mut bridges.streams;
    let mut datagrams = JoinSet::new();
    datagrams.spawn(pump_datagrams(a.clone(), b.clone(), limiter.clone()));
    datagrams.spawn(pump_datagrams(b.clone(), a.clone(), limiter.clone()));
    loop {
        tokio::select! {
            _ = a.closed() => return Ok(()),
            _ = b.closed() => return Ok(()),
            _ = shutdown.changed() => return Ok(()),
            stream = a.accept_stream(), if streams.len() < 256 => {
                streams.spawn(bridge(stream?, a.clone(), b.clone(), limiter.clone()));
            }
            stream = b.accept_stream(), if streams.len() < 256 => {
                streams.spawn(bridge(stream?, b.clone(), a.clone(), limiter.clone()));
            }
            result = datagrams.join_next() => return result.context("datagram worker ended")??,
            result = streams.join_next(), if !streams.is_empty() => {
                if let Some(Err(error)) = result { return Err(error.into()); }
                // A stream reset affects that stream; link closure is handled above.
            }
        }
    }
}

/// Bridged streams of one relay pair.
///
/// Dropping it, also when shutdown cancels the pair, closes both legs before
/// the streams. Each peer then sees a lost link, which it can recover, instead
/// of stream resets, which end its logical streams.
struct Bridges {
    legs: [Arc<dyn Link>; 2],
    streams: JoinSet<Result<()>>,
}

impl Drop for Bridges {
    fn drop(&mut self) {
        for leg in &self.legs {
            leg.close("relay pair ended");
        }
    }
}

async fn pump_datagrams(
    from: Arc<dyn Link>,
    to: Arc<dyn Link>,
    limiter: Arc<SessionBudget>,
) -> Result<()> {
    loop {
        let data = from.recv_datagram().await?;
        let size = data.len();
        let admitted = limiter.acquire(size).await;
        debug_assert_eq!(admitted, size);
        if send_datagram(&to, data).await? {
            limiter.count(size);
        }
    }
}

async fn send_datagram(link: &Arc<dyn Link>, data: bytes::Bytes) -> Result<bool> {
    match link.send_datagram(data).await {
        Ok(()) => Ok(true),
        Err(kd_transport::Error::DatagramTooLarge { .. }) => Ok(false),
        Err(error) => Err(error.into()),
    }
}

async fn bridge(
    (mut a_send, mut a_recv): (BoxSendStream, BoxRecvStream),
    source: Arc<dyn Link>,
    peer: Arc<dyn Link>,
    limiter: Arc<SessionBudget>,
) -> Result<()> {
    let mut opened = None;
    let result: Result<()> = async {
        let (b_send, b_recv) = opened.insert(peer.open_stream().await?);
        tokio::try_join!(
            copy(&mut a_recv, b_send, &limiter),
            copy(b_recv, &mut a_send, &limiter)
        )?;
        Ok(())
    }
    .await;
    // Every stream half outlives this check. When a leg is gone, end the pair
    // first, so the other leg sees its link close rather than a stream reset.
    if source.closed().now_or_never().is_some() || peer.closed().now_or_never().is_some() {
        source.close("relay pair ended");
        peer.close("relay pair ended");
    }
    result
}

async fn copy(
    reader: &mut BoxRecvStream,
    writer: &mut BoxSendStream,
    limiter: &SessionBudget,
) -> Result<()> {
    let mut buffer = vec![0; limiter.quantum()];
    loop {
        let length = reader.read(&mut buffer).await?;
        if length == 0 {
            writer.shutdown().await?;
            return Ok(());
        }
        let mut offset = 0;
        while offset < length {
            let end = offset + limiter.acquire(length - offset).await;
            while offset < end {
                let written = writer.write(&buffer[offset..end]).await?;
                ensure!(written > 0, "relay write returned zero");
                limiter.count(written);
                offset += written;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use kd_crypto::DeviceIdentity;

    #[test]
    fn tokens_enforce_identity_roles_expiry_and_single_pairing() {
        let a = DeviceIdentity::from_seed([1; 32]).public_identity();
        let b = DeviceIdentity::from_seed([2; 32]).public_identity();
        let mut book = TicketBook::default();
        let now = Instant::now();
        let expired = book.issue(a, b, false, now).unwrap();
        assert!(
            book.claim(&expired, PeerRole::Device, b, now + Duration::from_secs(60))
                .is_err()
        );
        let token = book.issue(a, b, false, now).unwrap();
        assert!(book.claim(&token, PeerRole::Controller, b, now).is_err());
        assert!(book.claim(&token, PeerRole::Unspecified, a, now).is_err());
        assert!(
            book.claim(&token, PeerRole::Device, b, now)
                .unwrap()
                .is_none()
        );
        assert!(book.claim(&token, PeerRole::Device, b, now).is_err());
        assert!(
            book.claim(
                &token,
                PeerRole::Controller,
                a,
                now + Duration::from_secs(29)
            )
            .unwrap()
            .is_some()
        );
        assert!(book.claim(&token, PeerRole::Controller, a, now).is_err());
        let token = book.issue(a, b, false, now).unwrap();
        assert!(
            book.claim(&token, PeerRole::Controller, a, now)
                .unwrap()
                .is_none()
        );
        assert!(
            book.claim(&token, PeerRole::Device, b, now + Duration::from_secs(30))
                .is_err()
        );
    }

    #[tokio::test(start_paused = true)]
    async fn token_bucket_refill_burst_and_shared_budget() {
        let limiter = Arc::new(RateLimiter::new(1200));
        limiter.acquire(1200, None).await;
        let started = Instant::now();
        let a = limiter.clone();
        let b = limiter.clone();
        assert_eq!(
            tokio::join!(a.acquire(600, None), b.acquire(600, None)),
            (600, 600)
        );
        assert!(started.elapsed() >= Duration::from_secs(1));
        tokio::time::sleep(Duration::from_secs(10)).await;
        limiter.acquire(1200, None).await;
        let started = Instant::now();
        limiter.acquire(1200, None).await;
        assert!(started.elapsed() >= Duration::from_secs(1));
        let unlimited = RateLimiter::new(0);
        let started = Instant::now();
        unlimited.acquire(1200, None).await;
        assert_eq!(started.elapsed(), Duration::ZERO);
    }

    #[tokio::test(start_paused = true)]
    async fn per_session_budget_is_independent_and_composes_with_the_aggregate_budget() {
        let aggregate = RateLimiter::new(2400);
        let first = RateLimiter::new(1200);
        let second = RateLimiter::new(1200);
        let start = Instant::now();
        assert_eq!(aggregate.acquire(1200, Some(&first)).await, 1200);
        assert_eq!(aggregate.acquire(1200, Some(&second)).await, 1200);
        assert_eq!(start.elapsed(), Duration::ZERO);
        // A managed session skips the local bucket but still waits on aggregate bandwidth.
        assert_eq!(aggregate.acquire(1200, None).await, 1200);
        assert!(start.elapsed() >= Duration::from_millis(500));
        assert_eq!(aggregate.acquire(1200, Some(&first)).await, 1200);
        assert!(start.elapsed() >= Duration::from_secs(1));
        let unlimited = RateLimiter::new(0);
        let start = Instant::now();
        assert_eq!(unlimited.acquire(1200, Some(&second)).await, 1200);
        assert_eq!(start.elapsed(), Duration::ZERO);
        assert_eq!(
            tokio::join!(
                unlimited.acquire(600, Some(&second)),
                unlimited.acquire(600, Some(&second))
            ),
            (600, 600),
        );
        assert!(start.elapsed() >= Duration::from_secs(1));
    }

    #[tokio::test(start_paused = true)]
    async fn an_existing_session_uses_new_bandwidth_settings_while_waiting() {
        let aggregate = RateLimiter::new(0);
        let rate = Arc::new(watch::channel(1).0);
        let session = RateLimiter::with_rate(rate.clone());
        let burst = RateLimiter::capacity(1);
        assert_eq!(aggregate.acquire(burst, Some(&session)).await, burst);
        let start = Instant::now();
        let (admitted, ()) = tokio::join!(aggregate.acquire(1024, Some(&session)), async {
            tokio::time::sleep(Duration::from_millis(10)).await;
            rate.send_replace(0);
        });
        assert_eq!(admitted, 1024);
        assert!(start.elapsed() < Duration::from_secs(1));
    }
}
