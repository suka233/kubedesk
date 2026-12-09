//! Tracks the foreground login independently of the network host.

use anyhow::{Context, Result};
use futures::StreamExt;
#[cfg(feature = "linux-service-test")]
use std::path::PathBuf;
use std::{collections::HashMap, path::Path, time::Duration};
use tokio::{sync::watch, time};
use zbus::zvariant::{OwnedObjectPath, OwnedValue};
use zbus::{Connection, MatchRule, MessageStream, fdo::PropertiesProxy, message::Type};

use super::desktop::{Account, Desktop};

const LOGIN: &str = "org.freedesktop.login1";
const SEAT: &str = "org.freedesktop.login1.Seat";
const SESSION: &str = "org.freedesktop.login1.Session";
const SEAT_PATH: &str = "/org/freedesktop/login1/seat/seat0";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(super) enum Kind {
    X11,
    Wayland,
    Tty,
    Other,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum Class {
    User,
    Greeter,
    LockScreen,
    Other,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub(super) struct Login {
    pub id: String,
    pub uid: u32,
    pub name: String,
    pub kind: Kind,
    pub display: String,
    pub scope: String,
    pub leader: u32,
    class: Class,
    locked: bool,
    local_active: bool,
}

fn take<T>(properties: &mut HashMap<String, OwnedValue>, name: &str) -> Result<T>
where
    T: TryFrom<OwnedValue>,
    T::Error: std::error::Error + Send + Sync + 'static,
{
    T::try_from(
        properties
            .remove(name)
            .with_context(|| format!("missing {name}"))?,
    )
    .with_context(|| format!("invalid {name}"))
}

impl Login {
    fn parse(id: String, mut properties: HashMap<String, OwnedValue>) -> Result<Self> {
        let (uid, _): (u32, OwnedObjectPath) = take(&mut properties, "User")?;
        let kind = match take::<String>(&mut properties, "Type")?.as_str() {
            "x11" => Kind::X11,
            "wayland" => Kind::Wayland,
            "tty" => Kind::Tty,
            _ => Kind::Other,
        };
        let class = match take::<String>(&mut properties, "Class")?.as_str() {
            "user" | "user-early" | "user-light" | "user-early-light" => Class::User,
            "greeter" => Class::Greeter,
            "lock-screen" => Class::LockScreen,
            _ => Class::Other,
        };
        Ok(Self {
            id,
            uid,
            name: take(&mut properties, "Name")?,
            kind,
            display: take(&mut properties, "Display")?,
            scope: take(&mut properties, "Scope")?,
            leader: take(&mut properties, "Leader")?,
            class,
            locked: take(&mut properties, "LockedHint").unwrap_or(true),
            local_active: !take::<bool>(&mut properties, "Remote")?
                && take::<String>(&mut properties, "State")? == "active",
        })
    }

    pub fn interactive(&self) -> bool {
        self.local_active && self.user_session() && !self.locked
    }

    pub fn user_session(&self) -> bool {
        self.class == Class::User
    }

    pub fn system_screen(&self) -> bool {
        matches!(self.class, Class::Greeter | Class::LockScreen)
    }

    fn support(&self) -> Result<(), &'static str> {
        if !self.local_active {
            return Err("No active local session on seat0");
        }
        match (self.kind, self.class) {
            (Kind::X11, Class::User | Class::Greeter | Class::LockScreen)
            | (Kind::Wayland, Class::User) => Ok(()),
            (Kind::Wayland, Class::Greeter | Class::LockScreen) => {
                Err("The Wayland sign-in or lock screen is unavailable for remote control")
            }
            _ => Err("The active session has no supported graphical desktop"),
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub(super) struct Seat {
    pub generation: u64,
    pub login: Option<Login>,
    pub account: Option<Account>,
    pub desktop: Result<Desktop, &'static str>,
    vacant: bool,
}

impl Seat {
    pub fn unavailable(reason: &'static str) -> Self {
        Self {
            generation: 0,
            login: None,
            account: None,
            desktop: Err(reason),
            vacant: false,
        }
    }

    fn resolve(login: Option<Login>) -> Self {
        let Some(login) = login else {
            return Self {
                vacant: true,
                ..Self::unavailable("No active local session on seat0")
            };
        };
        if !login.local_active {
            return Self::unavailable("No active local session on seat0");
        }
        // A graphical helper and an administrative panel both use NSS credentials.
        let account = Account::lookup(login.uid, &login.name)
            .inspect_err(|error| {
                tracing::debug!(%error, uid = login.uid, "could not resolve seat user");
            })
            .ok();
        let desktop = login.support().and_then(|()| {
            let Some(account) = &account else {
                return Err("The active session account is unavailable");
            };
            Desktop::resolve(&login, account.clone(), Path::new("/proc"))
        });
        Self {
            generation: 0,
            login: Some(login),
            account,
            desktop,
            vacant: false,
        }
    }

    pub fn interactive(&self) -> bool {
        self.desktop.is_ok() && self.login.as_ref().is_some_and(Login::interactive)
    }

    pub fn needs_drm(&self) -> bool {
        self.vacant
            || self.login.as_ref().is_some_and(|login| match login.kind {
                Kind::Tty => true,
                Kind::Wayland => {
                    login.system_screen()
                        || login.user_session() && (login.locked || self.desktop.is_err())
                }
                _ => false,
            })
    }

    fn publish(mut self, state: &watch::Sender<Self>) {
        state.send_if_modified(|current| {
            self.generation = current.generation;
            if *current == self {
                return false;
            }
            self.generation = self.generation.wrapping_add(1);
            *current = self;
            true
        });
    }
}

async fn properties(
    connection: &Connection,
    path: OwnedObjectPath,
) -> zbus::Result<PropertiesProxy<'static>> {
    PropertiesProxy::builder(connection)
        .destination(LOGIN)?
        .path(path)?
        .build()
        .await
}

async fn active_session(connection: &Connection) -> Result<(Option<Login>, OwnedObjectPath)> {
    let seat = properties(connection, SEAT_PATH.try_into()?).await?;
    let value = seat.get(SEAT.try_into()?, "ActiveSession").await?;
    let (id, path) = <(String, OwnedObjectPath)>::try_from(value)?;
    if id.is_empty() {
        return Ok((None, path));
    }
    let properties = properties(connection, path.clone())
        .await?
        .get_all(SESSION.try_into()?)
        .await?;
    Ok((Some(Login::parse(id, properties)?), path))
}

async fn watch_logind(state: &watch::Sender<Seat>) -> Result<()> {
    let connection = Connection::system().await?;
    let rule = MatchRule::builder()
        .msg_type(Type::Signal)
        .sender(LOGIN)?
        .path_namespace("/org/freedesktop/login1")?
        .build();
    let mut signals = MessageStream::for_match_rule(rule, &connection, Some(32)).await?;
    let mut interval = time::interval(Duration::from_secs(1));
    interval.set_missed_tick_behavior(time::MissedTickBehavior::Skip);
    let mut locked_path = None;
    loop {
        let (mut login, path) =
            time::timeout(Duration::from_secs(2), active_session(&connection)).await??;
        if locked_path.as_ref().is_some_and(|locked| *locked != path)
            || login.as_ref().is_some_and(|login| login.locked)
        {
            locked_path = None;
        }
        if let Some(login) = &mut login
            && locked_path.as_ref() == Some(&path)
        {
            // A Lock signal can precede the desktop's LockedHint update.
            login.locked = true;
        }
        tokio::task::spawn_blocking(move || Seat::resolve(login))
            .await?
            .publish(state);

        tokio::select! {
            _ = state.closed() => return Ok(()),
            _ = interval.tick() => {}
            signal = signals.next() => {
                let signal = signal.context("logind signal stream closed")??;
                let header = signal.header();
                let member = header.member().map(|member| member.as_str());
                if header.interface().is_some_and(|interface| interface.as_str() == SESSION)
                    && header.path().is_some_and(|p| p.as_str() == path.as_str())
                {
                    match member {
                        Some("Lock") => locked_path = Some(path),
                        Some("Unlock") => locked_path = None,
                        _ => {}
                    }
                }
            }
        }
    }
}

pub(super) async fn watch(state: watch::Sender<Seat>) {
    #[cfg(feature = "linux-service-test")]
    if let Some(path) = std::env::var_os("KD_TEST_SEAT_FILE") {
        watch_fixture(&state, PathBuf::from(path)).await;
        return;
    }
    loop {
        let result = watch_logind(&state).await;
        if let Err(error) = result {
            tracing::debug!(%error, "logind session unavailable");
            Seat::unavailable("Linux login manager is unavailable").publish(&state);
        }
        tokio::select! {
            _ = state.closed() => break,
            _ = time::sleep(Duration::from_secs(1)) => {}
        }
    }
}

#[cfg(feature = "linux-service-test")]
async fn watch_fixture(state: &watch::Sender<Seat>, path: PathBuf) {
    use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
    #[derive(serde::Deserialize)]
    struct Fixture {
        id: String,
        uid: u32,
        name: String,
        display: String,
        #[serde(default)]
        authority: Option<PathBuf>,
        #[serde(default)]
        locked: bool,
        #[serde(default)]
        greeter: bool,
        #[serde(default)]
        wayland: bool,
    }
    let read = || -> Result<Option<Fixture>> {
        let file = std::fs::OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW)
            .open(&path)?;
        let metadata = file.metadata()?;
        anyhow::ensure!(
            metadata.is_file() && metadata.uid() == 0 && metadata.mode() & 0o022 == 0,
            "the seat fixture must be owned by root"
        );
        Ok(serde_json::from_reader(file)?)
    };
    loop {
        let seat = match read() {
            Ok(Some(value)) => {
                let kind = if value.wayland {
                    Kind::Wayland
                } else {
                    Kind::X11
                };
                let login = Login {
                    id: value.id,
                    uid: value.uid,
                    name: value.name,
                    kind,
                    display: value.display,
                    scope: String::new(),
                    leader: 0,
                    class: if value.greeter {
                        Class::Greeter
                    } else {
                        Class::User
                    },
                    locked: value.locked,
                    local_active: true,
                };
                let account = Account::lookup(login.uid, &login.name).ok();
                let desktop = login.support().and_then(|()| {
                    let account = account.as_ref().ok_or("Fixture user unavailable")?;
                    Desktop::fixture(account.clone(), &login, value.authority)
                });
                Seat {
                    generation: 0,
                    login: Some(login),
                    account,
                    desktop,
                    vacant: false,
                }
            }
            Ok(None) => Seat::resolve(None),
            Err(error) => {
                tracing::debug!(%error, "invalid seat fixture");
                Seat::unavailable("The test seat is unavailable")
            }
        };
        seat.publish(state);
        tokio::select! {
            _ = state.closed() => break,
            _ = time::sleep(Duration::from_millis(100)) => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use zbus::zvariant::{ObjectPath, Value};

    fn props(kind: &str, class: &str, remote: bool, state: &str) -> HashMap<String, OwnedValue> {
        let user = ObjectPath::try_from("/org/freedesktop/login1/user/_1001").unwrap();
        HashMap::from([
            ("Type".into(), Value::from(kind).try_into().unwrap()),
            ("Class".into(), Value::from(class).try_into().unwrap()),
            ("Display".into(), Value::from(":42").try_into().unwrap()),
            ("Name".into(), Value::from("example").try_into().unwrap()),
            (
                "Scope".into(),
                Value::from("session-c1.scope").try_into().unwrap(),
            ),
            ("Leader".into(), 42u32.into()),
            (
                "User".into(),
                Value::from((1001u32, user)).try_into().unwrap(),
            ),
            ("LockedHint".into(), false.into()),
            ("Remote".into(), remote.into()),
            ("State".into(), Value::from(state).try_into().unwrap()),
        ])
    }

    #[test]
    fn classifies_active_sessions_and_refuses_remote_or_inactive_ones() {
        for (kind, class, remote, state, desktop, prompt) in [
            ("x11", "user", false, "active", true, true),
            ("x11", "greeter", false, "active", true, false),
            ("x11", "lock-screen", false, "active", true, false),
            ("wayland", "user", false, "active", true, true),
            ("wayland", "greeter", false, "active", false, false),
            ("tty", "user", false, "active", false, true),
            ("unspecified", "user", false, "active", false, true),
            ("x11", "user", true, "active", false, false),
            ("x11", "user", false, "closing", false, false),
        ] {
            let login = Login::parse("c1".into(), props(kind, class, remote, state)).unwrap();
            assert_eq!(login.uid, 1001);
            assert_eq!(login.display, ":42");
            assert_eq!(login.support().is_ok(), desktop);
            assert_eq!(login.interactive(), prompt);
        }
    }

    #[test]
    fn missing_lock_hint_is_not_permission_to_prompt() {
        let mut values = props("x11", "user", false, "active");
        values.remove("LockedHint");
        let login = Login::parse("c1".into(), values).unwrap();
        assert!(login.support().is_ok());
        assert!(!login.interactive());
    }

    #[test]
    fn drm_selection_requires_a_known_local_console_and_keeps_x11() {
        assert!(!Seat::unavailable("logind is unavailable").needs_drm());
        assert!(Seat::resolve(None).needs_drm());
        for (kind, class, remote, locked, expected) in [
            ("wayland", "greeter", false, false, true),
            ("wayland", "lock-screen", false, true, true),
            ("wayland", "user", false, true, true),
            ("wayland", "user", true, true, false),
            ("tty", "user", false, false, true),
            ("x11", "user", false, true, false),
            ("x11", "greeter", false, false, false),
        ] {
            let mut values = props(kind, class, remote, "active");
            values.insert("LockedHint".into(), locked.into());
            let login = Login::parse("c1".into(), values).unwrap();
            assert_eq!(
                Seat::resolve(Some(login)).needs_drm(),
                expected,
                "{kind} {class}"
            );
        }
    }

    #[test]
    fn resolves_credentials_from_the_active_session_scope() {
        let proc = tempfile::tempdir().unwrap();
        for (pid, scope, cookie) in [
            (
                "42",
                "user-1001.slice/session-c2.scope",
                "/example/other-cookie",
            ),
            (
                "43",
                "user-1001.slice/session-c1.scope",
                "/example/session-cookie",
            ),
        ] {
            let process = proc.path().join(pid);
            std::fs::create_dir(&process).unwrap();
            std::fs::write(process.join("cgroup"), format!("0::/user.slice/{scope}")).unwrap();
            std::fs::write(
                process.join("environ"),
                format!("DISPLAY=:42\0XAUTHORITY={cookie}\0"),
            )
            .unwrap();
        }
        let login = Login::parse("c1".into(), props("x11", "user", false, "active")).unwrap();
        let user = nix::unistd::User::from_uid(nix::unistd::getuid())
            .unwrap()
            .unwrap();
        let account = Account::lookup(user.uid.as_raw(), &user.name).unwrap();
        let desktop = Desktop::resolve(&login, account, proc.path()).unwrap();
        let command = desktop.command(Path::new("/example/helper"), None);
        assert_eq!(
            command
                .get_envs()
                .find(|(name, _)| *name == "XAUTHORITY")
                .and_then(|(_, value)| value),
            Some(std::ffi::OsStr::new("/example/session-cookie")),
        );
    }
}
