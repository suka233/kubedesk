use std::path::Path;

use anyhow::{Context, Result, bail};
use kd_sdk::{
    AnnotationPoint, AnnotationStyle, AnnotationTool, CollaborationChanges, InputEvent,
    MouseButtonKind, PresenceEvent, PresencePoint, PresencePointer, PresenceState, RemoteSession,
    SessionCollaboration, WheelUnit, unstable_internal::collaboration as wire_json,
};
use serde_json::{Value, json};
use tokio::{
    io::{AsyncBufReadExt, AsyncRead, BufReader},
    sync::broadcast,
};

pub(crate) fn emit(kind: &str, value: Value) {
    println!("{}", json!({"event": kind, "data": value}));
}

struct Observer {
    state: CollaborationChanges<PresenceState>,
    positions: CollaborationChanges<Option<PresencePointer>>,
    pointers: broadcast::Receiver<PresencePointer>,
    signals: broadcast::Receiver<PresencePointer>,
    events: broadcast::Receiver<PresenceEvent>,
}

impl Observer {
    fn new(api: &SessionCollaboration) -> Self {
        let mut state = api.changes();
        let mut positions = api.holder_positions();
        emit("presence", wire_json::state(&state.latest()));
        if let Some(position) = positions.latest().as_ref() {
            emit("holder_position", wire_json::pointer(position));
        }
        Self {
            state,
            positions,
            pointers: api.pointers(),
            signals: api.signals(),
            events: api.events(),
        }
    }

    async fn next(&mut self) -> bool {
        tokio::select! {
            biased;
            result = self.state.changed() => match result {
                Ok(state) => emit("presence", wire_json::state(&state)),
                Err(_) => return false,
            },
            result = self.positions.changed() => match result {
                Ok(position) => {
                    if self.state.has_changed() {
                        emit("presence", wire_json::state(&self.state.latest()));
                    }
                    if let Some(position) = position.as_ref() {
                        emit("holder_position", wire_json::pointer(position));
                    }
                }
                Err(_) => return false,
            },
            result = self.pointers.recv() => if let Ok(pointer) = result { emit("pointer", wire_json::pointer(&pointer)); },
            result = self.signals.recv() => if let Ok(signal) = result { emit("signal", wire_json::pointer(&signal)); },
            result = self.events.recv() => if let Ok(event) = result { emit("notice", wire_json::event(&event)); },
        }
        true
    }
}

pub(crate) async fn run(mut session: RemoteSession, script: &Path) -> Result<()> {
    let input: Box<dyn AsyncRead + Unpin> = if script == Path::new("-") {
        Box::new(tokio::io::stdin())
    } else {
        Box::new(tokio::fs::File::open(script).await?)
    };
    let displays = session.displays().await?;
    let display = displays.displays.first().context("no display")?;
    let display_id = display.id;
    let mut frames = session.frame_receiver();
    let mut voice = session.features().voice().map(|voice| voice.changes());
    let presence = session.collaboration();
    let mut ink = session.annotation_reader().map(|reader| reader.subscribe());
    let mut annotation = session.features().annotation_status();
    let group = session.group_chat();
    let mut chat = group.as_ref().map(|group| group.messages());
    let mut chat_state = group.as_ref().map(|group| group.state());
    emit(
        "ready",
        json!({"display_id": display_id, "display_ids": displays.displays.iter().map(|display| display.id).collect::<Vec<_>>(),
            "width": display.width, "height": display.height, "collaboration": presence.is_some(),
            "shared_annotation": ink.is_some(), "group_chat": group.is_some(), "voice": voice.is_some()}),
    );
    if let Some(state) = &mut chat_state {
        emit(
            "group_chat_state",
            state
                .borrow_and_update()
                .as_ref()
                .map_or(Value::Null, wire_json::chat_join),
        );
    }
    if let Some(status) = &mut annotation {
        emit("annotation_state", json!(*status.borrow_and_update()));
    }
    let mut observer = presence.as_ref().map(Observer::new);
    let mut lines = BufReader::new(input).lines();
    loop {
        tokio::select! {
            line = lines.next_line() => {
                let Some(line) = line? else { break };
                let command = match serde_json::from_str::<Value>(&line) {
                    Ok(command) => command,
                    Err(error) => { emit("error", json!({"message": error.to_string()})); continue; }
                };
                if command["op"] == "close" {
                    emit("result", json!({"id": command["id"], "ok": true}));
                    break;
                }
                let result = if command["op"] == "wait_frame" {
                    match tokio::time::timeout(std::time::Duration::from_secs(5), frames.recv()).await {
                        Ok(Some(frame)) => {
                            emit("video_frame", json!({"display_id":frame.display_id, "pts_us":frame.pts_us}));
                            Ok(())
                        }
                        _ => Err(anyhow::anyhow!("no video frame arrived")),
                    }
                } else {
                    execute(&session, presence.as_ref(), display_id, &command).await
                };
                emit("result", json!({"id": command["id"], "ok":result.is_ok(), "error":result.err().map(|error| error.to_string())}));
            }
            state = async { match &mut voice {
                Some(voice) => voice.changed().await.map(|()| *voice.borrow_and_update()),
                None => std::future::pending().await,
            } } => match state {
                Ok(state) => emit("voice", json!(state)),
                Err(_) => voice = None,
            },
            alive = async {
                match &mut observer {
                    Some(observer) => observer.next().await,
                    None => std::future::pending().await,
                }
            } => if !alive { observer = None; },
            update = async { match &mut ink {
                Some(ink) => ink.recv().await,
                None => std::future::pending().await,
            } } => match update {
                Ok(update) => emit("annotation", json!(&*update)),
                Err(_) => ink = None,
            },
            update = async { match &mut annotation {
                Some(status) => status.changed().await.map(|()| *status.borrow_and_update()),
                None => std::future::pending().await,
            } } => match update {
                Ok(update) => emit("annotation_state", json!(update)),
                Err(_) => annotation = None,
            },
            update = async { match &mut chat_state {
                Some(state) => state.changed().await.map(|()| *state.borrow_and_update()),
                None => std::future::pending().await,
            } } => match update {
                Ok(update) => emit("group_chat_state", update.as_ref().map_or(Value::Null, wire_json::chat_join)),
                Err(_) => chat_state = None,
            },
            incoming = async { match &mut chat {
                Some(chat) => chat.recv().await,
                None => std::future::pending().await,
            } } => match incoming {
                Ok(message) => emit("group_chat", wire_json::chat_message(&message)),
                Err(broadcast::error::RecvError::Closed) => chat = None,
                Err(broadcast::error::RecvError::Lagged(_)) => {},
            },
            incoming = session.recv_chat(), if group.is_none() && session.permissions().contains(&kd_sdk::Permission::Chat) => match incoming {
                Ok(text) => emit("chat", json!({"text":text})),
                Err(kd_sdk::Error::Closed) => break,
                Err(_) => {},
            },
        }
    }
    session.close().await?;
    Ok(())
}

async fn execute(
    session: &RemoteSession,
    presence: Option<&SessionCollaboration>,
    display: u64,
    value: &Value,
) -> Result<()> {
    let display = value["display_id"].as_u64().unwrap_or(display);
    let integer = |key| {
        value[key]
            .as_i64()
            .context(format!("{key} must be an integer"))
    };
    let point = || -> Result<PresencePoint> {
        Ok(PresencePoint {
            display_id: display,
            x: value["x"].as_f64().context("x required")? as f32,
            y: value["y"].as_f64().context("y required")? as f32,
        })
    };
    let presence = || presence.context("presence negotiation disabled or unsupported");
    let voice = || session.features().voice().context("voice unavailable");
    let annotation = || {
        session
            .annotation()
            .context("annotation drawing unavailable")
    };
    let left = |down| InputEvent::MouseButton {
        button: MouseButtonKind::Left,
        down,
    };
    match value["op"].as_str().context("op required")? {
        "move" => {
            session
                .send_input(InputEvent::MouseMove {
                    display_id: display,
                    x: integer("x")?.try_into()?,
                    y: integer("y")?.try_into()?,
                })
                .await?
        }
        "click" => {
            session.send_input(left(true)).await?;
            session.send_input(left(false)).await?;
        }
        "button" => {
            session
                .send_input(left(value["down"].as_bool().context("down required")?))
                .await?
        }
        "key" => {
            session
                .send_input(InputEvent::Key {
                    code: value["code"]
                        .as_str()
                        .context("W3C key code required")?
                        .into(),
                    down: value["down"].as_bool().context("down required")?,
                })
                .await?
        }
        "wheel" => {
            session
                .send_input(InputEvent::Wheel {
                    dx: 0.0,
                    dy: value["dy"].as_f64().context("dy required")?,
                    unit: WheelUnit::Line,
                })
                .await?
        }
        "request" => presence()?.request_control().await?,
        "cancel_request" => presence()?.cancel_request().await?,
        "select_display" => session.select_display(display).await?,
        "voice_call" => {
            voice()?.call().await?;
        }
        "voice_mute" => {
            let voice = voice()?;
            voice
                .set_muted(
                    voice.state().id,
                    value["muted"].as_bool().context("muted required")?,
                )
                .await?;
        }
        "voice_hang_up" => {
            let voice = voice()?;
            voice.hang_up(voice.state().id).await?;
        }
        "give_back" => presence()?.give_back().await?,
        "lock" => presence()?.set_locked(true).await?,
        "unlock" => presence()?.set_locked(false).await?,
        "answer" => {
            presence()?
                .answer(
                    integer("participant_id")?.try_into()?,
                    value["accept"].as_bool().context("accept required")?,
                )
                .await?
        }
        "disconnect" => {
            presence()?
                .disconnect(integer("participant_id")?.try_into()?)
                .await?
        }
        "pointer" => presence()?.move_pointer(point()?)?,
        "hide" => presence()?.hide_pointer().await?,
        "signal" => presence()?.signal(point()?).await?,
        "clipboard" => {
            session
                .set_clipboard_enabled(value["enabled"].as_bool().context("enabled required")?)
                .await?
        }
        "lock_screen" => session.power(kd_sdk::PowerAction::Lock).await?,
        "annotation_start" => {
            let point = point()?;
            annotation()?
                .start(
                    display,
                    AnnotationStyle {
                        tool: AnnotationTool::Pen,
                        rgba: value["rgba"]
                            .as_u64()
                            .context("rgba required")?
                            .try_into()?,
                        width_px: 5.0,
                        fade_after_ms: value["fade_after_ms"]
                            .as_u64()
                            .unwrap_or_default()
                            .try_into()?,
                    },
                    AnnotationPoint {
                        x: point.x,
                        y: point.y,
                    },
                )
                .await?;
        }
        "annotation_points" => {
            let points: Vec<AnnotationPoint> = serde_json::from_value(value["points"].clone())?;
            annotation()?.points(points).await?;
        }
        "annotation_end" => annotation()?.end().await?,
        "annotation_clear_mine" => session.features().clear_my_annotations().await?,
        "annotation_clear_all" => session.features().clear_annotations().await?,
        "chat" => {
            session
                .send_chat(value["text"].as_str().context("text required")?)
                .await?
        }
        other => bail!("unknown collaboration operation {other}"),
    }
    Ok(())
}
