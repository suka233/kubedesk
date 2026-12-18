use super::{
    process::{self, Child, Token},
    wide,
};
use std::{
    io,
    mem::size_of,
    os::windows::io::AsRawHandle,
    path::Path,
    ptr,
    sync::atomic::{AtomicU64, Ordering},
    time::Duration,
};
use tokio::net::windows::named_pipe::{
    ClientOptions, NamedPipeClient, NamedPipeServer, ServerOptions,
};
use windows_sys::Win32::{
    Foundation::LocalFree,
    Security::{
        Authorization::{ConvertStringSecurityDescriptorToSecurityDescriptorW, SDDL_REVISION_1},
        SECURITY_ATTRIBUTES,
    },
    Storage::FileSystem::SECURITY_IDENTIFICATION,
    System::Pipes::{GetNamedPipeClientProcessId, GetNamedPipeServerProcessId},
};

static NEXT_PIPE: AtomicU64 = AtomicU64::new(1);

pub struct Connection {
    pub pipe: NamedPipeServer,
    pub(super) input: Option<NamedPipeServer>,
    pub child: Child,
    pub session: u32,
    pub epoch: u64,
}

pub async fn launch(tray: bool, session: u32, epoch: u64) -> io::Result<Connection> {
    launch_kind(
        if tray {
            process::ChildKind::Tray
        } else {
            process::ChildKind::Desktop
        },
        session,
        epoch,
    )
    .await
}

pub async fn launch_user(session: u32, epoch: u64) -> io::Result<Connection> {
    launch_kind(process::ChildKind::UserWorker, session, epoch).await
}

pub(super) async fn launch_desktop(
    session: u32,
    epoch: u64,
    data_dir: Option<&Path>,
) -> io::Result<Connection> {
    launch_pipes(
        process::ChildKind::Desktop,
        session,
        epoch,
        Token::current()?,
        true,
        data_dir,
    )
    .await
}

pub(super) async fn launch_test(
    session: u32,
    pattern: Option<(u32, u32)>,
) -> io::Result<Connection> {
    let kind = pattern.map_or(
        process::ChildKind::Desktop,
        process::ChildKind::PatternDesktop,
    );
    launch_pipes(kind, session, 0, Token::current()?, true, None).await
}

async fn launch_kind(kind: process::ChildKind, session: u32, epoch: u64) -> io::Result<Connection> {
    let tray = matches!(kind, process::ChildKind::Tray);
    let user = !matches!(kind, process::ChildKind::Desktop);
    let token = if user {
        match Token::user(session) {
            Ok(token) => token,
            Err(_) if tray && !Token::current()?.is_system()? => Token::current()?,
            Err(error) => return Err(error),
        }
    } else {
        Token::current()?
    };
    launch_as(kind, session, epoch, token).await
}

pub(super) async fn launch_as(
    kind: process::ChildKind,
    session: u32,
    epoch: u64,
    token: Token,
) -> io::Result<Connection> {
    launch_pipes(kind, session, epoch, token, false, None).await
}

async fn launch_pipes(
    kind: process::ChildKind,
    session: u32,
    epoch: u64,
    token: Token,
    split_input: bool,
    data_dir: Option<&Path>,
) -> io::Result<Connection> {
    let sid = token.sid()?;
    let name = format!(
        r"\\.\pipe\{}.{}-{}-{}",
        kd_core::build_config().application_id,
        match kind {
            process::ChildKind::Tray => "ui",
            process::ChildKind::Desktop | process::ChildKind::PatternDesktop(_) => "desktop",
            process::ChildKind::UserWorker => "user",
        },
        std::process::id(),
        NEXT_PIPE.fetch_add(1, Ordering::Relaxed)
    );
    let pipe = server(&name, &sid)?;
    let input_name = split_input.then(|| format!("{name}.input"));
    let input = input_name
        .as_deref()
        .map(|name| server(name, &sid))
        .transpose()?;
    if matches!(kind, process::ChildKind::UserWorker) && token.is_system()? {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "user worker cannot use a system token",
        ));
    }
    let child = process::spawn(
        &process::executable()?,
        kind,
        &name,
        session,
        &token,
        input_name.as_deref(),
        data_dir,
    )?;
    let accepted = tokio::time::timeout(Duration::from_secs(10), async {
        accept(&pipe, child.pid).await?;
        if let Some(input) = &input {
            accept(input, child.pid).await?;
        }
        Ok::<(), io::Error>(())
    })
    .await
    .map_err(|_| io::Error::new(io::ErrorKind::TimedOut, "helper pipe connection timed out"))
    .and_then(|result| result);
    if let Err(error) = accepted {
        if split_input {
            drop(input);
            drop(pipe);
            super::broker::finish_child(session, child);
        }
        return Err(error);
    }
    Ok(Connection {
        pipe,
        input,
        child,
        session,
        epoch,
    })
}

fn server(name: &str, sid: &str) -> io::Result<NamedPipeServer> {
    let sddl = wide(&format!("D:P(A;;GA;;;SY)(A;;GRGW;;;{sid})"));
    let mut descriptor = ptr::null_mut();
    // SAFETY: fixed SDDL syntax with a SID returned by Windows; descriptor is freed below.
    process::check(unsafe {
        ConvertStringSecurityDescriptorToSecurityDescriptorW(
            sddl.as_ptr(),
            SDDL_REVISION_1,
            &mut descriptor,
            ptr::null_mut(),
        )
    })?;
    let mut attributes = SECURITY_ATTRIBUTES {
        nLength: size_of::<SECURITY_ATTRIBUTES>() as u32,
        lpSecurityDescriptor: descriptor,
        bInheritHandle: 0,
    };
    // SAFETY: attributes and its descriptor remain valid through CreateNamedPipe.
    let server = unsafe {
        ServerOptions::new()
            .first_pipe_instance(true)
            .reject_remote_clients(true)
            .max_instances(1)
            .in_buffer_size(65_536)
            .out_buffer_size(65_536)
            .create_with_security_attributes_raw(
                name,
                (&mut attributes as *mut SECURITY_ATTRIBUTES).cast(),
            )
    };
    // SAFETY: CreateNamedPipe copied the descriptor; no pointers are retained.
    unsafe {
        LocalFree(descriptor);
    }
    server
}

async fn accept(pipe: &NamedPipeServer, expected: u32) -> io::Result<()> {
    pipe.connect().await?;
    // A matching DACL is necessary. Each client must be the launched process.
    let mut pid = 0;
    // SAFETY: live, connected pipe handle and a writable PID.
    process::check(unsafe { GetNamedPipeClientProcessId(pipe.as_raw_handle(), &mut pid) })?;
    if pid != expected {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "unexpected pipe client process",
        ));
    }
    Ok(())
}

pub async fn connect(name: &str, parent: u32) -> io::Result<NamedPipeClient> {
    if !process::argument_is_local_pipe(name.as_ref()) || parent == 0 {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "invalid local parent pipe",
        ));
    }
    let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
    let pipe = loop {
        match ClientOptions::new()
            .security_qos_flags(SECURITY_IDENTIFICATION)
            .open(name)
        {
            Ok(pipe) => break pipe,
            Err(error)
                if matches!(error.raw_os_error(), Some(2 | 231))
                    && tokio::time::Instant::now() < deadline =>
            {
                tokio::time::sleep(Duration::from_millis(25)).await
            }
            Err(error) => return Err(error),
        }
    };
    let mut pid = 0;
    // SAFETY: connected client handle and a writable PID.
    process::check(unsafe { GetNamedPipeServerProcessId(pipe.as_raw_handle(), &mut pid) })?;
    if pid != parent {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "unexpected pipe server process",
        ));
    }
    Ok(pipe)
}
