//! Login-user process creation with explicit inherited handles and a kill-on-close job.
use super::{
    process::{self, Token, check},
    wide,
};
use crate::config::quote_argument;
use crate::protocol::{self, Command, Packet, Request, Response};
use kd_core::agent::{ExecOptions, ExecResult};
use std::{
    fs::File,
    io::{self, Read},
    mem::size_of,
    os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle},
    ptr,
    sync::{Arc, Mutex},
};
use windows_sys::Win32::{
    Foundation::*,
    Security::SECURITY_ATTRIBUTES,
    Storage::FileSystem::*,
    System::{Environment::*, JobObjects::*, Pipes::CreatePipe, Threading::*},
};

struct Running {
    _job: OwnedHandle,
    process: OwnedHandle,
}
struct Attributes {
    storage: Vec<usize>,
}
impl Drop for Attributes {
    fn drop(&mut self) {
        // SAFETY: the attribute list was initialized in this stable allocation.
        unsafe {
            DeleteProcThreadAttributeList(self.storage.as_mut_ptr().cast());
        }
    }
}
fn pipe() -> io::Result<(File, OwnedHandle)> {
    let mut read = ptr::null_mut();
    let mut write = ptr::null_mut();
    let security = SECURITY_ATTRIBUTES {
        nLength: size_of::<SECURITY_ATTRIBUTES>() as u32,
        lpSecurityDescriptor: ptr::null_mut(),
        bInheritHandle: 1,
    };
    // SAFETY: valid output pointers; the child inherits only the write end below.
    check(unsafe { CreatePipe(&mut read, &mut write, &security, 0) })?;
    // SAFETY: CreatePipe transferred ownership of both handles.
    let read = unsafe { File::from_raw_handle(read) };
    // SAFETY: unique newly created write handle.
    let write = unsafe { OwnedHandle::from_raw_handle(write) };
    // SAFETY: this endpoint is owned and must never be inherited by the child.
    check(unsafe { SetHandleInformation(read.as_raw_handle(), HANDLE_FLAG_INHERIT, 0) })?;
    Ok((read, write))
}
fn start(options: &ExecOptions, allow_no_user: bool) -> io::Result<(Running, File, File)> {
    let current = Token::current()?;
    current.enable_service_privileges()?;
    let session = process::active_session();
    if session.is_some_and(|target| current.session().ok() != Some(target)) {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "execution helper is outside the active console session",
        ));
    }
    let user = session.and_then(|id| Token::user(id).ok());
    if user.is_none() && !(allow_no_user && options.identity == "system") {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "no logged-in user",
        ));
    }
    let token = match options.identity.as_str() {
        "user" => {
            let token = user.ok_or_else(|| {
                io::Error::new(io::ErrorKind::PermissionDenied, "no logged-in user")
            })?;
            if token.elevated()? {
                return Err(io::Error::new(
                    io::ErrorKind::PermissionDenied,
                    "login token is elevated; request administrator with local confirmation",
                ));
            }
            token.primary(session.unwrap_or(0), false)?
        }
        "administrator" => {
            let user = user.ok_or_else(|| {
                io::Error::new(io::ErrorKind::PermissionDenied, "no logged-in user")
            })?;
            let elevated = if user.elevated()? {
                user
            } else {
                user.linked()?
            };
            if !elevated.elevated()? {
                return Err(io::Error::new(
                    io::ErrorKind::PermissionDenied,
                    "no elevated login token",
                ));
            }
            elevated.primary(session.unwrap_or(0), false)?
        }
        "system" => current.primary(session.unwrap_or(0), session.is_some())?,
        _ => {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "invalid execution identity",
            ));
        }
    };
    let (stdout, stdout_child) = pipe()?;
    let (stderr, stderr_child) = pipe()?;
    let security = SECURITY_ATTRIBUTES {
        nLength: size_of::<SECURITY_ATTRIBUTES>() as u32,
        lpSecurityDescriptor: ptr::null_mut(),
        bInheritHandle: 1,
    };
    // SAFETY: fixed local device name, inheritable handle used only as child stdin.
    let stdin = unsafe {
        CreateFileW(
            wide("NUL").as_ptr(),
            GENERIC_READ,
            FILE_SHARE_READ | FILE_SHARE_WRITE,
            &security,
            OPEN_EXISTING,
            FILE_ATTRIBUTE_NORMAL,
            ptr::null_mut(),
        )
    };
    if stdin == INVALID_HANDLE_VALUE {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: successful CreateFileW returned a unique owned handle.
    let stdin = unsafe { OwnedHandle::from_raw_handle(stdin) };
    let mut size = 0;
    // SAFETY: documented size query; no list is initialized by this call.
    unsafe {
        InitializeProcThreadAttributeList(ptr::null_mut(), 1, 0, &mut size);
    }
    let mut storage = vec![0usize; size.div_ceil(size_of::<usize>())];
    // SAFETY: allocation is aligned and sized by the preceding API query.
    check(unsafe {
        InitializeProcThreadAttributeList(storage.as_mut_ptr().cast(), 1, 0, &mut size)
    })?;
    let mut attributes = Attributes { storage };
    let handles = [
        stdin.as_raw_handle(),
        stdout_child.as_raw_handle(),
        stderr_child.as_raw_handle(),
    ];
    // SAFETY: list and handle array remain live through process creation.
    check(unsafe {
        UpdateProcThreadAttribute(
            attributes.storage.as_mut_ptr().cast(),
            0,
            PROC_THREAD_ATTRIBUTE_HANDLE_LIST as usize,
            handles.as_ptr().cast(),
            size_of_val(&handles),
            ptr::null_mut(),
            ptr::null(),
        )
    })?;
    let mut environment = ptr::null_mut();
    // SAFETY: token is a valid primary token. The environment is destroyed below.
    check(unsafe { CreateEnvironmentBlock(&mut environment, token.raw(), 0) })?;
    let mut line = wide(
        &options
            .argv
            .iter()
            .map(|a| quote_argument(a))
            .collect::<Vec<_>>()
            .join(" "),
    );
    let mut desktop = wide("winsta0\\default");
    let startup = STARTUPINFOEXW {
        StartupInfo: STARTUPINFOW {
            cb: size_of::<STARTUPINFOEXW>() as u32,
            lpDesktop: desktop.as_mut_ptr(),
            dwFlags: STARTF_USESTDHANDLES,
            hStdInput: stdin.as_raw_handle(),
            hStdOutput: stdout_child.as_raw_handle(),
            hStdError: stderr_child.as_raw_handle(),
            ..Default::default()
        },
        lpAttributeList: attributes.storage.as_mut_ptr().cast(),
    };
    let cwd = options.cwd.as_ref().map(|s| wide(s));
    let mut info = PROCESS_INFORMATION::default();
    // SAFETY: buffers and explicit handle inheritance list are live; process starts suspended.
    let result = unsafe {
        CreateProcessAsUserW(
            token.raw(),
            ptr::null(),
            line.as_mut_ptr(),
            ptr::null(),
            ptr::null(),
            1,
            CREATE_UNICODE_ENVIRONMENT
                | CREATE_NO_WINDOW
                | CREATE_SUSPENDED
                | EXTENDED_STARTUPINFO_PRESENT,
            environment,
            cwd.as_ref().map_or(ptr::null(), |v| v.as_ptr()),
            &startup.StartupInfo,
            &mut info,
        )
    };
    let error = (result == 0).then(io::Error::last_os_error);
    // SAFETY: environment was allocated by CreateEnvironmentBlock and is no longer borrowed.
    unsafe {
        DestroyEnvironmentBlock(environment);
    }
    if let Some(error) = error {
        return Err(error);
    }
    // SAFETY: successful process creation transfers these two handles.
    let process = unsafe { OwnedHandle::from_raw_handle(info.hProcess) };
    // SAFETY: unique primary thread handle returned by process creation.
    let thread = unsafe { OwnedHandle::from_raw_handle(info.hThread) };
    let grouped = (|| {
        // SAFETY: unnamed local job, owned on success.
        let job = unsafe { CreateJobObjectW(ptr::null(), ptr::null()) };
        if job.is_null() {
            return Err(io::Error::last_os_error());
        }
        // SAFETY: unique successful CreateJobObjectW result.
        let job = unsafe { OwnedHandle::from_raw_handle(job) };
        let mut limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION::default();
        limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        // SAFETY: correctly sized limits and a suspended child owned by this function.
        unsafe {
            check(SetInformationJobObject(
                job.as_raw_handle(),
                JobObjectExtendedLimitInformation,
                (&limits as *const JOBOBJECT_EXTENDED_LIMIT_INFORMATION).cast(),
                size_of_val(&limits) as u32,
            ))?;
            check(AssignProcessToJobObject(
                job.as_raw_handle(),
                process.as_raw_handle(),
            ))?;
        }
        // SAFETY: the suspended child now belongs to the kill-on-close job.
        if unsafe { ResumeThread(thread.as_raw_handle()) } == u32::MAX {
            return Err(io::Error::last_os_error());
        }
        Ok(job)
    })();
    let job = match grouped {
        Ok(job) => job,
        Err(error) => {
            // SAFETY: creation failed before handing the process to a caller.
            unsafe {
                TerminateProcess(process.as_raw_handle(), 1);
            }
            return Err(error);
        }
    };
    Ok((Running { _job: job, process }, stdout, stderr))
}
#[derive(Default)]
struct Output {
    bytes: Vec<u8>,
    truncated: bool,
}
fn drain(mut file: File, output: Arc<Mutex<Output>>) -> io::Result<()> {
    let mut buffer = [0; 8192];
    loop {
        let size = file.read(&mut buffer)?;
        if size == 0 {
            return Ok(());
        }
        let mut output = output.lock().expect("exec output poisoned");
        let keep = size.min((512 * 1024usize).saturating_sub(output.bytes.len()));
        output.bytes.extend_from_slice(&buffer[..keep]);
        output.truncated |= keep != size;
    }
}
pub async fn execute(options: ExecOptions, allow_no_user: bool) -> kd_core::Result<ExecResult> {
    options.validate()?;
    if !Token::current()?.is_system()? {
        return kd_core::agent::execute(options).await;
    }
    let Some(session) = process::active_session() else {
        return execute_in_session(options, allow_no_user).await;
    };
    // Windows forbids inheriting stdio handles across sessions. This dedicated
    // helper starts without inherited handles, then creates the user process
    // inside the same session. Its job is dropped on cancellation or disconnect.
    let mut connection = super::pipe::launch(false, session, 0).await?;
    let timeout = std::time::Duration::from_millis(options.timeout_ms + 2_000);
    let response: Packet<Response> = tokio::time::timeout(timeout, async {
        protocol::write(
            &mut connection.pipe,
            &Packet::new(Request {
                slot: 0,
                command: Command::AgentExec {
                    options,
                    allow_no_user,
                },
            }),
        )
        .await?;
        protocol::read(&mut connection.pipe).await
    })
    .await
    .map_err(|_| kd_core::Error::Connection("execution helper timed out".into()))??;
    match response.message {
        Response::Agent { status, .. } if status == kd_core::AgentStatus::Ok as i32 => {
            serde_json::from_slice(&response.blob)
                .map_err(|error| kd_core::Error::Connection(error.to_string()))
        }
        Response::Error(error) | Response::Agent { error, .. } => {
            Err(kd_core::Error::Connection(error))
        }
        _ => Err(kd_core::Error::Connection(
            "unexpected execution helper response".into(),
        )),
    }
}

pub(crate) async fn execute_in_session(
    options: ExecOptions,
    allow_no_user: bool,
) -> kd_core::Result<ExecResult> {
    options.validate()?;
    let (running, stdout, stderr) = start(&options, allow_no_user)?;
    let out = Arc::new(Mutex::new(Output::default()));
    let err = Arc::new(Mutex::new(Output::default()));
    let out_copy = out.clone();
    let err_copy = err.clone();
    let stdout = tokio::task::spawn_blocking(move || drain(stdout, out_copy));
    let stderr = tokio::task::spawn_blocking(move || drain(stderr, err_copy));
    let deadline =
        tokio::time::Instant::now() + std::time::Duration::from_millis(options.timeout_ms);
    let mut exit = 0;
    let timed_out = loop {
        // SAFETY: process remains owned. Waiting distinguishes a real exit code
        // of STILL_ACTIVE from a process that has not exited yet.
        let state = unsafe { WaitForSingleObject(running.process.as_raw_handle(), 0) };
        if state == WAIT_FAILED {
            return Err(io::Error::last_os_error().into());
        }
        if state == WAIT_OBJECT_0 {
            // SAFETY: the signaled process handle is valid and exit is writable.
            check(unsafe { GetExitCodeProcess(running.process.as_raw_handle(), &mut exit) })?;
            break false;
        }
        if tokio::time::Instant::now() >= deadline {
            break true;
        }
        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
    };
    // Closing the job also kills descendants retaining inherited pipe handles.
    drop(running);
    stdout
        .await
        .map_err(|e| kd_core::Error::Connection(e.to_string()))??;
    stderr
        .await
        .map_err(|e| kd_core::Error::Connection(e.to_string()))??;
    let out = out.lock().expect("exec output poisoned");
    let err = err.lock().expect("exec output poisoned");
    Ok(ExecResult {
        stdout: String::from_utf8_lossy(&out.bytes).into_owned(),
        stderr: String::from_utf8_lossy(&err.bytes).into_owned(),
        exit_code: (!timed_out).then_some(exit as i32),
        timed_out,
        truncated: out.truncated || err.truncated,
        identity: options.identity,
    })
}
