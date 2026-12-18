use super::wide;
use crate::config::{child_arguments, quote_argument};
use std::os::windows::io::BorrowedHandle;
use std::{
    ffi::OsStr,
    fs::{self, OpenOptions},
    io,
    mem::size_of,
    os::windows::{
        ffi::OsStrExt,
        fs::{MetadataExt, OpenOptionsExt},
        io::{AsRawHandle, FromRawHandle, OwnedHandle},
        process::CommandExt,
    },
    path::Path,
    ptr,
};
use windows_sys::Win32::{
    Foundation::*,
    Security::{Authorization::ConvertSidToStringSidW, *},
    Storage::FileSystem::{
        FILE_ATTRIBUTE_REPARSE_POINT, FILE_FLAG_BACKUP_SEMANTICS, FILE_FLAG_OPEN_REPARSE_POINT,
        READ_CONTROL, WRITE_DAC, WRITE_OWNER,
    },
    System::{
        Environment::{CreateEnvironmentBlock, DestroyEnvironmentBlock},
        JobObjects::*,
        RemoteDesktop::{
            WTSActive, WTSFreeMemory, WTSGetActiveConsoleSessionId, WTSINFOEXW,
            WTSQuerySessionInformationW, WTSQueryUserToken, WTSSessionInfoEx,
        },
        SystemServices::SE_GROUP_ENABLED,
        Threading::*,
    },
};

pub struct Token(OwnedHandle);
impl Token {
    /// Reads only the connected pipe client's identification token, without retaining impersonation.
    ///
    /// # Safety
    /// `pipe` must remain a live connected pipe with a previously read client handshake.
    pub unsafe fn pipe_client(pipe: HANDLE) -> io::Result<Self> {
        // SAFETY: the caller supplies a connected pipe after reading its handshake.
        check(unsafe { windows_sys::Win32::System::Pipes::ImpersonateNamedPipeClient(pipe) })?;
        let mut token = ptr::null_mut();
        // SAFETY: synchronous query under the service's own access rights; no await or user code runs while impersonating.
        let opened = unsafe { OpenThreadToken(GetCurrentThread(), TOKEN_QUERY, 1, &mut token) };
        let error = io::Error::last_os_error();
        // SAFETY: restore the thread immediately, including when the token query failed.
        if unsafe { RevertToSelf() } == 0 {
            std::process::abort();
        }
        if opened == 0 {
            return Err(error);
        }
        // SAFETY: OpenThreadToken returned an owned, query-only handle.
        Ok(Self(unsafe { OwnedHandle::from_raw_handle(token) }))
    }
    pub fn current() -> io::Result<Self> {
        let mut token = ptr::null_mut();
        // SAFETY: the current-process pseudo-handle is borrowed; output is owned.
        check(unsafe {
            OpenProcessToken(
                GetCurrentProcess(),
                TOKEN_QUERY | TOKEN_DUPLICATE | TOKEN_ADJUST_PRIVILEGES,
                &mut token,
            )
        })?;
        // SAFETY: OpenProcessToken transferred this handle to the caller.
        Ok(Self(unsafe { OwnedHandle::from_raw_handle(token) }))
    }
    pub(super) fn for_process(process: BorrowedHandle<'_>) -> io::Result<Self> {
        let mut token = ptr::null_mut();
        // SAFETY: the process handle is live and OpenProcessToken writes an owned handle.
        check(unsafe { OpenProcessToken(process.as_raw_handle(), TOKEN_QUERY, &mut token) })?;
        // SAFETY: ownership was transferred by OpenProcessToken.
        Ok(Self(unsafe { OwnedHandle::from_raw_handle(token) }))
    }
    pub fn user(session: u32) -> io::Result<Self> {
        let mut token = ptr::null_mut();
        // SAFETY: SYSTEM with SeTcbPrivilege queries the specified local WTS session.
        check(unsafe { WTSQueryUserToken(session, &mut token) })?;
        // SAFETY: WTSQueryUserToken returns an owned handle on success.
        Ok(Self(unsafe { OwnedHandle::from_raw_handle(token) }))
    }
    fn user_info(&self) -> io::Result<Vec<usize>> {
        let mut length = 0;
        // SAFETY: the first query obtains the required size only.
        unsafe {
            GetTokenInformation(self.raw(), TokenUser, ptr::null_mut(), 0, &mut length);
        }
        let mut data = vec![0usize; (length as usize).div_ceil(size_of::<usize>())];
        // SAFETY: usize storage provides TOKEN_USER alignment and sufficient capacity.
        check(unsafe {
            GetTokenInformation(
                self.raw(),
                TokenUser,
                data.as_mut_ptr().cast(),
                length,
                &mut length,
            )
        })?;
        Ok(data)
    }
    pub fn sid(&self) -> io::Result<String> {
        let data = self.user_info()?;
        // SAFETY: GetTokenInformation initialized an aligned TOKEN_USER record.
        let user = unsafe { &*data.as_ptr().cast::<TOKEN_USER>() };
        let mut text = ptr::null_mut();
        // SAFETY: the SID remains live in data until after conversion.
        check(unsafe { ConvertSidToStringSidW(user.User.Sid, &mut text) })?;
        let mut length = 0;
        // SAFETY: conversion returns a NUL-terminated local allocation.
        let value = unsafe {
            while *text.add(length) != 0 {
                length += 1;
            }
            let value = String::from_utf16_lossy(std::slice::from_raw_parts(text, length));
            LocalFree(text.cast());
            value
        };
        Ok(value)
    }
    pub fn is_system(&self) -> io::Result<bool> {
        let data = self.user_info()?;
        // SAFETY: TOKEN_USER and its SID are valid for the duration of this call.
        Ok(unsafe {
            IsWellKnownSid(
                (*data.as_ptr().cast::<TOKEN_USER>()).User.Sid,
                WinLocalSystemSid,
            )
        } != 0)
    }
    pub(super) fn is_interactive(&self) -> io::Result<bool> {
        self.has_well_known_group(WinInteractiveSid, true)
    }
    /// Includes the deny-only Administrators SID present in UAC-filtered tokens.
    pub(super) fn is_administrator(&self) -> io::Result<bool> {
        self.has_well_known_group(WinBuiltinAdministratorsSid, false)
    }
    fn has_well_known_group(
        &self,
        sid_type: WELL_KNOWN_SID_TYPE,
        require_enabled: bool,
    ) -> io::Result<bool> {
        let mut length = 0;
        // SAFETY: the first query obtains the required size only.
        unsafe { GetTokenInformation(self.raw(), TokenGroups, ptr::null_mut(), 0, &mut length) };
        let mut data = vec![0usize; (length as usize).div_ceil(size_of::<usize>())];
        // SAFETY: usize storage is aligned for TOKEN_GROUPS and sized by the OS query.
        check(unsafe {
            GetTokenInformation(
                self.raw(),
                TokenGroups,
                data.as_mut_ptr().cast(),
                length,
                &mut length,
            )
        })?;
        // SAFETY: TokenGroups initialized the count and its trailing SID_AND_ATTRIBUTES array.
        let groups = unsafe {
            let groups = data.as_ptr().cast::<TOKEN_GROUPS>();
            std::slice::from_raw_parts(
                ptr::addr_of!((*groups).Groups).cast::<SID_AND_ATTRIBUTES>(),
                (*groups).GroupCount as usize,
            )
        };
        Ok(groups.iter().any(|group| {
            (!require_enabled || group.Attributes & SE_GROUP_ENABLED as u32 != 0)
                // SAFETY: SIDs stay valid within the token information buffer.
                && unsafe { IsWellKnownSid(group.Sid, sid_type) != 0 }
        }))
    }
    pub(super) fn raw(&self) -> HANDLE {
        self.0.as_raw_handle()
    }
    pub(super) fn primary(&self, session: u32, move_session: bool) -> io::Result<Self> {
        let mut primary = ptr::null_mut();
        // SAFETY: the source token is valid; no token handles are inherited.
        check(unsafe {
            DuplicateTokenEx(
                self.raw(),
                TOKEN_ALL_ACCESS,
                ptr::null(),
                SecurityImpersonation,
                TokenPrimary,
                &mut primary,
            )
        })?;
        // SAFETY: the duplicated primary token is newly owned.
        let token = Self(unsafe { OwnedHandle::from_raw_handle(primary) });
        if move_session {
            // SAFETY: only the duplicate is assigned to the console session.
            check(unsafe {
                SetTokenInformation(
                    token.raw(),
                    TokenSessionId,
                    (&session as *const u32).cast(),
                    size_of::<u32>() as u32,
                )
            })?;
        }
        Ok(token)
    }
    pub fn enable_service_privileges(&self) -> io::Result<()> {
        if !self.is_system()? {
            return Ok(());
        }
        for name in [
            "SeTcbPrivilege",
            "SeAssignPrimaryTokenPrivilege",
            "SeIncreaseQuotaPrivilege",
        ] {
            self.enable_privilege(name)?;
        }
        Ok(())
    }
    pub(super) fn enable_privilege(&self, name: &str) -> io::Result<()> {
        let mut privileges = TOKEN_PRIVILEGES {
            PrivilegeCount: 1,
            ..Default::default()
        };
        // SAFETY: terminated privilege name and a writable LUID.
        check(unsafe {
            LookupPrivilegeValueW(
                ptr::null(),
                wide(name).as_ptr(),
                &mut privileges.Privileges[0].Luid,
            )
        })?;
        privileges.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
        // SAFETY: current token is opened for privilege adjustment.
        check(unsafe {
            AdjustTokenPrivileges(
                self.raw(),
                0,
                &privileges,
                0,
                ptr::null_mut(),
                ptr::null_mut(),
            )
        })?;
        // SAFETY: AdjustTokenPrivileges reports missing privileges through last error.
        if unsafe { GetLastError() } == ERROR_NOT_ALL_ASSIGNED {
            return Err(io::Error::from_raw_os_error(ERROR_NOT_ALL_ASSIGNED as i32));
        }
        Ok(())
    }
    pub(super) fn elevated(&self) -> io::Result<bool> {
        let mut value = TOKEN_ELEVATION::default();
        let mut length = 0;
        // SAFETY: correctly sized writable elevation record, queried from our owned token.
        check(unsafe {
            GetTokenInformation(
                self.raw(),
                TokenElevation,
                (&mut value as *mut TOKEN_ELEVATION).cast(),
                size_of::<TOKEN_ELEVATION>() as u32,
                &mut length,
            )
        })?;
        Ok(value.TokenIsElevated != 0)
    }
    pub(super) fn session(&self) -> io::Result<u32> {
        let mut session = 0u32;
        let mut length = 0;
        // SAFETY: owned token and correctly sized writable session identifier.
        check(unsafe {
            GetTokenInformation(
                self.raw(),
                TokenSessionId,
                (&mut session as *mut u32).cast(),
                size_of::<u32>() as u32,
                &mut length,
            )
        })?;
        Ok(session)
    }
    pub(super) fn linked(&self) -> io::Result<Self> {
        let mut value = TOKEN_LINKED_TOKEN::default();
        let mut length = 0;
        // SAFETY: successful query returns a newly owned linked-token handle.
        check(unsafe {
            GetTokenInformation(
                self.raw(),
                TokenLinkedToken,
                (&mut value as *mut TOKEN_LINKED_TOKEN).cast(),
                size_of::<TOKEN_LINKED_TOKEN>() as u32,
                &mut length,
            )
        })?;
        // SAFETY: ownership of the linked handle was transferred by GetTokenInformation.
        Ok(Self(unsafe {
            OwnedHandle::from_raw_handle(value.LinkedToken)
        }))
    }
}

/// Pins a query-only process object for peer lifetime and identity checks.
pub fn query_process(pid: u32) -> io::Result<OwnedHandle> {
    // SAFETY: scalar PID and query/synchronization access; handles are not inherited.
    let handle = unsafe {
        OpenProcess(
            PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZATION_SYNCHRONIZE,
            0,
            pid,
        )
    };
    if handle.is_null() {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: OpenProcess transferred this handle to the caller.
    Ok(unsafe { OwnedHandle::from_raw_handle(handle) })
}

pub fn check(value: i32) -> io::Result<()> {
    if value == 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}

pub fn active_session() -> Option<u32> {
    // SAFETY: a scalar system query without pointers.
    match unsafe { WTSGetActiveConsoleSessionId() } {
        0 | u32::MAX => None,
        id => Some(id),
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct UserContext {
    pub session: u32,
    pub sid: String,
    pub logon_time: i64,
}

#[derive(PartialEq, Eq)]
pub(super) struct ConsoleLogin {
    pub session: u32,
    pub user: Option<UserContext>,
}

/// Distinguishes the console login screen from an unsuccessful identity query.
pub(super) fn console_login() -> io::Result<ConsoleLogin> {
    let session = active_session().ok_or_else(no_session_user)?;
    let logon_time = console_logon_time(session)?;
    let user = match (logon_time, Token::user(session)) {
        (Some(logon_time), Ok(token)) if !token.is_system()? && token.session()? == session => {
            Some(UserContext {
                session,
                sid: token.sid()?,
                logon_time,
            })
        }
        (None, Err(error)) if error.raw_os_error() == Some(ERROR_NO_TOKEN as i32) => None,
        _ => return Err(no_session_user()),
    };
    if console_logon_time(session)? != logon_time || active_session() != Some(session) {
        return Err(no_session_user());
    }
    Ok(ConsoleLogin { session, user })
}

fn console_logon_time(session: u32) -> io::Result<Option<i64>> {
    let info = session_info(session)?;
    if info.Level != 1 {
        return Err(no_session_user());
    }
    // SAFETY: level 1 selects the initialized WTS record.
    let info = unsafe { info.Data.WTSInfoExLevel1 };
    if info.SessionId != session {
        return Err(no_session_user());
    }
    Ok((info.UserName[0] != 0).then_some(info.LogonTime))
}

/// Only a logged-in physical console user may own user resources, including while locked.
pub fn active_user() -> io::Result<UserContext> {
    let session = active_session().ok_or_else(no_session_user)?;
    session_user(session).map(|(context, _)| context)
}

fn no_session_user() -> io::Error {
    io::Error::new(
        io::ErrorKind::NotConnected,
        "unavailable: no active interactive login user",
    )
}

pub(super) fn session_user(session: u32) -> io::Result<(UserContext, Token)> {
    let info = session_info(session)?;
    let logon_time = interactive_logon(session, &info).ok_or_else(no_session_user)?;
    let token = Token::user(session).map_err(|_| no_session_user())?;
    if token.is_system()?
        || token.session()? != session
        || interactive_logon(session, &session_info(session)?) != Some(logon_time)
    {
        return Err(no_session_user());
    }
    Ok((
        UserContext {
            session,
            sid: token.sid()?,
            logon_time,
        },
        token,
    ))
}

pub(super) fn session_info(session: u32) -> io::Result<WTSINFOEXW> {
    let mut buffer = ptr::null_mut();
    let mut length = 0;
    // SAFETY: the query allocates an OS-owned buffer, released on every successful path.
    check(unsafe {
        WTSQuerySessionInformationW(
            ptr::null_mut(),
            session,
            WTSSessionInfoEx,
            &mut buffer,
            &mut length,
        )
    })?;
    let info = if length as usize >= size_of::<WTSINFOEXW>() && !buffer.is_null() {
        // SAFETY: the size was checked; level 1 determines the active union member.
        Some(unsafe { *buffer.cast::<WTSINFOEXW>() })
    } else {
        None
    };
    // SAFETY: buffer was returned by WTSQuerySessionInformationW.
    unsafe {
        WTSFreeMemory(buffer.cast());
    }
    info.ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "invalid session info"))
}

/// True if a logon still owns this session, including when it is disconnected.
/// Unknown WTS failures keep the journal for a later check.
pub fn workspace_logon_exists(session: u32, logon_time: i64) -> Option<bool> {
    let info = match session_info(session) {
        Ok(info) => info,
        Err(error)
            if error.raw_os_error().is_some_and(|code| {
                [ERROR_CTX_WINSTATION_NOT_FOUND, ERROR_NO_SUCH_LOGON_SESSION]
                    .contains(&(code as u32))
            }) =>
        {
            return Some(false);
        }
        Err(_) => return None,
    };
    matches_logon(session, logon_time, &info)
}

fn matches_logon(session: u32, logon_time: i64, info: &WTSINFOEXW) -> Option<bool> {
    if info.Level != 1 {
        return None;
    }
    // SAFETY: The level check selects the initialized union member.
    let data = unsafe { info.Data.WTSInfoExLevel1 };
    Some(data.SessionId == session && data.UserName[0] != 0 && data.LogonTime == logon_time)
}

/// Checks the input desktop from the user's worker without attaching to it.
pub fn workspace_desktop() -> bool {
    use windows_sys::Win32::System::StationsAndDesktops::{
        CloseDesktop, DESKTOP_READOBJECTS, GetUserObjectInformationW, OpenInputDesktop, UOI_NAME,
    };
    let mut name = [0u16; 64];
    let mut needed = 0;
    static SESSION: std::sync::OnceLock<Option<u32>> = std::sync::OnceLock::new();
    let own_session =
        SESSION.get_or_init(|| Token::current().and_then(|token| token.session()).ok());
    if !own_session.is_some_and(session_connected) {
        return false;
    }
    // SAFETY: The handle is query-only, and is never installed as a thread desktop.
    unsafe {
        let desktop = OpenInputDesktop(0, 0, DESKTOP_READOBJECTS);
        if desktop.is_null() {
            return false;
        }
        let read = GetUserObjectInformationW(
            desktop,
            UOI_NAME,
            name.as_mut_ptr().cast(),
            size_of::<[u16; 64]>() as u32,
            &mut needed,
        );
        CloseDesktop(desktop);
        let end = name
            .iter()
            .position(|&unit| unit == 0)
            .unwrap_or(name.len());
        read != 0 && String::from_utf16_lossy(&name[..end]).eq_ignore_ascii_case("Default")
    }
}

pub(super) fn session_connected(session: u32) -> bool {
    session_info(session).ok().is_some_and(|info| {
        if info.Level != 1 {
            return false;
        }
        // SAFETY: Level 1 selects the initialized WTS record.
        let data = unsafe { info.Data.WTSInfoExLevel1 };
        data.SessionState == WTSActive && data.SessionId == session
    })
}

fn interactive_logon(session: u32, info: &WTSINFOEXW) -> Option<i64> {
    if session == 0 || info.Level != 1 {
        return None;
    }
    // SAFETY: the level check selects the initialized member of the OS record.
    let data = unsafe { info.Data.WTSInfoExLevel1 };
    (data.SessionId == session && data.SessionState == WTSActive && data.UserName[0] != 0)
        .then_some(data.LogonTime)
}

#[cfg(test)]
mod user_tests {
    use super::*;

    #[test]
    fn a_disconnected_login_is_retained_but_a_reused_session_id_is_stale() {
        let mut info = WTSINFOEXW {
            Level: 1,
            ..Default::default()
        };
        info.Data.WTSInfoExLevel1.SessionId = 1;
        info.Data.WTSInfoExLevel1.SessionState =
            windows_sys::Win32::System::RemoteDesktop::WTSDisconnected;
        let mut name = [0; 21];
        name[0] = u16::from(b'u');
        info.Data.WTSInfoExLevel1.UserName = name;
        info.Data.WTSInfoExLevel1.LogonTime = 42;
        assert_eq!(matches_logon(1, 42, &info), Some(true));
        assert_eq!(matches_logon(1, 41, &info), Some(false));
        info.Data.WTSInfoExLevel1.UserName = [0; 21];
        assert_eq!(matches_logon(1, 42, &info), Some(false));
    }

    #[test]
    fn console_resources_require_an_active_login_and_keep_it_while_locked() {
        let mut info = WTSINFOEXW {
            Level: 1,
            ..Default::default()
        };
        info.Data.WTSInfoExLevel1.SessionId = 1;
        info.Data.WTSInfoExLevel1.SessionState = WTSActive;
        info.Data.WTSInfoExLevel1.SessionFlags = 1;
        // SAFETY: Default initialized the full record; this test selects level 1.
        unsafe {
            info.Data.WTSInfoExLevel1.UserName[0] = b'u' as u16;
        }
        info.Data.WTSInfoExLevel1.LogonTime = 123;
        assert_eq!(interactive_logon(1, &info), Some(123));
        assert_eq!(interactive_logon(0, &info), None);
        assert_eq!(interactive_logon(2, &info), None);
        info.Data.WTSInfoExLevel1.SessionFlags = 0;
        assert_eq!(interactive_logon(1, &info), Some(123));
        info.Data.WTSInfoExLevel1.SessionState =
            windows_sys::Win32::System::RemoteDesktop::WTSDisconnected;
        assert_eq!(interactive_logon(1, &info), None);
        info.Data.WTSInfoExLevel1.SessionState = WTSActive;
        // SAFETY: the same initialized level-1 test record.
        unsafe {
            info.Data.WTSInfoExLevel1.UserName[0] = 0;
        }
        assert_eq!(interactive_logon(1, &info), None);
        info.Level = 0;
        assert_eq!(interactive_logon(1, &info), None);
    }

    #[test]
    fn reused_session_and_user_sid_do_not_reuse_a_previous_login() {
        let first = UserContext {
            session: 1,
            sid: "S-1-5-21-1-2-3-1000".into(),
            logon_time: 1,
        };
        let mut next = first.clone();
        next.logon_time = 2;
        assert_ne!(first, next);
        next = first.clone();
        next.session = 2;
        assert_ne!(first, next);
        next = first.clone();
        next.sid = "S-1-5-21-1-2-3-1001".into();
        assert_ne!(first, next);
    }
}

#[derive(Clone, Copy)]
pub enum ChildKind {
    Desktop,
    PatternDesktop((u32, u32)),
    Tray,
    UserWorker,
}

/// Kills the complete helper process tree when the service drops this handle.
pub struct Child {
    process: OwnedHandle,
    _job: OwnedHandle,
    pub pid: u32,
}
impl Child {
    pub fn running(&self) -> bool {
        // SAFETY: process remains owned while queried.
        unsafe { WaitForSingleObject(self.process.as_raw_handle(), 0) == WAIT_TIMEOUT }
    }

    pub(super) fn finish(self) -> io::Result<(u32, bool)> {
        let Self {
            process, _job: job, ..
        } = self;
        let handle = process.as_raw_handle();
        // The broker has closed the pipes. Give the helper time to exit on its own.
        // SAFETY: The owned process handle remains valid across both waits.
        let job_closed_while_running = match unsafe { WaitForSingleObject(handle, 100) } {
            WAIT_OBJECT_0 => false,
            WAIT_TIMEOUT => true,
            _ => return Err(io::Error::last_os_error()),
        };
        drop(job);
        if job_closed_while_running {
            // SAFETY: The process handle is still owned after its job is closed.
            match unsafe { WaitForSingleObject(handle, 500) } {
                WAIT_OBJECT_0 => {}
                WAIT_TIMEOUT => return Err(io::ErrorKind::TimedOut.into()),
                _ => return Err(io::Error::last_os_error()),
            }
        }
        let mut code = 0;
        // SAFETY: The process handle is signaled and the output is writable.
        check(unsafe { GetExitCodeProcess(handle, &mut code) })?;
        Ok((code, job_closed_while_running))
    }
}

pub fn spawn(
    executable: &Path,
    kind: ChildKind,
    pipe: &str,
    session: u32,
    token: &Token,
    input_pipe: Option<&str>,
    data_dir: Option<&Path>,
) -> io::Result<Child> {
    // SAFETY: no name or security attributes; handle remains local to the service.
    let job = unsafe { CreateJobObjectW(ptr::null(), ptr::null()) };
    if job.is_null() {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: the job handle was just created and is owned.
    let job = unsafe { OwnedHandle::from_raw_handle(job) };
    let mut limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION::default();
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    // SAFETY: correctly sized job limit structure; no pointers are retained.
    check(unsafe {
        SetInformationJobObject(
            job.as_raw_handle(),
            JobObjectExtendedLimitInformation,
            (&limits as *const JOBOBJECT_EXTENDED_LIMIT_INFORMATION).cast(),
            size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>() as u32,
        )
    })?;
    let mut arguments = child_arguments(matches!(kind, ChildKind::Tray), pipe, std::process::id());
    if matches!(kind, ChildKind::UserWorker) {
        arguments[0] = "--user-worker".into();
    }
    if let ChildKind::PatternDesktop((width, height)) = kind {
        arguments.push("--helper-pattern".into());
        arguments.push(format!("{width}x{height}"));
    }
    if let Some(name) = input_pipe {
        arguments.push("--input-pipe".into());
        arguments.push(name.into());
    }
    if let Some(directory) = data_dir {
        arguments.push("--data-dir".into());
        arguments.push(directory.to_string_lossy().into_owned());
    }
    let current = Token::current()?;
    if !current.is_system()? {
        if current.session()? != session {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "helper belongs to a different session",
            ));
        }
        let child = std::process::Command::new(executable)
            .args(&arguments)
            .creation_flags(CREATE_NO_WINDOW)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn()?;
        let pid = child.id();
        // SAFETY: the process handle is valid and the job belongs to this parent.
        if let Err(error) =
            check(unsafe { AssignProcessToJobObject(job.as_raw_handle(), child.as_raw_handle()) })
        {
            let mut child = child;
            let _ = child.kill();
            let _ = child.wait();
            return Err(error);
        }
        use std::os::windows::io::IntoRawHandle;
        // SAFETY: ownership is transferred from Child into OwnedHandle.
        return Ok(Child {
            process: unsafe { OwnedHandle::from_raw_handle(child.into_raw_handle()) },
            _job: job,
            pid,
        });
    }
    let token = token.primary(
        session,
        matches!(kind, ChildKind::Desktop | ChildKind::PatternDesktop(_)),
    )?;
    let application: Vec<u16> = executable
        .as_os_str()
        .encode_wide()
        .chain(Some(0))
        .collect();
    let mut line = quote_argument(&executable.to_string_lossy());
    for argument in arguments {
        line.push(' ');
        line.push_str(&quote_argument(&argument));
    }
    let mut line = wide(&line);
    let mut environment = ptr::null_mut();
    // SAFETY: owned primary token; output environment is destroyed after process creation.
    check(unsafe { CreateEnvironmentBlock(&mut environment, token.raw(), 0) })?;
    let mut desktop = wide("winsta0\\default");
    let startup = STARTUPINFOW {
        cb: size_of::<STARTUPINFOW>() as u32,
        lpDesktop: desktop.as_mut_ptr(),
        ..Default::default()
    };
    let mut info = PROCESS_INFORMATION::default();
    let cwd: Vec<u16> = executable
        .parent()
        .unwrap_or(Path::new("."))
        .as_os_str()
        .encode_wide()
        .chain(Some(0))
        .collect();
    // SAFETY: all buffers live through this synchronous call. Handle inheritance
    // is disabled. SYSTEM is moved only through its duplicated primary token.
    let result = unsafe {
        CreateProcessAsUserW(
            token.raw(),
            application.as_ptr(),
            line.as_mut_ptr(),
            ptr::null(),
            ptr::null(),
            0,
            CREATE_UNICODE_ENVIRONMENT | CREATE_NO_WINDOW | CREATE_SUSPENDED,
            environment,
            cwd.as_ptr(),
            &startup,
            &mut info,
        )
    };
    let error = (result == 0).then(io::Error::last_os_error);
    // SAFETY: CreateEnvironmentBlock allocated this environment.
    unsafe {
        DestroyEnvironmentBlock(environment);
    }
    if let Some(error) = error {
        return Err(error);
    }
    // SAFETY: successful creation transfers both handles.
    let process = unsafe { OwnedHandle::from_raw_handle(info.hProcess) };
    // SAFETY: successful creation transfers the primary thread handle.
    let thread = unsafe { OwnedHandle::from_raw_handle(info.hThread) };
    // SAFETY: child is suspended until it belongs to the kill-on-close job.
    if let Err(error) =
        check(unsafe { AssignProcessToJobObject(job.as_raw_handle(), process.as_raw_handle()) })
    {
        // SAFETY: this is our newly created, still suspended child.
        unsafe {
            TerminateProcess(process.as_raw_handle(), 1);
        }
        return Err(error);
    }
    // SAFETY: thread belongs to the child just assigned to the job.
    if unsafe { ResumeThread(thread.as_raw_handle()) } == u32::MAX {
        return Err(io::Error::last_os_error());
    }
    Ok(Child {
        process,
        _job: job,
        pid: info.dwProcessId,
    })
}

pub fn executable() -> io::Result<std::path::PathBuf> {
    std::env::current_exe()
}

/// Waits for the stopped service's image and helper jobs to be released.
pub fn wait_for_exit(pid: u32) -> io::Result<()> {
    // SAFETY: synchronize-only access; no state is changed in the target process.
    let handle = unsafe { OpenProcess(SYNCHRONIZATION_SYNCHRONIZE, 0, pid) };
    if handle.is_null() {
        let error = io::Error::last_os_error();
        return if error.raw_os_error() == Some(ERROR_INVALID_PARAMETER as i32) {
            Ok(())
        } else {
            Err(error)
        };
    }
    // SAFETY: OpenProcess returned an owned handle.
    let handle = unsafe { OwnedHandle::from_raw_handle(handle) };
    // SAFETY: handle remains live throughout the wait.
    match unsafe { WaitForSingleObject(handle.as_raw_handle(), 30_000) } {
        WAIT_OBJECT_0 => Ok(()),
        WAIT_TIMEOUT => Err(io::Error::new(
            io::ErrorKind::TimedOut,
            "service process did not exit",
        )),
        _ => Err(io::Error::last_os_error()),
    }
}

/// Gives administrators and SYSTEM write access, with read/execute for users.
/// The containing path must also be an administrator-managed installation path.
pub fn protect_program_directory(directory: &Path) -> io::Result<()> {
    protect_tree(
        directory,
        "O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;GRGX;;;BU)",
        false,
    )
}

const SERVICE_DATA_POLICY: &str = "O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)";

/// Protects persisted service identity and policy from non-administrator owners.
pub fn protect_data_directory(directory: &Path) -> io::Result<()> {
    protect_tree(directory, SERVICE_DATA_POLICY, true)
}

pub(super) fn protect_tree_for_purge(stage: &Path) -> io::Result<()> {
    protect_tree(stage, SERVICE_DATA_POLICY, false)
}

fn protect_tree(directory: &Path, policy: &str, preserve_stages: bool) -> io::Result<()> {
    use windows_sys::Win32::Security::Authorization::*;
    let sddl = wide(policy);
    let mut descriptor = ptr::null_mut();
    // SAFETY: fixed descriptor syntax; the allocation is freed after synchronous use.
    check(unsafe {
        ConvertStringSecurityDescriptorToSecurityDescriptorW(
            sddl.as_ptr(),
            SDDL_REVISION_1,
            &mut descriptor,
            ptr::null_mut(),
        )
    })?;
    let result = (|| {
        let mut owner = ptr::null_mut();
        let mut dacl = ptr::null_mut();
        let mut defaulted = 0;
        let mut present = 0;
        // SAFETY: descriptor was parsed successfully; outputs borrow from it.
        unsafe {
            check(GetSecurityDescriptorOwner(
                descriptor,
                &mut owner,
                &mut defaulted,
            ))?;
            check(GetSecurityDescriptorDacl(
                descriptor,
                &mut present,
                &mut dacl,
                &mut defaulted,
            ))?;
        }
        let mut pending = vec![directory.to_path_buf()];
        while let Some(path) = pending.pop() {
            let metadata = fs::symlink_metadata(&path)?;
            if metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "protected service directories must not contain reparse points",
                ));
            }
            if preserve_stages
                && metadata.is_dir()
                && super::updates::is_stage_path(directory, &path)
            {
                // The desktop needs the per-stage DACL to read the update result.
                continue;
            }
            let file = OpenOptions::new()
                .access_mode(READ_CONTROL | WRITE_DAC | WRITE_OWNER)
                .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
                .open(&path)?;
            // SAFETY: the opened file and descriptor buffers outlive the call.
            let result = unsafe {
                SetSecurityInfo(
                    file.as_raw_handle(),
                    SE_FILE_OBJECT,
                    OWNER_SECURITY_INFORMATION
                        | DACL_SECURITY_INFORMATION
                        | PROTECTED_DACL_SECURITY_INFORMATION,
                    owner,
                    ptr::null_mut(),
                    dacl,
                    ptr::null_mut(),
                )
            };
            if result != ERROR_SUCCESS {
                return Err(io::Error::from_raw_os_error(result as i32));
            }
            if metadata.is_dir() {
                for entry in fs::read_dir(path)? {
                    pending.push(entry?.path());
                }
            }
        }
        Ok(())
    })();
    // SAFETY: no borrowed descriptor pointers remain in use.
    unsafe {
        LocalFree(descriptor);
    }
    result
}

/// Resolves SAS from the system directory, preventing DLL search-path injection.
pub fn secure_attention() -> io::Result<()> {
    use windows_sys::Win32::System::LibraryLoader::*;
    // SAFETY: a system-only library search and a fixed documented export name.
    let module = unsafe {
        LoadLibraryExW(
            wide("sas.dll").as_ptr(),
            ptr::null_mut(),
            LOAD_LIBRARY_SEARCH_SYSTEM32,
        )
    };
    if module.is_null() {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: module stays loaded through the function call.
    let function = unsafe { GetProcAddress(module, c"SendSAS".as_ptr().cast()) };
    let result = if let Some(function) = function {
        type SendSas = unsafe extern "system" fn(i32);
        // SAFETY: documented sas.dll SendSAS ABI, with AsUser=FALSE for the service.
        let function: SendSas = unsafe { std::mem::transmute(function) };
        // SAFETY: caller is the service, following an authorized input chord.
        unsafe {
            function(0);
        }
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    };
    // SAFETY: the resolved export is no longer used.
    unsafe {
        FreeLibrary(module);
    }
    result
}

pub(super) fn secure_attention_as(token: &Token) -> io::Result<()> {
    // SAFETY: this is an owned token for the selected interactive login.
    check(unsafe { ImpersonateLoggedOnUser(token.raw()) })?;
    let result = secure_attention();
    // SAFETY: revert immediately on the same thread before running any other request.
    if unsafe { RevertToSelf() } == 0 {
        std::process::abort();
    }
    result
}

pub fn argument_is_local_pipe(value: &OsStr) -> bool {
    value.to_string_lossy().starts_with(r"\\.\pipe\")
}
