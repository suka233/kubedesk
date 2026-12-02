use super::*;
use std::collections::BTreeMap;
use tokio::time::Instant;

const FRAME: Duration = Duration::from_micros(pcm::FRAME_US);
const DELAY: Duration = Duration::from_millis(60);
const WINDOW: u64 = 12;
const MAX_CONCEALMENT: u32 = 6;

#[derive(Default)]
pub(super) struct Jitter {
    packets: BTreeMap<u64, Vec<u8>>,
    next: u64,
    due: Option<Instant>,
    played: bool,
    missing: u32,
    // Retain this across mute and underrun so late packets cannot start playback.
    last_played: Option<u64>,
}

impl Jitter {
    pub(super) fn clear(&mut self) {
        self.packets.clear();
        self.due = None;
        self.played = false;
        self.missing = 0;
    }

    pub(super) fn insert(&mut self, packet: VoicePacket) -> std::result::Result<(), Exit> {
        self.insert_at(packet, Instant::now())
    }

    pub(super) fn insert_at(
        &mut self,
        packet: VoicePacket,
        now: Instant,
    ) -> std::result::Result<(), Exit> {
        let seq = packet.sequence;
        if packet.opus.is_empty()
            || packet.opus.len() > pcm::MAX_PACKET
            || seq.checked_mul(pcm::FRAME_US) != Some(packet.timestamp_us)
        {
            return Err(Exit::Local(VoiceEnd::MediaError));
        }
        if self.last_played.is_some_and(|last| seq <= last) {
            return Ok(());
        }
        if self.due.is_none() || seq >= self.next + WINDOW {
            self.clear();
            self.due = Some(now + DELAY);
            self.next = seq;
        }
        if seq < self.next {
            if self.played || self.next - seq >= WINDOW {
                return Ok(());
            }
            self.next = seq;
            self.packets.retain(|&index, _| index < seq + WINDOW);
        }
        self.packets.entry(seq).or_insert(packet.opus);
        Ok(())
    }

    pub(super) async fn wait(&self) {
        match self.due {
            Some(due) => tokio::time::sleep_until(due).await,
            None => std::future::pending().await,
        }
    }

    pub(super) fn ready_at(&self, now: Instant) -> bool {
        self.due.is_some_and(|due| due <= now)
    }

    pub(super) fn next(&mut self) -> Option<Vec<u8>> {
        self.next_at(Instant::now())
    }

    pub(super) fn next_at(&mut self, now: Instant) -> Option<Vec<u8>> {
        let sequence = self.next;
        self.next += 1;
        self.last_played = Some(sequence);
        self.played = true;
        let packet = self.packets.remove(&sequence);
        if packet.is_none() {
            self.missing += 1;
        } else {
            self.missing = 0;
        }
        if self.missing >= MAX_CONCEALMENT {
            self.clear();
        } else {
            let next = self.due.expect("scheduled playout") + FRAME;
            self.due = Some(if next <= now { now + FRAME } else { next });
        }
        packet
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn packet(sequence: u64) -> VoicePacket {
        VoicePacket {
            sequence,
            timestamp_us: sequence * pcm::FRAME_US,
            opus: vec![sequence as u8],
        }
    }

    #[tokio::test(start_paused = true)]
    async fn reordered_packets_and_gap_are_played_in_order() {
        let mut jitter = Jitter::default();
        assert!(jitter.insert(packet(2)).is_ok());
        assert!(jitter.insert(packet(0)).is_ok());
        let start = Instant::now();
        jitter.wait().await;
        assert_eq!(Instant::now() - start, DELAY);
        assert_eq!(jitter.next(), Some(vec![0]));
        assert!(jitter.insert(packet(0)).is_ok());
        jitter.wait().await;
        assert_eq!(jitter.next(), None);
        jitter.wait().await;
        assert_eq!(jitter.next(), Some(vec![2]));
        assert!(jitter.packets.is_empty());
        let mut broken = packet(3);
        broken.timestamp_us += 1;
        assert!(jitter.insert(broken).is_err());
    }
}
