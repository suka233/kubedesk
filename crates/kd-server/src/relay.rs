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
use futures::StreamExt;
use kd_crypto::PublicIdentity;
use kd_proto::v1::{PeerRole, RelayBind, RelayBound, rendezvous_message::Payload};
use kd_transport::{BoxRecvStream, BoxSendStream, Link};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    sync::{Mutex, oneshot, watch},
    task::JoinSet,
    time::Instant,
};

use crate::{State, wire::Channel};

type Token = [u8; 16];

struct Ticket {
    expires: Instant,
    peers: [PublicIdentity; 2],
    claimed: [bool; 2],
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
    ) -> Result<bool> {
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
        let paired = ticket.claimed.iter().all(|claimed| *claimed);
        if paired {
            self.tickets.remove(token);
        } else {
            ticket.expires = ticket.expires.min(now + Duration::from_secs(30));
        }
        Ok(paired)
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
    pub fn issue(&mut self, controller: PublicIdentity, device: PublicIdentity) -> Result<Vec<u8>> {
        // A bounded cache also limits unaffiliated, unconsumed connection plans.
        self.expire(Instant::now());
        ensure!(
            self.book.tickets.len() < 4096,
            "relay ticket capacity reached"
        );
        Ok(self
            .book
            .issue(controller, device, Instant::now())?
            .to_vec())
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
    if relays.book.claim(&token, role, key, Instant::now())? {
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
        let mut links = state.session_links.lock().await;
        let confirmed=sqlx::query("UPDATE sessions SET path = 'relay', confirmed = 1 WHERE id = ? AND ended_at IS NULL AND confirmed = 0").bind(&session_id).execute(&state.store.pool).await?.rows_affected();
        ensure!(confirmed == 1, "session is no longer available for relay");
        let rate = state.relay_rate.load(Ordering::Relaxed);
        let limiter = Arc::new(RateLimiter::new(rate));
        links.insert(
            session_id.clone(),
            crate::SessionLinks {
                a: waiting_channel.link.clone(),
                b: channel.link.clone(),
                bytes: limiter.bytes.clone(),
                ended: watch::channel(false).0,
            },
        );
        drop(links);
        let result = pair(waiting_channel, channel, limiter.clone(), &mut shutdown).await;
        if let Err(error) = crate::api::activity::finish(
            state,
            &session_id,
            limiter.bytes.load(Ordering::Relaxed),
            "relay_ended",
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
    available: f64,
    updated: Instant,
}

struct RateLimiter {
    rate: u64,
    capacity: usize,
    bucket: Mutex<Bucket>,
    bytes: Arc<AtomicU64>,
}

impl RateLimiter {
    fn new(rate: u64) -> Self {
        let capacity = rate
            .max(kd_transport::MAX_DATAGRAM_SIZE as u64)
            .min(usize::MAX as u64) as usize;
        Self {
            rate,
            bytes: Arc::new(AtomicU64::new(0)),
            capacity,
            bucket: Mutex::new(Bucket {
                available: capacity as f64,
                updated: Instant::now(),
            }),
        }
    }

    fn quantum(&self) -> usize {
        if self.rate == 0 {
            16 * 1024
        } else {
            self.capacity.min(16 * 1024)
        }
    }

    async fn acquire(&self, bytes: usize) {
        if self.rate == 0 {
            return;
        }
        debug_assert!(bytes <= self.capacity);
        loop {
            let wait = {
                let mut bucket = self.bucket.lock().await;
                let now = Instant::now();
                bucket.available = (bucket.available
                    + now.duration_since(bucket.updated).as_secs_f64() * self.rate as f64)
                    .min(self.capacity as f64);
                bucket.updated = now;
                if bucket.available >= bytes as f64 {
                    bucket.available -= bytes as f64;
                    return;
                }
                Duration::from_secs_f64((bytes as f64 - bucket.available) / self.rate as f64)
            };
            tokio::time::sleep(wait).await;
        }
    }
    fn count(&self, bytes: usize) {
        let _ = self
            .bytes
            .fetch_update(Ordering::Relaxed, Ordering::Relaxed, |old| {
                Some(old.saturating_add(bytes as u64))
            });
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
    limiter: Arc<RateLimiter>,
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
    limiter: Arc<RateLimiter>,
    shutdown: &mut watch::Receiver<bool>,
) -> Result<()> {
    let mut streams: JoinSet<Result<()>> = JoinSet::new();
    let mut datagrams = JoinSet::new();
    datagrams.spawn(pump_datagrams(a.clone(), b.clone(), limiter.clone()));
    datagrams.spawn(pump_datagrams(b.clone(), a.clone(), limiter.clone()));
    loop {
        tokio::select! {
            _ = a.closed() => return Ok(()),
            _ = b.closed() => return Ok(()),
            _ = shutdown.changed() => return Ok(()),
            stream = a.accept_stream(), if streams.len() < 256 => {
                let stream = stream?;
                let peer = b.clone();
                let limiter = limiter.clone();
                streams.spawn(async move { bridge(stream, peer, limiter).await });
            }
            stream = b.accept_stream(), if streams.len() < 256 => {
                let stream = stream?;
                let peer = a.clone();
                let limiter = limiter.clone();
                streams.spawn(async move { bridge(stream, peer, limiter).await });
            }
            result = datagrams.join_next() => return result.context("datagram worker ended")??,
            result = streams.join_next(), if !streams.is_empty() => {
                if let Some(Err(error)) = result { return Err(error.into()); }
                // A stream reset affects that stream; link closure is handled above.
            }
        }
    }
}

async fn pump_datagrams(
    from: Arc<dyn Link>,
    to: Arc<dyn Link>,
    limiter: Arc<RateLimiter>,
) -> Result<()> {
    loop {
        let data = from.recv_datagram().await?;
        limiter.acquire(data.len()).await;
        let size = data.len();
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
    (a_send, a_recv): (BoxSendStream, BoxRecvStream),
    peer: Arc<dyn Link>,
    limiter: Arc<RateLimiter>,
) -> Result<()> {
    let (b_send, b_recv) = peer.open_stream().await?;
    tokio::try_join!(
        copy(a_recv, b_send, &limiter),
        copy(b_recv, a_send, &limiter)
    )?;
    Ok(())
}

async fn copy(
    mut reader: BoxRecvStream,
    mut writer: BoxSendStream,
    limiter: &RateLimiter,
) -> Result<()> {
    let mut buffer = vec![0; limiter.quantum()];
    loop {
        let length = reader.read(&mut buffer).await?;
        if length == 0 {
            writer.shutdown().await?;
            return Ok(());
        }
        limiter.acquire(length).await;
        let mut offset = 0;
        while offset < length {
            let written = writer.write(&buffer[offset..length]).await?;
            ensure!(written > 0, "relay write returned zero");
            limiter.count(written);
            offset += written;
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
        let expired = book.issue(a, b, now).unwrap();
        assert!(
            book.claim(&expired, PeerRole::Device, b, now + Duration::from_secs(60))
                .is_err()
        );
        let token = book.issue(a, b, now).unwrap();
        assert!(book.claim(&token, PeerRole::Controller, b, now).is_err());
        assert!(book.claim(&token, PeerRole::Unspecified, a, now).is_err());
        assert!(!book.claim(&token, PeerRole::Device, b, now).unwrap());
        assert!(book.claim(&token, PeerRole::Device, b, now).is_err());
        assert!(
            book.claim(
                &token,
                PeerRole::Controller,
                a,
                now + Duration::from_secs(29)
            )
            .unwrap()
        );
        assert!(book.claim(&token, PeerRole::Controller, a, now).is_err());
        let token = book.issue(a, b, now).unwrap();
        assert!(!book.claim(&token, PeerRole::Controller, a, now).unwrap());
        assert!(
            book.claim(&token, PeerRole::Device, b, now + Duration::from_secs(30))
                .is_err()
        );
    }

    #[tokio::test(start_paused = true)]
    async fn token_bucket_refill_burst_and_shared_budget() {
        let limiter = Arc::new(RateLimiter::new(1200));
        limiter.acquire(1200).await;
        let started = Instant::now();
        let a = limiter.clone();
        let b = limiter.clone();
        let ((), ()) = tokio::join!(a.acquire(600), b.acquire(600));
        assert!(started.elapsed() >= Duration::from_secs(1));
        tokio::time::sleep(Duration::from_secs(10)).await;
        limiter.acquire(1200).await;
        let started = Instant::now();
        limiter.acquire(1200).await;
        assert!(started.elapsed() >= Duration::from_secs(1));
        let unlimited = RateLimiter::new(0);
        let started = Instant::now();
        unlimited.acquire(1200).await;
        assert_eq!(started.elapsed(), Duration::ZERO);
    }
}
