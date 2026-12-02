use std::{
    future::{Future, poll_fn},
    path::PathBuf,
    pin::{Pin, pin},
    rc::Rc,
    sync::Arc,
    task::{Context, Poll},
    time::{Duration, Instant},
};

use kd_sdk::{
    ConnectDelegate, ConnectOptions, ConnectionPath, Display, InputEvent, KubeDesk,
    MouseButtonKind, PeerInfo, Permission, RemoteSession, Result, VideoFrame, WheelUnit,
    WindowsSessionSelector,
};

mod png;
mod script;

use script::Step;

const USAGE: &str = "remote-probe --server <address> --id <device-id> --password <password, or - to ask for approval> [--data-dir <directory>] [--path auto|direct|relay] [--windows-session console|<id>|<user>] --script <file.json> --out <directory>";

fn invalid(message: impl Into<String>) -> kd_sdk::Error {
    kd_sdk::Error::Connection(message.into())
}

struct Options {
    server: String,
    id: String,
    password: String,
    data_dir: Option<PathBuf>,
    path: ConnectionPath,
    windows_session: Option<WindowsSessionSelector>,
    script: PathBuf,
    out: PathBuf,
}

impl Options {
    fn parse() -> Result<Option<Self>> {
        let mut values = std::collections::BTreeMap::new();
        let mut args = std::env::args_os().skip(1);
        while let Some(flag) = args.next() {
            if flag == "--help" || flag == "-h" {
                println!("{USAGE}");
                return Ok(None);
            }
            let flag = flag
                .into_string()
                .map_err(|_| invalid("option name must be UTF-8"))?;
            if !matches!(
                flag.as_str(),
                "--server"
                    | "--id"
                    | "--password"
                    | "--data-dir"
                    | "--script"
                    | "--out"
                    | "--path"
                    | "--windows-session"
            ) {
                return Err(invalid(format!("unknown option {flag}; {USAGE}")));
            }
            let value = args
                .next()
                .filter(|value| !value.is_empty())
                .ok_or_else(|| invalid(format!("missing value for {flag}")))?;
            if values.insert(flag.clone(), value).is_some() {
                return Err(invalid(format!("duplicate option {flag}")));
            }
        }
        let mut required = |flag: &str| {
            values
                .remove(flag)
                .ok_or_else(|| invalid(format!("missing {flag}; {USAGE}")))
        };
        let server = required("--server")?;
        let id = required("--id")?;
        let password = required("--password")?;
        let script = required("--script")?.into();
        let out = required("--out")?.into();
        let text = |value: std::ffi::OsString| {
            value
                .into_string()
                .map_err(|_| invalid("server, ID and password must be UTF-8"))
        };
        Ok(Some(Self {
            server: text(server)?,
            id: text(id)?,
            password: text(password)?,
            data_dir: values.remove("--data-dir").map(PathBuf::from),
            path: match values.remove("--path").as_deref().and_then(|v| v.to_str()) {
                None | Some("auto") => ConnectionPath::Auto,
                Some("direct") => ConnectionPath::DirectOnly,
                Some("relay") => ConnectionPath::RelayOnly,
                Some(other) => return Err(invalid(format!("unknown path {other}"))),
            },
            windows_session: values
                .remove("--windows-session")
                .map(text)
                .transpose()?
                .map(|value| value.parse().map_err(invalid))
                .transpose()?,
            script,
            out,
        }))
    }
}

struct IdentityNotice;

impl ConnectDelegate for IdentityNotice {
    fn show_sas(&self, peer: &PeerInfo) {
        eprintln!(
            "SAS={} fingerprint={} first_use={}; compare SAS on both devices",
            peer.sas, peer.fingerprint, peer.first_use
        );
    }
}

fn main() {
    if let Err(error) = entry() {
        eprintln!("remote-probe: {error}");
        std::process::exit(1);
    }
}

fn entry() -> Result<()> {
    let Some(options) = Options::parse()? else {
        return Ok(());
    };
    // Validate the entire script before connecting or posting any input.
    let steps = script::parse(&std::fs::read_to_string(&options.script)?)?;
    std::fs::create_dir_all(&options.out)?;
    kd_sdk::run(run(options, steps))?
}

async fn run(options: Options, steps: Vec<Step>) -> Result<()> {
    let mut builder = KubeDesk::builder()
        .server(options.server)
        .on_server_trust(|trust| {
            eprintln!(
                "server fingerprint={}; first-use discovery can be intercepted; verify independently",
                trust.fingerprint
            );
        });
    if let Some(directory) = options.data_dir {
        builder = builder.data_dir(directory);
    }
    let desk = builder.build()?;
    eprintln!(
        "data_dir={} script={} out={}",
        desk.data_dir().display(),
        options.script.display(),
        options.out.display()
    );
    let session = desk
        .connect(
            &options.id,
            ConnectOptions {
                password: (options.password != "-").then_some(options.password),
                permissions: vec![Permission::View, Permission::Input, Permission::Chat],
                path: options.path,
                windows_session: options.windows_session.clone(),
                delegate: Some(Rc::new(IdentityNotice)),
                ..Default::default()
            },
        )
        .await?;
    eprintln!(
        "connected path={} SAS={}",
        session.path().as_str(),
        session.peer().sas
    );
    let started = Instant::now();
    let mut probe = Probe {
        session,
        latest: None,
        received: 0,
        held: Vec::new(),
    };
    // Cleanup runs after every script/setup error, including failed PNG writes.
    let result = probe.execute(&steps, &options.out).await;
    let elapsed = started.elapsed().as_secs_f64();
    let stats = probe.session.statistics();
    let released = probe.release_all().await;
    eprintln!(
        "health link={:?} host_input={:?} close_reason={}",
        probe.session.link_status(),
        probe.session.host_input_status(),
        probe.session.close_reason().unwrap_or("none"),
    );
    let closed = probe.session.close().await;
    eprintln!(
        "release_all={} encrypted_close={}",
        if released.is_ok() { "ok" } else { "error" },
        if closed.is_ok() { "ok" } else { "error" }
    );
    for error in [
        result.as_ref().err(),
        released.as_ref().err(),
        closed.as_ref().err(),
    ]
    .into_iter()
    .flatten()
    {
        eprintln!("session error: {error}");
    }
    // The public SDK exposes decoded pixels but no negotiated codec identifier.
    // Report its absence explicitly instead of guessing from codec preferences.
    println!(
        "{{\"type\":\"summary\",\"success\":{},\"received_frames\":{},\"decoded_frames\":{},\"average_fps\":{:.3},\"duration_ms\":{:.3},\"rtt_ms\":{:.3},\"codec\":null,\"codec_status\":\"unavailable-in-sdk\",\"path\":\"{}\"}}",
        result.is_ok() && released.is_ok() && closed.is_ok(),
        probe.received,
        stats.decoded_frames,
        probe.received as f64 / elapsed.max(f64::EPSILON),
        elapsed * 1000.0,
        stats.rtt_ms,
        stats.path.as_str(),
    );
    result.and(released).and(closed)
}

#[derive(Clone, PartialEq)]
enum Held {
    Key(String),
    Button(MouseButtonKind),
}

impl Held {
    fn event(&self, down: bool) -> InputEvent {
        match self {
            Self::Key(code) => InputEvent::Key {
                code: code.clone(),
                down,
            },
            Self::Button(button) => InputEvent::MouseButton {
                button: *button,
                down,
            },
        }
    }
}

struct Probe {
    session: RemoteSession,
    latest: Option<Arc<VideoFrame>>,
    received: u64,
    held: Vec<Held>,
}

impl Probe {
    async fn execute(&mut self, steps: &[Step], out: &std::path::Path) -> Result<()> {
        let permissions = self.session.permissions();
        if !permissions.contains(&Permission::View) || !permissions.contains(&Permission::Input) {
            return Err(invalid("the host must grant View and Input"));
        }
        let display = self
            .session
            .displays()
            .await?
            .displays
            .into_iter()
            .find(|display| display.primary)
            .ok_or_else(|| invalid("remote primary display is unavailable"))?;
        self.session.select_display(display.id).await?;
        for (index, step) in steps.iter().enumerate() {
            let started = Instant::now();
            let result = self.step(step, &display, out).await;
            eprintln!(
                "step={}/{} action={} elapsed_ms={:.3} status={} path={} SAS={}",
                index + 1,
                steps.len(),
                step.name(),
                started.elapsed().as_secs_f64() * 1000.0,
                if result.is_ok() { "ok" } else { "error" },
                self.session.path().as_str(),
                self.session.peer().sas,
            );
            result?;
            self.drain_ready().await?;
        }
        Ok(())
    }

    async fn step(&mut self, step: &Step, display: &Display, out: &std::path::Path) -> Result<()> {
        match step {
            Step::Wait(ms) => self.wait(Duration::from_millis(*ms)).await?,
            Step::Move(x, y) => {
                if *x < 0 || *y < 0 || *x as u32 >= display.width || *y as u32 >= display.height {
                    return Err(invalid("move is outside the remote primary display"));
                }
                self.session
                    .send_input(InputEvent::MouseMove {
                        display_id: display.id,
                        x: *x,
                        y: *y,
                    })
                    .await?;
            }
            Step::Click(button) => self.click(*button).await?,
            Step::DoubleClick => {
                self.click(MouseButtonKind::Left).await?;
                self.wait(Duration::from_millis(80)).await?;
                self.click(MouseButtonKind::Left).await?;
            }
            Step::Wheel(dx, dy) => {
                self.session
                    .send_input(InputEvent::Wheel {
                        dx: *dx,
                        dy: *dy,
                        unit: WheelUnit::Line,
                    })
                    .await?
            }
            Step::Key(code, down) => self.transition(Held::Key(code.clone()), *down).await?,
            Step::Combo(codes) => {
                // Release just the keys introduced by this combo, preserving any
                // explicit key-down state established by an earlier script step.
                let mut pressed = Vec::new();
                for code in codes {
                    let held = Held::Key(code.clone());
                    if !self.held.contains(&held) {
                        self.transition(held.clone(), true).await?;
                        pressed.push(held);
                    }
                }
                for held in pressed.into_iter().rev() {
                    self.transition(held, false).await?;
                }
            }
            Step::Chat(text) => self.session.send_chat(text.clone()).await?,
            Step::ChatRecv => {
                let text = self.session.recv_chat().await?;
                eprintln!("chat_received={text:?}");
            }
            Step::Text(text) => {
                self.session
                    .send_input(InputEvent::Text(text.clone()))
                    .await?
            }
            Step::Snapshot(name) => {
                self.drain_ready().await?;
                if self.latest.is_none() {
                    let mut timeout = Deadline::after(Duration::from_secs(10))?;
                    match next_frame(&mut self.session, Some(&mut timeout)).await? {
                        Some(frame) => self.record(frame),
                        None => return Err(invalid("no decoded frame within 10 seconds")),
                    }
                }
                let frame = self
                    .latest
                    .as_ref()
                    .ok_or_else(|| invalid("no decoded frame"))?;
                let path = out.join(format!("{name}.png"));
                png::save(&path, frame)?;
                eprintln!(
                    "snapshot={} size={}x{} pts_us={}",
                    path.display(),
                    frame.width,
                    frame.height,
                    frame.pts_us
                );
            }
        }
        Ok(())
    }

    async fn transition(&mut self, held: Held, down: bool) -> Result<()> {
        // Track before sending: an error may occur after partial transmission.
        if down && !self.held.contains(&held) {
            self.held.push(held.clone());
        }
        self.session.send_input(held.event(down)).await?;
        if !down {
            self.held.retain(|input| input != &held);
        }
        Ok(())
    }

    async fn click(&mut self, button: MouseButtonKind) -> Result<()> {
        self.transition(Held::Button(button), true).await?;
        self.transition(Held::Button(button), false).await
    }

    async fn release_all(&mut self) -> Result<()> {
        let mut first_error = None;
        for held in self.held.clone().into_iter().rev() {
            if let Err(error) = self.transition(held, false).await {
                first_error.get_or_insert(error);
            }
        }
        first_error.map_or(Ok(()), Err)
    }

    fn record(&mut self, frame: Arc<VideoFrame>) {
        self.received += 1;
        self.latest = Some(frame);
    }

    async fn drain_ready(&mut self) -> Result<()> {
        while let Some(frame) = next_frame(&mut self.session, None).await? {
            self.record(frame);
        }
        Ok(())
    }

    async fn wait(&mut self, duration: Duration) -> Result<()> {
        let mut deadline = Deadline::after(duration)?;
        while let Some(frame) = next_frame(&mut self.session, Some(&mut deadline)).await? {
            self.record(frame);
        }
        Ok(())
    }
}

// The SDK owns the runtime. A standard-library deadline wakes its executor
// without blocking the main-thread video driver or adding a runtime dependency.
struct Deadline {
    at: Instant,
    armed: bool,
}

impl Deadline {
    fn after(duration: Duration) -> Result<Self> {
        Ok(Self {
            at: Instant::now()
                .checked_add(duration)
                .ok_or_else(|| invalid("wait duration is too large"))?,
            armed: false,
        })
    }
}

impl Future for Deadline {
    type Output = ();

    fn poll(mut self: Pin<&mut Self>, context: &mut Context<'_>) -> Poll<()> {
        if Instant::now() >= self.at {
            return Poll::Ready(());
        }
        if !self.armed {
            self.armed = true;
            let at = self.at;
            let waker = context.waker().clone();
            std::thread::spawn(move || {
                std::thread::sleep(at.saturating_duration_since(Instant::now()));
                waker.wake();
            });
        }
        Poll::Pending
    }
}

async fn next_frame(
    session: &mut RemoteSession,
    mut deadline: Option<&mut Deadline>,
) -> Result<Option<Arc<VideoFrame>>> {
    let mut frame = pin!(session.next_frame());
    poll_fn(|context| {
        if let Some(timer) = deadline.as_deref_mut()
            && Pin::new(timer).poll(context).is_ready()
        {
            return Poll::Ready(Ok(None));
        }
        match frame.as_mut().poll(context) {
            Poll::Ready(Some(frame)) => Poll::Ready(Ok(Some(frame))),
            Poll::Ready(None) => Poll::Ready(Err(kd_sdk::Error::Closed)),
            Poll::Pending if deadline.is_none() => Poll::Ready(Ok(None)),
            Poll::Pending => Poll::Pending,
        }
    })
    .await
}
