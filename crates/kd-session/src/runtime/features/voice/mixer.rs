use super::*;
use std::{
    collections::BTreeMap,
    sync::{
        Weak,
        atomic::{AtomicBool, Ordering},
    },
    thread,
    time::Instant,
};

const LOCAL: u64 = 0;
const QUEUE: usize = 12;
const PERIOD: Duration = Duration::from_micros(pcm::FRAME_US);
const PRESENCE_PERIOD: Duration = Duration::from_millis(200);

type Samples = [f32; pcm::FRAME_SAMPLES];

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(in crate::runtime) struct VoicePresence {
    pub speaking: bool,
    pub muted: bool,
    pub muted_by_host: bool,
}

#[derive(Default)]
struct Control {
    legacy: Option<(u64, usize)>,
    members: BTreeMap<u64, Arc<Endpoint>>,
    running: bool,
    generation: u64,
}

pub(in crate::runtime) struct VoiceRoom {
    control: Mutex<Control>,
    presence: watch::Sender<BTreeMap<u64, VoicePresence>>,
    current: watch::Sender<Option<u64>>,
    local_joined: watch::Sender<Option<u64>>,
    local_devices: Arc<tokio::sync::Mutex<()>>,
}

impl Default for VoiceRoom {
    fn default() -> Self {
        Self {
            control: Mutex::default(),
            presence: watch::channel(BTreeMap::new()).0,
            current: watch::channel(None).0,
            local_joined: watch::channel(None).0,
            local_devices: Arc::default(),
        }
    }
}

pub(super) struct LegacyClaim(Arc<VoiceRoom>);

impl Drop for LegacyClaim {
    fn drop(&mut self) {
        let mut control = self.0.control.lock().expect("voice room poisoned");
        if let Some((_, count)) = &mut control.legacy {
            *count -= 1;
            if *count == 0 {
                control.legacy = None;
            }
        }
    }
}

impl VoiceRoom {
    pub(in crate::runtime) fn presence(&self) -> BTreeMap<u64, VoicePresence> {
        self.presence.borrow().clone()
    }

    pub(in crate::runtime) fn force_mute(&self, id: u64) -> Result<()> {
        let control = self.control.lock().expect("voice room poisoned");
        let endpoint = control
            .members
            .get(&id)
            .filter(|member| id != LOCAL && member.active.load(Ordering::Acquire))
            .ok_or(Error::Unavailable)?;
        endpoint.mute.send_if_modified(|state| {
            if state.muted && !state.muted_by_host {
                return false;
            }
            state.muted = true;
            state.muted_by_host = true;
            state.generation += 1;
            state.revision += 1;
            true
        });
        Ok(())
    }

    pub(in crate::runtime) fn mute_local(&self, muted: bool) -> Result<()> {
        let control = self.control.lock().expect("voice room poisoned");
        let endpoint = control.members.get(&LOCAL).ok_or(Error::Unavailable)?;
        endpoint.set_muted(muted, 0);
        Ok(())
    }

    pub(in crate::runtime) fn leave_local(&self) -> Result<()> {
        let control = self.control.lock().expect("voice room poisoned");
        let endpoint = control.members.get(&LOCAL).ok_or(Error::Unavailable)?;
        endpoint.active.store(false, Ordering::Release);
        self.local_joined.send_replace(None);
        endpoint.stop.send_replace(true);
        Ok(())
    }

    pub(super) fn claim_legacy(self: &Arc<Self>, id: u64) -> Result<LegacyClaim> {
        let mut control = self.control.lock().expect("voice room poisoned");
        if !control.members.is_empty() {
            tracing::debug!("one-to-one voice declined because the desktop has a group call");
            return Err(kd_assist::Error::VoiceBusy.into());
        }
        if control.legacy.is_some_and(|(owner, _)| owner != id) {
            return Err(kd_assist::Error::VoiceBusy.into());
        }
        control.legacy.get_or_insert((id, 0)).1 += 1;
        Ok(LegacyClaim(self.clone()))
    }

    pub(super) fn join(
        self: &Arc<Self>,
        id: u64,
        devices: Option<VoiceDevices>,
    ) -> Result<(Member, bool)> {
        self.add_member(id, None, devices)
    }

    pub(super) fn join_local(self: &Arc<Self>, generation: u64) -> Result<Member> {
        self.add_member(LOCAL, Some(generation), None)
            .map(|(member, _)| member)
    }

    pub(super) fn active_group(&self) -> Result<(u64, Option<VoiceDevices>)> {
        let control = self.control.lock().expect("voice room poisoned");
        let mut remotes = control.active_remotes().peekable();
        if remotes.peek().is_none() && *self.local_joined.borrow() != Some(control.generation) {
            return Err(Error::NoActiveGroupVoice);
        }
        Ok((
            control.generation,
            remotes.find_map(|endpoint| endpoint.devices.clone()),
        ))
    }

    pub(super) async fn local_device_slot(
        &self,
        generation: u64,
    ) -> Result<Option<tokio::sync::OwnedMutexGuard<()>>> {
        tokio::select! {
            biased;
            _ = self.wait_closed(generation) => Err(Error::NoActiveGroupVoice),
            _ = self.wait_local_joined(generation) => Ok(None),
            guard = self.local_devices.clone().lock_owned() => Ok(Some(guard)),
        }
    }

    pub(super) async fn wait_local_joined(&self, generation: u64) {
        let _ = self
            .local_joined
            .subscribe()
            .wait_for(|current| *current == Some(generation))
            .await;
    }

    fn add_member(
        self: &Arc<Self>,
        id: u64,
        consent: Option<u64>,
        devices: Option<VoiceDevices>,
    ) -> Result<(Member, bool)> {
        let mut control = self.control.lock().expect("voice room poisoned");
        let first = control.members.is_empty();
        if id == LOCAL && (first || consent != Some(control.generation)) {
            return Err(Error::NoActiveGroupVoice);
        }
        if control.legacy.is_some() || control.members.contains_key(&id) {
            return Err(kd_assist::Error::VoiceBusy.into());
        }
        if !control.running {
            let weak = Arc::downgrade(self);
            thread::Builder::new()
                .name("session-voice-mix".into())
                .spawn(move || run(weak))?;
            control.running = true;
        }
        let (send, input) = mpsc::channel(QUEUE);
        let (output, receive) = watch::channel(None);
        let endpoint = Arc::new(Endpoint {
            input: Mutex::new(input),
            output,
            mute: watch::channel(Mute::default()).0,
            stop: watch::channel(false).0,
            active: AtomicBool::new(false),
            devices,
        });
        control.members.insert(id, endpoint.clone());
        if first {
            control.generation += 1;
            self.current.send_replace(Some(control.generation));
        }
        Ok((
            Member {
                room: self.clone(),
                id,
                generation: control.generation,
                endpoint,
                send,
                receive,
            },
            first,
        ))
    }

    pub(super) async fn wait_closed(&self, generation: u64) {
        let _ = self
            .current
            .subscribe()
            .wait_for(|current| *current != Some(generation))
            .await;
    }
}

impl Control {
    fn active_remotes(&self) -> impl Iterator<Item = &Endpoint> {
        self.members.iter().filter_map(|(&id, endpoint)| {
            (id != LOCAL && endpoint.active.load(Ordering::Acquire)).then_some(endpoint.as_ref())
        })
    }
}

#[derive(Clone, Copy, Default)]
pub(super) struct Mute {
    pub muted: bool,
    muted_by_host: bool,
    generation: u64,
    pub revision: u64,
}

enum Input {
    Remote(VoicePacket),
    Local(pcm::Frame),
}

pub(super) enum Output {
    Remote(VoicePacket),
    Local(Box<Samples>),
    Failed,
}

struct Endpoint {
    input: Mutex<mpsc::Receiver<(u64, Input)>>,
    output: watch::Sender<Option<Arc<Output>>>,
    mute: watch::Sender<Mute>,
    stop: watch::Sender<bool>,
    active: AtomicBool,
    devices: Option<VoiceDevices>,
}

impl Endpoint {
    fn set_muted(&self, muted: bool, revision: u64) {
        self.mute.send_if_modified(|state| {
            if state.revision != revision || (state.muted == muted && !state.muted_by_host) {
                return false;
            }
            state.muted = muted;
            state.muted_by_host = false;
            state.generation += 1;
            true
        });
    }
}

pub(super) struct Member {
    room: Arc<VoiceRoom>,
    id: u64,
    pub generation: u64,
    endpoint: Arc<Endpoint>,
    send: mpsc::Sender<(u64, Input)>,
    pub receive: watch::Receiver<Option<Arc<Output>>>,
}

impl Member {
    pub fn activate(&self) {
        self.endpoint.active.store(true, Ordering::Release);
    }

    pub fn activate_local(&self, require_active_remote: bool) -> Result<()> {
        let control = self.room.control.lock().expect("voice room poisoned");
        if control.generation != self.generation
            || !control.members.contains_key(&LOCAL)
            || (require_active_remote && control.active_remotes().next().is_none())
        {
            return Err(Error::NoActiveGroupVoice);
        }
        if *self.endpoint.stop.borrow() {
            return Err(Error::Closed);
        }
        self.activate();
        self.room.local_joined.send_replace(Some(self.generation));
        Ok(())
    }

    pub fn mute_changes(&self) -> watch::Receiver<Mute> {
        self.endpoint.mute.subscribe()
    }

    pub fn stop_requested(&self) -> watch::Receiver<bool> {
        self.endpoint.stop.subscribe()
    }

    pub fn mute(&self, muted: bool, revision: u64) {
        self.endpoint.set_muted(muted, revision);
    }

    pub fn packet(&self, packet: VoicePacket) {
        self.input(Input::Remote(packet));
    }

    pub fn frame(&self, frame: pcm::Frame) {
        self.input(Input::Local(frame));
    }

    fn input(&self, input: Input) {
        let mute = *self.endpoint.mute.borrow();
        if !mute.muted {
            let _ = self.send.try_send((mute.generation, input));
        }
    }
}

impl Drop for Member {
    fn drop(&mut self) {
        let mut control = self.room.control.lock().expect("voice room poisoned");
        self.endpoint.active.store(false, Ordering::Release);
        if control
            .members
            .get(&self.id)
            .is_some_and(|member| Arc::ptr_eq(member, &self.endpoint))
        {
            control.members.remove(&self.id);
            if self.id == LOCAL {
                self.room.local_joined.send_replace(None);
            }
        }
        if self.id != LOCAL && control.members.keys().all(|&id| id == LOCAL) {
            // Consent ends with the last remote. A new room must start with a
            // fresh prompt even if local media shutdown has yet to be polled.
            if let Some(local) = control.members.remove(&LOCAL) {
                local.active.store(false, Ordering::Release);
            }
            self.room.local_joined.send_replace(None);
            self.room.current.send_replace(None);
        }
    }
}

#[derive(Default)]
struct Detector {
    speaking: bool,
    consecutive: u8,
}

impl Detector {
    fn observe(&mut self, rms: f32) {
        let (crossed, frames) = if self.speaking {
            (rms < 0.008, 8)
        } else {
            (rms > 0.015, 2)
        };
        self.consecutive = if crossed { self.consecutive + 1 } else { 0 };
        if self.consecutive == frames {
            self.speaking = !self.speaking;
            self.consecutive = 0;
        }
    }
}

struct RemoteCodec {
    jitter: Jitter,
    decoder: pcm::Decoder,
    encoder: pcm::Encoder,
}

impl RemoteCodec {
    fn new() -> kd_assist::Result<Self> {
        Ok(Self {
            jitter: Jitter::default(),
            decoder: pcm::decoder()?,
            encoder: pcm::encoder()?,
        })
    }
}

struct Lane {
    endpoint: Arc<Endpoint>,
    remote: Option<RemoteCodec>,
    samples: Samples,
    audible: bool,
    detector: Detector,
    generation: u64,
}

impl Lane {
    fn new(id: u64, endpoint: Arc<Endpoint>) -> kd_assist::Result<Self> {
        Ok(Self {
            endpoint,
            remote: (id != LOCAL).then(RemoteCodec::new).transpose()?,
            samples: [0.0; pcm::FRAME_SAMPLES],
            audible: false,
            detector: Detector::default(),
            generation: 0,
        })
    }

    fn input(&mut self, tick: tokio::time::Instant) -> std::result::Result<(), Exit> {
        let mute = *self.endpoint.mute.borrow();
        if mute.generation != self.generation {
            self.generation = mute.generation;
            if let Some(remote) = &mut self.remote {
                remote.jitter.clear();
                remote
                    .decoder
                    .reset_state()
                    .map_err(|_| Exit::Local(VoiceEnd::MediaError))?;
            }
            self.detector = Detector::default();
        }
        self.samples.fill(0.0);
        self.audible = false;
        {
            let mut input = self.endpoint.input.lock().expect("voice input poisoned");
            for _ in 0..QUEUE {
                let Ok((generation, frame)) = input.try_recv() else {
                    break;
                };
                if mute.muted || generation != mute.generation {
                    continue;
                }
                match frame {
                    Input::Remote(packet) => self
                        .remote
                        .as_mut()
                        .expect("remote mixer lane")
                        .jitter
                        .insert_at(packet, tick)?,
                    Input::Local(frame) => {
                        if frame.samples.len() == self.samples.len() {
                            self.samples.copy_from_slice(&frame.samples);
                        }
                    }
                }
            }
        }
        if mute.muted {
            return Ok(());
        }
        if let Some(remote) = &mut self.remote
            && remote.jitter.ready_at(tick)
        {
            let packet = remote.jitter.next_at(tick);
            self.samples =
                pcm::decode(&mut remote.decoder, packet.as_deref()).map_err(platform_error)?;
        }
        self.measure();
        Ok(())
    }

    fn measure(&mut self) {
        let rms = (self.samples.iter().map(|value| value * value).sum::<f32>()
            / pcm::FRAME_SAMPLES as f32)
            .sqrt();
        self.detector.observe(rms);
        self.audible = rms > 0.004 && rms.is_finite();
    }

    fn output(&mut self, sequence: u64, samples: Samples) -> kd_assist::Result<Output> {
        Ok(if let Some(remote) = &mut self.remote {
            Output::Remote(VoicePacket {
                sequence,
                timestamp_us: sequence * pcm::FRAME_US,
                opus: pcm::encode(&mut remote.encoder, &samples)?,
            })
        } else {
            Output::Local(Box::new(samples))
        })
    }
}

fn mix_for(sum: &Samples, own: Option<&Samples>) -> Samples {
    let mut samples = *sum;
    if let Some(own) = own {
        for (mixed, own) in samples.iter_mut().zip(own) {
            *mixed -= own;
        }
    }
    let peak = samples.iter().map(|value| value.abs()).fold(0.95, f32::max);
    if peak > 0.95 {
        let gain = 0.95 / peak;
        for sample in &mut samples {
            *sample *= gain;
        }
    }
    samples
}

fn mix(lanes: &mut BTreeMap<u64, Lane>, sequence: u64) {
    let mut sum = [0.0; pcm::FRAME_SAMPLES];
    let mut sources = 0;
    for lane in lanes.values().filter(|lane| lane.audible) {
        sources += 1;
        for (total, input) in sum.iter_mut().zip(&lane.samples) {
            *total += input;
        }
    }
    for lane in lanes.values_mut() {
        if sources > usize::from(lane.audible) {
            let samples = mix_for(&sum, lane.audible.then_some(&lane.samples));
            match lane.output(sequence, samples) {
                Ok(frame) => lane.endpoint.output.send_replace(Some(Arc::new(frame))),
                Err(_) => {
                    fail(&lane.endpoint);
                    None
                }
            };
        }
    }
}

fn fail(endpoint: &Endpoint) {
    endpoint.active.store(false, Ordering::Release);
    endpoint.output.send_replace(Some(Arc::new(Output::Failed)));
}

fn run(weak: Weak<VoiceRoom>) {
    let mut lanes = BTreeMap::<u64, Lane>::new();
    let mut sequence = 0;
    let mut publish = Instant::now();
    let mut tick = Instant::now();
    while let Some(room) = weak.upgrade() {
        let active = {
            let mut control = room.control.lock().expect("voice room poisoned");
            if control.members.is_empty() {
                room.presence.send_replace(BTreeMap::new());
                control.running = false;
                break;
            }
            control
                .members
                .iter()
                .filter(|(_, member)| member.active.load(Ordering::Acquire))
                .map(|(&id, member)| (id, member.clone()))
                .collect::<BTreeMap<_, _>>()
        };
        lanes.retain(|id, lane| {
            active
                .get(id)
                .is_some_and(|member| Arc::ptr_eq(member, &lane.endpoint))
        });
        for (id, endpoint) in active {
            if let std::collections::btree_map::Entry::Vacant(slot) = lanes.entry(id) {
                match Lane::new(id, endpoint.clone()) {
                    Ok(lane) => {
                        slot.insert(lane);
                    }
                    Err(_) => fail(&endpoint),
                }
            }
        }
        lanes.retain(|_, lane| {
            if lane.input(tick.into()).is_ok() {
                true
            } else {
                fail(&lane.endpoint);
                false
            }
        });
        mix(&mut lanes, sequence);
        sequence += 1;
        if publish.elapsed() >= PRESENCE_PERIOD {
            publish = Instant::now();
            let presence = lanes
                .iter()
                .map(|(&id, lane)| {
                    let mute = *lane.endpoint.mute.borrow();
                    (
                        id,
                        VoicePresence {
                            muted: mute.muted,
                            muted_by_host: mute.muted_by_host,
                            speaking: !mute.muted && lane.detector.speaking,
                        },
                    )
                })
                .collect::<BTreeMap<_, _>>();
            room.presence.send_if_modified(|state| {
                if *state == presence {
                    return false;
                }
                *state = presence;
                true
            });
        }
        tick += PERIOD;
        let now = Instant::now();
        if tick <= now {
            tick = now + PERIOD;
        }
        thread::sleep(tick - now);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn subtracts_the_recipient_before_limiting_the_mix() {
        let quiet = [0.2; pcm::FRAME_SAMPLES];
        let loud = [0.8; pcm::FRAME_SAMPLES];
        let mut sum = [1.8; pcm::FRAME_SAMPLES];
        sum[1] = -1.8;
        let mix = mix_for(&sum, Some(&loud));
        assert!(mix.iter().all(|sample| sample.abs() <= 0.951));
        assert!(mix[0] > 0.3 && mix[1] < -0.94);
        let mix = mix_for(&[0.75; pcm::FRAME_SAMPLES], Some(&quiet));
        assert!(mix.iter().all(|&sample| (sample - 0.55).abs() < 1e-6));
    }

    #[test]
    fn speaking_has_distinct_attack_and_release_thresholds() {
        let mut detector = Detector::default();
        detector.observe(0.020);
        assert!(!detector.speaking);
        detector.observe(0.020);
        assert!(detector.speaking);
        for _ in 0..20 {
            detector.observe(0.010);
        }
        assert!(detector.speaking);
        for _ in 0..7 {
            detector.observe(0.0);
        }
        assert!(detector.speaking);
        detector.observe(0.0);
        assert!(!detector.speaking);
        for _ in 0..20 {
            detector.observe(0.010);
        }
        assert!(!detector.speaking);
    }

    #[tokio::test]
    async fn consent_from_an_ended_conference_cannot_join_its_successor() {
        let room = Arc::new(VoiceRoom::default());
        let (first, _) = room.join(1, None).unwrap();
        let previous = first.generation;
        let local = room.join_local(previous).unwrap();
        local.activate_local(false).unwrap();
        drop(first);
        let (next, first) = room.join(2, None).unwrap();
        assert!(first);
        assert!(!local.endpoint.active.load(Ordering::Acquire));
        assert!(room.join_local(previous).is_err());
        room.wait_closed(previous).await;
        let accepted = room.join_local(next.generation).unwrap();
        drop(local);
        assert!(room.mute_local(true).is_ok());
        drop(accepted);
        drop(next);
    }

    fn lane(id: u64) -> Lane {
        Lane::new(
            id,
            Arc::new(Endpoint {
                input: Mutex::new(mpsc::channel(QUEUE).1),
                output: watch::channel(None).0,
                mute: watch::channel(Mute::default()).0,
                stop: watch::channel(false).0,
                active: AtomicBool::new(true),
                devices: None,
            }),
        )
        .unwrap()
    }

    #[test]
    fn silence_and_a_solo_microphone_do_not_encode_a_downlink_for_the_speaker() {
        let mut lanes = BTreeMap::from([(1, lane(1)), (2, lane(2))]);
        mix(&mut lanes, 0);
        assert!(
            lanes
                .values()
                .all(|lane| lane.endpoint.output.borrow().is_none())
        );
        let speaker = lanes.get_mut(&1).unwrap();
        speaker.samples.fill(0.3);
        speaker.measure();
        mix(&mut lanes, 1);
        assert!(lanes[&1].endpoint.output.borrow().is_none());
        assert!(matches!(
            lanes[&2].endpoint.output.borrow().as_deref(),
            Some(Output::Remote(packet)) if packet.sequence == 1
        ));
    }

    #[test]
    #[ignore = "run explicitly to measure Opus and mix throughput"]
    fn group_voice_cpu() {
        const FRAMES: u64 = 500;
        for participants in [2u64, 4, 8, 16] {
            let mut lanes = (1..=participants)
                .map(|id| (id, lane(id)))
                .collect::<BTreeMap<_, _>>();
            let packets = (1..=participants)
                .map(|id| {
                    let mut encoder = pcm::encoder().unwrap();
                    let tone = (0..pcm::FRAME_SAMPLES)
                        .map(|index| {
                            let angle =
                                std::f32::consts::TAU * (350.0 + 50.0 * id as f32) * index as f32
                                    / pcm::SAMPLE_RATE as f32;
                            0.20 * angle.sin()
                        })
                        .collect::<Vec<_>>();
                    (0..FRAMES)
                        .map(|_| pcm::encode(&mut encoder, &tone).unwrap())
                        .collect::<Vec<_>>()
                })
                .collect::<Vec<_>>();
            let start = Instant::now();
            for sequence in 0..FRAMES {
                for (lane, packets) in lanes.values_mut().zip(&packets) {
                    let remote = lane.remote.as_mut().unwrap();
                    lane.samples =
                        pcm::decode(&mut remote.decoder, Some(&packets[sequence as usize]))
                            .unwrap();
                    lane.measure();
                }
                mix(&mut lanes, sequence);
            }
            let ms = start.elapsed().as_secs_f64() * 1000.0 / FRAMES as f64;
            println!(
                "{participants} remote: {ms:.3} ms / 20 ms, {:.1}% of one core",
                ms * 5.0
            );
        }
    }
}
