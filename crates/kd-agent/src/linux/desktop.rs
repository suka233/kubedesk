//! Resolves display credentials and starts processes under the login account.

use anyhow::{Context, Result, ensure};
use nix::unistd::{Group, Uid, User, getgrouplist};
use std::{
    ffi::{CString, OsStr, OsString},
    fs, io,
    os::unix::{
        ffi::OsStrExt,
        fs::{FileTypeExt, MetadataExt},
        process::CommandExt,
    },
    path::{Path, PathBuf},
    process::Command,
};

use super::session::{Kind, Login};

const ADMIN_GROUPS: [&str; 3] = ["sudo", "admin", "wheel"];

#[derive(Clone, Debug, Eq, PartialEq)]
pub(super) struct Account {
    pub uid: u32,
    gid: u32,
    groups: Vec<u32>,
    name: String,
    home: PathBuf,
    pub administrator: bool,
}

fn is_administrator(uid: u32, groups: &[u32], administrative_groups: &[u32]) -> bool {
    uid == 0
        || groups
            .iter()
            .any(|group| administrative_groups.contains(group))
}

impl Account {
    pub fn lookup(uid: u32, login_name: &str) -> Result<Self> {
        let user = User::from_uid(Uid::from_raw(uid))?.context("login account missing")?;
        ensure!(
            user.name == login_name,
            "logind and NSS account names differ"
        );
        let mut groups: Vec<_> = getgrouplist(&CString::new(user.name.as_str())?, user.gid)?
            .into_iter()
            .map(|gid| gid.as_raw())
            .collect();
        groups.sort_unstable();
        groups.dedup();
        let admins: Vec<_> = ADMIN_GROUPS
            .iter()
            .filter_map(|name| Group::from_name(name).ok().flatten())
            .map(|group| group.gid.as_raw())
            .collect();
        Ok(Self {
            uid,
            gid: user.gid.as_raw(),
            administrator: is_administrator(uid, &groups, &admins),
            groups,
            name: user.name,
            home: user.dir,
        })
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
enum Display {
    X11 {
        name: String,
        authority: Option<PathBuf>,
    },
    Wayland {
        name: OsString,
        xwayland: Option<Xwayland>,
    },
    Drm,
}

#[derive(Clone, Debug, Eq, PartialEq)]
struct Xwayland {
    name: String,
    authority: Option<PathBuf>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub(super) struct Desktop {
    account: Account,
    display: Display,
    /// The session's `LANG`, so dialogs shown on the desktop use its language.
    language: Option<OsString>,
}

fn x11_number(display: &str) -> Option<&str> {
    let display = display
        .strip_prefix("unix")
        .unwrap_or(display)
        .strip_prefix(':')?;
    let (number, screen) = display.split_once('.').unwrap_or((display, "0"));
    let digits = |part: &str| !part.is_empty() && part.bytes().all(|byte| byte.is_ascii_digit());
    (digits(number) && digits(screen)).then_some(number)
}

fn environment_value<'a>(data: &'a [u8], key: &[u8]) -> Option<&'a OsStr> {
    data.split(|byte| *byte == 0)
        .filter_map(|entry| entry.strip_prefix(key)?.strip_prefix(b"="))
        .find(|value| !value.is_empty())
        .map(OsStr::from_bytes)
}

fn systemd_paths(data: &str) -> impl Iterator<Item = &str> {
    data.lines().filter_map(|line| {
        let (_, membership) = line.split_once(':')?;
        let (controller, path) = membership.split_once(':')?;
        matches!(controller, "" | "name=systemd").then_some(path)
    })
}

fn in_scope(data: &str, scope: &str) -> bool {
    systemd_paths(data).any(|path| {
        path == scope
            || path
                .strip_prefix(scope)
                .is_some_and(|tail| tail.starts_with('/'))
    })
}

fn xorg_authority(args: &[u8], display: &str, scoped: bool) -> Option<PathBuf> {
    let mut args = args.split(|byte| *byte == 0);
    if Path::new(OsStr::from_bytes(args.next()?)).file_name()? != "Xorg" {
        return None;
    }
    let mut authority = None;
    let mut explicit_display = None;
    while let Some(arg) = args.next() {
        if arg == b"-auth" {
            authority = args.next().filter(|value| !value.is_empty());
        } else if let Some(number) = std::str::from_utf8(arg).ok().and_then(x11_number) {
            explicit_display = Some(number);
        }
    }
    if explicit_display.map_or(scoped, |number| Some(number) == x11_number(display)) {
        authority.map(|path| PathBuf::from(OsStr::from_bytes(path)))
    } else {
        None
    }
}

fn processes(proc: &Path, leader: u32) -> Vec<PathBuf> {
    let mut pids: Vec<u32> = fs::read_dir(proc)
        .into_iter()
        .flatten()
        .filter_map(|entry| entry.ok()?.file_name().to_str()?.parse().ok())
        .collect();
    pids.sort_unstable_by_key(|pid| (*pid != leader, *pid));
    pids.into_iter()
        .map(|pid| proc.join(pid.to_string()))
        .collect()
}

fn absolute_from_process(path: &OsStr, process: &Path) -> Option<PathBuf> {
    let path = Path::new(path);
    if path.is_absolute() {
        Some(path.to_owned())
    } else {
        Some(fs::read_link(process.join("cwd")).ok()?.join(path))
    }
}

fn process_uid(process: &Path) -> Option<u32> {
    let status = fs::read_to_string(process.join("status")).ok()?;
    status.lines().find_map(|line| {
        line.strip_prefix("Uid:")?
            .split_whitespace()
            .next()?
            .parse()
            .ok()
    })
}

fn authority_readable(path: &Path, account: &Account) -> bool {
    fs::metadata(path).is_ok_and(|metadata| {
        let read = if metadata.uid() == account.uid {
            0o400
        } else if account.groups.contains(&metadata.gid()) {
            0o040
        } else {
            0o004
        };
        metadata.is_file() && metadata.mode() & read != 0
    })
}

fn xwayland(
    name: &OsStr,
    login: &Login,
    account: &Account,
    processes: &[PathBuf],
) -> Option<Xwayland> {
    let mut without_authority = None;
    for process in processes {
        if process_uid(process) != Some(login.uid) {
            continue;
        }
        let Ok(environment) = fs::read(process.join("environ")) else {
            continue;
        };
        if environment_value(&environment, b"WAYLAND_DISPLAY") != Some(name)
            || environment_value(&environment, b"XDG_SESSION_ID")
                .is_some_and(|id| id != login.id.as_str())
        {
            continue;
        }
        let Some(display) = environment_value(&environment, b"DISPLAY")
            .and_then(OsStr::to_str)
            .filter(|display| x11_number(display).is_some())
        else {
            continue;
        };
        if let Some(path) = environment_value(&environment, b"XAUTHORITY") {
            if let Some(authority) = absolute_from_process(path, process)
                .filter(|path| authority_readable(path, account))
            {
                return Some(Xwayland {
                    name: display.to_owned(),
                    authority: Some(authority),
                });
            }
            continue;
        }
        without_authority.get_or_insert_with(|| Xwayland {
            name: display.to_owned(),
            authority: None,
        });
    }
    without_authority
}

fn find_display(
    login: &Login,
    account: &Account,
    proc: &Path,
) -> Result<(Display, bool), &'static str> {
    let processes = processes(proc, login.leader);
    let wayland = |name: &OsStr| {
        (
            Display::Wayland {
                name: name.to_owned(),
                xwayland: xwayland(name, login, account, &processes),
            },
            false,
        )
    };
    let scope = format!("/user.slice/user-{}.slice/{}", login.uid, login.scope);
    let scoped: Vec<_> = processes
        .iter()
        .filter(|path| {
            !login.scope.is_empty()
                && fs::read_to_string(path.join("cgroup")).is_ok_and(|data| in_scope(&data, &scope))
        })
        .collect();
    let mut x11 = x11_number(&login.display).map(|_| login.display.clone());
    for process in &scoped {
        let Ok(environment) = fs::read(process.join("environ")) else {
            continue;
        };
        if login.kind == Kind::Wayland {
            if let Some(name) = environment_value(&environment, b"WAYLAND_DISPLAY") {
                return Ok(wayland(name));
            }
            continue;
        }
        let Some(display) = environment_value(&environment, b"DISPLAY").and_then(OsStr::to_str)
        else {
            continue;
        };
        if x11_number(display).is_none() {
            continue;
        }
        let expected = x11.get_or_insert_with(|| display.to_owned());
        if x11_number(expected) == x11_number(display)
            && let Some(authority) = environment_value(&environment, b"XAUTHORITY")
                .and_then(|path| absolute_from_process(path, process))
            && (!login.system_screen() || authority_readable(&authority, account))
        {
            return Ok((
                Display::X11 {
                    name: expected.clone(),
                    authority: Some(authority),
                },
                false,
            ));
        }
    }
    if login.kind == Kind::Wayland {
        // Desktop components started by the user manager leave the session
        // scope, and GNOME does not give them XDG_SESSION_ID. Accept a value
        // that names another login only when it names this one, and only for a
        // socket that exists in the user's runtime directory.
        return processes
            .iter()
            .find_map(|process| {
                if process_uid(process)? != login.uid {
                    return None;
                }
                let environment = fs::read(process.join("environ")).ok()?;
                if environment_value(&environment, b"XDG_SESSION_ID")
                    .is_some_and(|id| id != login.id.as_str())
                {
                    return None;
                }
                let display = environment_value(&environment, b"WAYLAND_DISPLAY")?;
                let socket = Path::new("/run/user")
                    .join(login.uid.to_string())
                    .join(display);
                fs::metadata(&socket)
                    .is_ok_and(|metadata| metadata.file_type().is_socket())
                    .then(|| wayland(display))
            })
            .ok_or("The active session's Wayland display is unavailable");
    }
    let name = x11.ok_or("The active session's X11 display is unavailable")?;
    let credential = processes.iter().find_map(|path| {
        let args = fs::read(path.join("cmdline")).ok()?;
        let value = xorg_authority(&args, &name, scoped.contains(&path))?;
        let uid = process_uid(path)?;
        let binary = fs::metadata(path.join("exe")).ok()?;
        if (uid != 0 && uid != login.uid)
            || binary.uid() != 0
            || binary.mode() & 0o022 != 0
            || fs::read_link(path.join("exe")).ok()?.file_name()? != "Xorg"
        {
            return None;
        }
        Some((absolute_from_process(value.as_os_str(), path)?, uid))
    });
    // When a display manager restricts the cookie to root, the X11 sign-in
    // helper needs the same access as the root-owned Xorg server.
    let root_helper = login.system_screen()
        && credential.as_ref().is_some_and(|(path, uid)| {
            *uid == 0
                && !authority_readable(path, account)
                && fs::symlink_metadata(path).is_ok_and(|metadata| {
                    metadata.is_file() && metadata.uid() == 0 && metadata.mode() & 0o022 == 0
                })
        });
    let authority = credential.map(|(path, _)| path);
    Ok((Display::X11 { name, authority }, root_helper))
}

/// The `LANG` of the login's own processes, or the system default.
fn session_language(login: &Login, proc: &Path) -> Option<OsString> {
    let from_session = fs::read_dir(proc).ok().and_then(|entries| {
        entries.flatten().find_map(|entry| {
            let process = entry.path();
            if process_uid(&process)? != login.uid {
                return None;
            }
            let environment = fs::read(process.join("environ")).ok()?;
            environment_value(&environment, b"LANG").map(OsStr::to_owned)
        })
    });
    from_session.or_else(|| {
        fs::read_to_string("/etc/default/locale")
            .ok()?
            .lines()
            .find_map(|line| {
                let value = line.strip_prefix("LANG=")?.trim_matches('"');
                (!value.is_empty()).then(|| OsString::from(value))
            })
    })
}

impl Desktop {
    pub fn drm() -> io::Result<Self> {
        let account = Account::lookup(0, "root").map_err(io::Error::other)?;
        Ok(Self {
            account,
            display: Display::Drm,
            language: None,
        })
    }

    pub fn is_wayland(&self) -> bool {
        matches!(self.display, Display::Wayland { .. })
    }

    pub fn has_clipboard(&self) -> bool {
        matches!(
            self.display,
            Display::X11 { .. }
                | Display::Wayland {
                    xwayland: Some(_),
                    ..
                }
        )
    }

    pub fn resolve(login: &Login, account: Account, proc: &Path) -> Result<Self, &'static str> {
        let (display, root_helper) = find_display(login, &account, proc)?;
        let account = if root_helper {
            Account::lookup(0, "root")
                .map_err(|_| "The display manager's X11 credentials are unavailable")?
        } else {
            account
        };
        let language = session_language(login, proc);
        Ok(Self {
            account,
            display,
            language,
        })
    }

    #[cfg(feature = "linux-service-test")]
    pub fn fixture(
        account: Account,
        login: &Login,
        authority: Option<PathBuf>,
        xwayland_display: Option<String>,
    ) -> Result<Self, &'static str> {
        let display = if login.kind == Kind::Wayland {
            Display::Wayland {
                name: login.display.clone().into(),
                xwayland: xwayland_display
                    .filter(|display| x11_number(display).is_some())
                    .map(|name| Xwayland { name, authority }),
            }
        } else {
            x11_number(&login.display).ok_or("Invalid fixture display")?;
            Display::X11 {
                name: login.display.clone(),
                authority,
            }
        };
        Ok(Self {
            account,
            display,
            language: None,
        })
    }

    pub fn uid(&self) -> u32 {
        self.account.uid
    }

    pub fn command(&self, executable: &Path, inherit_fds: &[i32]) -> Command {
        let mut command = Command::new(executable);
        let account = &self.account;
        let runtime = format!("/run/user/{}", account.uid);
        command
            .env_clear()
            .env("PATH", "/usr/bin:/bin")
            .env("HOME", &account.home)
            .env("USER", &account.name)
            .env("LOGNAME", &account.name)
            .env("XDG_RUNTIME_DIR", &runtime)
            .env(
                "DBUS_SESSION_BUS_ADDRESS",
                format!("unix:path={runtime}/bus"),
            )
            .current_dir("/");
        if let Some(language) = &self.language {
            command.env("LANG", language);
        }
        match &self.display {
            Display::X11 { name, authority } => {
                command.env("XDG_SESSION_TYPE", "x11").env("DISPLAY", name);
                if let Some(path) = authority {
                    command.env("XAUTHORITY", path);
                }
            }
            Display::Wayland { name, xwayland } => {
                command
                    .env("XDG_SESSION_TYPE", "wayland")
                    .env("WAYLAND_DISPLAY", name);
                if let Some(xwayland) = xwayland {
                    command.env("DISPLAY", &xwayland.name);
                    if let Some(path) = &xwayland.authority {
                        command.env("XAUTHORITY", path);
                    }
                }
            }
            Display::Drm => {}
        }

        let uid = account.uid;
        let gid = account.gid;
        let groups = account.groups.clone();
        let inherit_fds = inherit_fds.to_vec();
        let parent = std::process::id();
        // SAFETY: All data is prepared before fork. The child uses only syscall
        // wrappers and its inherited descriptor before exec.
        unsafe {
            command.pre_exec(move || {
                if libc::setgroups(groups.len(), groups.as_ptr()) != 0
                    || libc::setgid(gid) != 0
                    || libc::setuid(uid) != 0
                    || libc::prctl(libc::PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0
                    // Linux clears the death signal on credential changes.
                    || libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGKILL, 0, 0, 0) != 0
                {
                    return Err(io::Error::last_os_error());
                }
                if libc::getppid() as u32 != parent {
                    return Err(io::Error::from(io::ErrorKind::BrokenPipe));
                }
                for &fd in &inherit_fds {
                    if libc::fcntl(fd, libc::F_SETFD, 0) == -1 {
                        return Err(io::Error::last_os_error());
                    }
                }
                Ok(())
            });
        }
        command
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::ffi::OsStringExt;

    #[test]
    fn only_active_administrator_groups_grant_writes() {
        assert!(is_administrator(0, &[], &[]));
        assert!(is_administrator(1000, &[1000, 27], &[27, 118]));
        assert!(!is_administrator(1001, &[1001, 102], &[27, 118]));
    }

    #[test]
    fn parses_proc_environments_by_exact_key() {
        let env =
            b"XD_DISPLAY=:1\0DISPLAY=:42.0\0XAUTHORITY=/example/xauth\0WAYLAND_DISPLAY=wayland-2\0";
        assert_eq!(
            environment_value(env, b"DISPLAY"),
            Some(OsStr::new(":42.0"))
        );
        assert_eq!(
            environment_value(env, b"XAUTHORITY"),
            Some(OsStr::new("/example/xauth"))
        );
        assert_eq!(
            environment_value(env, b"WAYLAND_DISPLAY"),
            Some(OsStr::new("wayland-2"))
        );
        assert_eq!(environment_value(env, b"AUTHORITY"), None);
        let non_utf8 = OsString::from_vec(b"/example/\xff".to_vec());
        assert_eq!(
            environment_value(b"XAUTHORITY=/example/\xff\0", b"XAUTHORITY"),
            Some(non_utf8.as_os_str())
        );
    }

    #[test]
    fn fallback_xorg_must_match_the_display_or_session() {
        assert_eq!(
            xorg_authority(
                b"/usr/lib/xorg/Xorg\0:42\0-auth\0/example/cookie\0",
                ":42",
                false
            ),
            Some(PathBuf::from("/example/cookie"))
        );
        assert_eq!(
            xorg_authority(b"Xorg\0:43\0-auth\0/cookie\0", ":42", true),
            None
        );
        assert_eq!(
            xorg_authority(b"Xorg\0-displayfd\x003\0-auth\0/cookie\0", ":42", false),
            None
        );
        assert_eq!(
            xorg_authority(b"Xorg\0-displayfd\x003\0-auth\0/cookie\0", ":42", true),
            Some(PathBuf::from("/cookie"))
        );
        let scope = "/user.slice/user-1000.slice/session-c1.scope";
        assert!(in_scope(
            "0::/user.slice/user-1000.slice/session-c1.scope/payload",
            scope,
        ));
        assert!(!in_scope(
            "9:memory:/user.slice/user-1000.slice/session-c1.scope\n0::/user.slice/user-1000.slice/session-c10.scope",
            scope,
        ));
        assert!(!in_scope(
            "0::/user.slice/user-1001.slice/user@1001.service/session-c1.scope",
            scope,
        ));
        assert_eq!(x11_number("example.com:42"), None);
    }

    #[test]
    fn helper_command_replaces_the_root_environment() {
        let desktop = Desktop {
            account: Account {
                uid: 1001,
                gid: 1002,
                groups: vec![1002, 1003],
                name: "example".into(),
                home: "/example".into(),
                administrator: false,
            },
            display: Display::Wayland {
                name: "wayland-2".into(),
                xwayland: None,
            },
            language: Some("zh_CN.UTF-8".into()),
        };
        let command = desktop.command(Path::new("/example/agent"), &[3]);
        let environment: std::collections::HashMap<_, _> = command.get_envs().collect();
        assert_eq!(
            environment[OsStr::new("LANG")],
            Some(OsStr::new("zh_CN.UTF-8"))
        );
        assert_eq!(
            environment[OsStr::new("HOME")],
            Some(OsStr::new("/example"))
        );
        // The native portal looks up authorization in the helper user's data directory.
        for key in ["KD_DATA_DIR", "XDG_DATA_HOME"] {
            assert!(!environment.contains_key(OsStr::new(key)));
        }
        assert_eq!(environment[OsStr::new("USER")], Some(OsStr::new("example")));
        assert_eq!(
            environment[OsStr::new("XDG_RUNTIME_DIR")],
            Some(OsStr::new("/run/user/1001"))
        );
        assert_eq!(
            environment[OsStr::new("DBUS_SESSION_BUS_ADDRESS")],
            Some(OsStr::new("unix:path=/run/user/1001/bus"))
        );
        assert_eq!(
            environment[OsStr::new("WAYLAND_DISPLAY")],
            Some(OsStr::new("wayland-2"))
        );
        assert!(!environment.contains_key(OsStr::new("DISPLAY")));
        assert!(!environment.contains_key(OsStr::new("LD_PRELOAD")));
        assert_eq!(desktop.uid(), 1001);
    }
}
