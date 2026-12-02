use std::{
    fs::{File, OpenOptions},
    io::{self, BufReader, Read, Seek, SeekFrom, Write},
    path::PathBuf,
    sync::Arc,
    time::Duration,
};

use anyhow::{Context as _, Result, bail, ensure};
use clap::{Args, Subcommand, ValueEnum};
use kd_sdk::{
    Approval, AssistanceError, ConnectOptions, HostEvent, HostOptions, HostPolicy, KubeDesk,
    MicrophonePermission, Permission, VOICE_FRAME_SAMPLES as FRAME, VOICE_SAMPLE_RATE as RATE,
    VoiceBackend, VoiceFrame, VoiceHandle, VoiceIo, VoicePhase, VoicePlayback, VoiceState,
};
use tokio::sync::mpsc;

use crate::{ClientConfig, Connection, builder, connect_session, options};

#[derive(Subcommand)]
pub(super) enum Command {
    /// Call a peer that explicitly answers from the host panel or CLI.
    Call(Box<Peer>),
    /// Wait for and answer an incoming call from the connected peer.
    Answer(Box<Peer>),
    /// Connect two encrypted loopback endpoints and record a test call in both directions.
    Loopback(Loopback),
}

#[derive(Args)]
pub(super) struct Peer {
    #[command(flatten)]
    connection: Connection,
    /// Mono signed 16-bit little-endian PCM at 48 kHz.
    #[arg(long, conflicts_with = "tone")]
    input: Option<PathBuf>,
    /// Sine frequency in Hz (default 440).
    #[arg(long)]
    tone: Option<f64>,
    /// A new 48 kHz mono PCM16 WAV file to write.
    #[arg(long)]
    output: PathBuf,
    #[arg(long, default_value_t = 3, value_parser = clap::value_parser!(u64).range(1..=300))]
    duration: u64,
}

#[derive(Clone, Copy, ValueEnum)]
enum Caller {
    Controller,
    Host,
}

#[derive(Args)]
pub(super) struct Loopback {
    #[arg(long, value_enum, default_value = "controller")]
    caller: Caller,
    #[arg(long, conflicts_with = "controller_tone")]
    controller_input: Option<PathBuf>,
    #[arg(long)]
    controller_tone: Option<f64>,
    #[arg(long, conflicts_with = "host_tone")]
    host_input: Option<PathBuf>,
    #[arg(long)]
    host_tone: Option<f64>,
    #[arg(long)]
    controller_output: PathBuf,
    #[arg(long)]
    host_output: PathBuf,
    #[arg(long, default_value_t = 3, value_parser = clap::value_parser!(u64).range(1..=300))]
    duration: u64,
}

pub(super) async fn run(config: ClientConfig, command: Command) -> Result<()> {
    match command {
        Command::Loopback(args) => loopback(args).await,
        Command::Call(args) => peer(config, *args, true).await,
        Command::Answer(args) => peer(config, *args, false).await,
    }
}

async fn peer(config: ClientConfig, mut args: Peer, caller: bool) -> Result<()> {
    ensure!(
        args.connection.agent_token.is_none(),
        "voice requires interactive session authentication"
    );
    let desk = builder(config, args.connection.server.take()).build()?;
    let mut connect = options(&mut args.connection);
    connect.permissions = vec![Permission::Voice];
    connect.legacy_presence = true;
    connect.voice = Some(backend(args.input, args.tone, args.output)?);
    let mut session = connect_session(&desk, &args.connection, connect).await?;
    let voice = session
        .features()
        .voice()
        .context("peer does not support voice")?;
    let id = if caller {
        voice.call().await?
    } else {
        let id = wait(&voice, VoicePhase::Incoming, None).await?.id;
        voice.answer(id).await?;
        id
    };
    let active = wait(&voice, VoicePhase::Active, Some(id)).await?;
    print_state(session.session_id(), active);
    let mut changes = voice.changes();
    tokio::select! {
        _ = changes.wait_for(|state| state.phase == VoicePhase::Idle) => {},
        _ = tokio::time::sleep(Duration::from_secs(args.duration)) => voice.hang_up(id).await?,
        _ = tokio::signal::ctrl_c() => voice.hang_up(id).await?,
    }
    print_state(session.session_id(), voice.state());
    session.close().await?;
    Ok(())
}

async fn loopback(args: Loopback) -> Result<()> {
    ensure!(
        args.controller_output != args.host_output,
        "output files must be distinct"
    );
    let root = tempfile::tempdir()?;
    let node = |name| -> kd_sdk::Result<KubeDesk> {
        KubeDesk::builder()
            .data_dir(root.path().join(name))
            .listen("127.0.0.1:0".parse().expect("literal address"))
            .server("")
            .build()
    };
    let host = node("host")?;
    let controller = node("controller")?;
    let mut server = host
        .host(HostOptions {
            approval: Approval::Auto,
            pattern: true,
            policy: HostPolicy {
                permissions: vec![Permission::Voice],
                ..Default::default()
            },
            assistance: kd_sdk::AssistanceOptions {
                voice: Some(backend(
                    args.host_input,
                    args.host_tone.or(Some(660.0)),
                    args.host_output,
                )?),
                ..Default::default()
            },
            ..Default::default()
        })
        .await?;
    let mut session = controller
        .connect_direct(
            host.local_addr()?,
            Some(host.public_key()),
            ConnectOptions {
                permissions: vec![Permission::Voice],
                voice: Some(backend(
                    args.controller_input,
                    args.controller_tone,
                    args.controller_output,
                )?),
                ..Default::default()
            },
        )
        .await?;
    let host_id = tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            if let HostEvent::SessionStarted { session_id, .. } = server.next_event().await? {
                return Ok::<_, kd_sdk::Error>(session_id);
            }
        }
    })
    .await??;
    let host_voice = server
        .features(&host_id)
        .and_then(|features| features.voice())
        .context("host voice")?;
    let controller_voice = session.features().voice().context("controller voice")?;
    let (caller, receiver) = match args.caller {
        Caller::Controller => (&controller_voice, &host_voice),
        Caller::Host => (&host_voice, &controller_voice),
    };
    let id = caller.call().await?;
    let incoming = wait(receiver, VoicePhase::Incoming, None).await?;
    receiver.answer(incoming.id).await?;
    wait(caller, VoicePhase::Active, Some(id)).await?;
    wait(receiver, VoicePhase::Active, Some(incoming.id)).await?;
    tokio::time::sleep(Duration::from_secs(args.duration)).await;
    caller.hang_up(id).await?;
    wait(receiver, VoicePhase::Idle, Some(incoming.id)).await?;
    session.close().await?;
    server.stop().await?;
    println!("Voice loopback complete. Recorded 48 kHz mono PCM on both endpoints.");
    Ok(())
}

async fn wait(voice: &VoiceHandle, phase: VoicePhase, id: Option<u64>) -> Result<VoiceState> {
    let mut states = voice.changes();
    let state = *tokio::time::timeout(
        Duration::from_secs(35),
        states.wait_for(|state| {
            id.is_none_or(|id| state.id == id)
                && (state.phase == phase || state.end_reason.is_some())
        }),
    )
    .await??;
    ensure!(
        state.phase == phase,
        "voice call ended: {:?}",
        state.end_reason
    );
    Ok(state)
}

pub(super) fn print_state(session: &str, state: VoiceState) {
    println!(
        "Voice session={session} call={} phase={:?} muted={} peer_muted={} end={:?}",
        state.id, state.phase, state.local_muted, state.peer_muted, state.end_reason
    );
}

pub(super) async fn host_command(
    host: &kd_sdk::HostHandle,
    action: &str,
    session: &str,
    value: &str,
) -> Result<()> {
    let voice = host
        .features(session)
        .and_then(|features| features.voice())
        .context("no voice-capable session")?;
    if action == "voice-call" {
        voice.call().await?;
        return Ok(());
    }
    let (id, setting) = value.split_once(' ').unwrap_or((value, ""));
    let id = id.parse().context("expected the call ID")?;
    match action {
        "voice-answer" => voice.answer(id).await?,
        "voice-reject" => voice.reject(id).await?,
        "voice-hang-up" => voice.hang_up(id).await?,
        "voice-mute" => {
            voice
                .set_muted(id, setting.parse().context("expected true or false")?)
                .await?
        }
        _ => bail!("unknown voice action"),
    }
    Ok(())
}

struct Files {
    input: Option<PathBuf>,
    tone: f64,
    output: PathBuf,
}

pub(super) fn backend(
    input: Option<PathBuf>,
    tone: Option<f64>,
    output: PathBuf,
) -> Result<Arc<dyn VoiceBackend>> {
    let tone = tone.unwrap_or(440.0);
    ensure!(
        (20.0..=8000.0).contains(&tone),
        "tone must be from 20 to 8000 Hz"
    );
    Ok(Arc::new(Files {
        input,
        tone,
        output,
    }))
}

#[async_trait::async_trait]
impl VoiceBackend for Files {
    async fn microphone_permission(&self) -> Result<MicrophonePermission, AssistanceError> {
        Ok(MicrophonePermission::Granted)
    }

    async fn open(&self) -> Result<VoiceIo, AssistanceError> {
        let mut input = self
            .input
            .as_ref()
            .map(File::open)
            .transpose()?
            .map(BufReader::new);
        let mut writer = OpenOptions::new()
            .create_new(true)
            .write(true)
            .open(&self.output)?;
        writer.write_all(&wav_header(0))?;
        tracing::info!("file voice backend opened");
        let tone = self.tone;
        let (send, capture) = mpsc::channel(3);
        let task = tokio::spawn(async move {
            let mut ticker = tokio::time::interval(Duration::from_millis(20));
            ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
            for sequence in 0u64.. {
                ticker.tick().await;
                let samples = if let Some(input) = &mut input {
                    match read_frame(input) {
                        Ok(samples) => samples,
                        Err(error) => {
                            tracing::warn!(%error, "voice test source stopped");
                            break;
                        }
                    }
                } else {
                    let first = sequence * FRAME as u64;
                    (0..FRAME)
                        .map(|i| {
                            (0.3 * (std::f64::consts::TAU * tone * (first + i as u64) as f64
                                / f64::from(RATE))
                            .sin()) as f32
                        })
                        .collect()
                };
                if matches!(
                    send.try_send(VoiceFrame { sequence, samples }),
                    Err(mpsc::error::TrySendError::Closed(_))
                ) {
                    break;
                }
            }
        });
        Ok(VoiceIo {
            capture,
            playback: Box::new(Wav {
                writer,
                bytes: 0,
                task,
            }),
        })
    }
}

fn read_frame(input: &mut impl Read) -> io::Result<Vec<f32>> {
    let mut bytes = [0; FRAME * 2];
    let mut used = 0;
    while used < bytes.len() {
        let read = input.read(&mut bytes[used..])?;
        if read == 0 {
            break;
        }
        used += read;
    }
    if !used.is_multiple_of(2) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "truncated PCM sample",
        ));
    }
    Ok(bytes
        .chunks_exact(2)
        .map(|sample| {
            f32::from(i16::from_le_bytes(
                sample.try_into().expect("fixed sample size"),
            )) / 32768.0
        })
        .collect())
}

struct Wav {
    writer: File,
    bytes: u32,
    task: tokio::task::JoinHandle<()>,
}
impl VoicePlayback for Wav {
    fn push(&mut self, samples: &[f32]) -> Result<(), AssistanceError> {
        let bytes: Vec<_> = samples
            .iter()
            .flat_map(|sample| ((sample.clamp(-1.0, 1.0) * 32767.0) as i16).to_le_bytes())
            .collect();
        let next = self
            .bytes
            .checked_add(bytes.len() as u32)
            .filter(|size| *size <= u32::MAX - 36)
            .ok_or(AssistanceError::Invalid("WAV size limit"))?;
        self.writer.write_all(&bytes)?;
        self.bytes = next;
        Ok(())
    }
}
impl Drop for Wav {
    fn drop(&mut self) {
        self.task.abort();
        if let Err(error) = self
            .writer
            .seek(SeekFrom::Start(0))
            .and_then(|_| self.writer.write_all(&wav_header(self.bytes)))
        {
            tracing::warn!(%error, "could not complete voice WAV file");
        }
    }
}

fn wav_header(bytes: u32) -> [u8; 44] {
    let mut header =
        *b"RIFF\0\0\0\0WAVEfmt \x10\0\0\0\x01\0\x01\0\0\0\0\0\0\0\0\0\x02\0\x10\0data\0\0\0\0";
    header[4..8].copy_from_slice(&(36 + bytes).to_le_bytes());
    header[24..28].copy_from_slice(&RATE.to_le_bytes());
    header[28..32].copy_from_slice(&(RATE * 2).to_le_bytes());
    header[40..].copy_from_slice(&bytes.to_le_bytes());
    header
}
