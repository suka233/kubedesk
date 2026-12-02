use super::{
    consent,
    pipe::{self, Connection},
    process,
    sessions::Target,
    wide,
};
use crate::protocol::{self, Packet, UiCommand, UiResponse};
use std::{
    io, ptr,
    sync::Mutex,
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering},
        mpsc,
    },
    thread,
    time::Duration,
};
use tokio::sync::{mpsc as queue, oneshot};
use windows_sys::Win32::{
    Foundation::*, System::LibraryLoader::GetModuleHandleW, UI::WindowsAndMessaging::*,
};

struct Approval {
    command: UiCommand,
    reply: oneshot::Sender<bool>,
}
pub struct Ui {
    panel: AtomicBool,
    controllers: Mutex<Vec<(String, String)>>,
    sender: queue::Sender<Approval>,
    active: AtomicUsize,
    agents: AtomicUsize,
    paused: AtomicUsize,
}

impl Ui {
    pub fn start(
        stop: Arc<AtomicBool>,
        epoch: Arc<AtomicU64>,
        disconnect: queue::UnboundedSender<()>,
    ) -> io::Result<Arc<Self>> {
        let (sender, receiver) = queue::channel(16);
        let ui = Arc::new(Self {
            panel: AtomicBool::new(false),
            controllers: Mutex::new(Vec::new()),
            sender,
            active: AtomicUsize::new(0),
            agents: AtomicUsize::new(0),
            paused: AtomicUsize::new(0),
        });
        let worker = ui.clone();
        thread::Builder::new()
            .name("service.ui".into())
            .spawn(move || {
                match tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()
                {
                    Ok(runtime) => {
                        runtime.block_on(ui_worker(worker, receiver, stop, epoch, disconnect))
                    }
                    Err(error) => tracing::error!(%error, "user-interface broker stopped"),
                }
            })?;
        Ok(ui)
    }
    pub fn set_active(&self, active: usize) {
        self.active.store(active, Ordering::Release);
    }
    pub fn set_agents(&self, active: usize, paused: usize) {
        self.agents.store(active, Ordering::Release);
        self.paused.store(paused, Ordering::Release);
    }
    pub async fn approve_agent(
        &self,
        request_id: u64,
        method: String,
        params: serde_json::Value,
    ) -> bool {
        let (reply, receive) = oneshot::channel();
        if self
            .sender
            .try_send(Approval {
                command: UiCommand::AgentApprove {
                    request_id,
                    method,
                    params,
                },
                reply,
            })
            .is_err()
        {
            return false;
        }
        receive.await.unwrap_or(false)
    }
    pub async fn approve(&self, request: kd_core::ApprovalRequest) -> bool {
        let (reply, receive) = oneshot::channel();
        let command = approval_command(request);
        if self.sender.try_send(Approval { command, reply }).is_err() {
            return false;
        }
        receive.await.unwrap_or(false)
    }
}

fn approval_command(request: kd_core::ApprovalRequest) -> UiCommand {
    UiCommand::Approve {
        request_id: request.request_id,
        name: request.peer.name,
        controller_id: request.peer.id,
        fingerprint: request.peer.fingerprint,
        sas: request.peer.sas,
        first_contact: request.first_contact,
        online_participants: request
            .online_participants
            .into_iter()
            .map(|p| (p.display_name, p.platform))
            .collect(),
        permissions: request
            .requested_permissions
            .iter()
            .map(|permission| {
                permission
                    .as_str_name()
                    .trim_start_matches("PERMISSION_")
                    .replace('_', " ")
            })
            .collect(),
    }
}

pub(super) async fn approve_session(
    target: &Target,
    request: kd_core::ApprovalRequest,
    stop: &AtomicBool,
) -> bool {
    let id = request.request_id;
    let result = async {
        let (context, token) = target.user()?;
        let mut connection = pipe::launch_as(
            process::ChildKind::Tray,
            context.session,
            target.candidate.key,
            token,
        )
        .await?;
        target.check()?;
        let response = tokio::select! {
            result = exchange(&mut connection, approval_command(request), stop) => result?,
            _ = async {
                while target.check().is_ok() {
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
            } => return Ok::<_, io::Error>(false),
        };
        Ok(
            matches!(response, UiResponse::Approved { request_id, allow: true } if request_id == id)
                && target.user().is_ok_and(|(current, _)| current == context),
        )
    }
    .await;
    result.unwrap_or(false)
}

async fn maintain(connection: &mut Option<Connection>, epoch: u64) -> io::Result<()> {
    let session = process::active_session()
        .ok_or_else(|| io::Error::new(io::ErrorKind::NotConnected, "no active console session"))?;
    // This query fails before logon. The SYSTEM desktop helper can still run,
    // but an approval window must never run with its token.
    if process::Token::current()?.is_system()? {
        let _ = process::Token::user(session)?;
    }
    if connection
        .as_ref()
        .is_some_and(|c| c.session == session && c.epoch == epoch && c.child.running())
    {
        return Ok(());
    }
    *connection = None;
    *connection = Some(pipe::launch(true, session, epoch).await?);
    Ok(())
}

async fn exchange(
    connection: &mut Connection,
    command: UiCommand,
    stop: &AtomicBool,
) -> io::Result<UiResponse> {
    let seconds = if matches!(
        command,
        UiCommand::Approve { .. } | UiCommand::AgentApprove { .. }
    ) {
        45
    } else {
        3
    };
    tokio::select! {
        result = tokio::time::timeout(Duration::from_secs(seconds), async {
            protocol::write(&mut connection.pipe, &Packet::new(command)).await?;
            Ok::<_, io::Error>(protocol::read::<UiResponse>(&mut connection.pipe).await?.message)
        }) => result.map_err(|_| io::Error::new(io::ErrorKind::TimedOut, "user confirmation timed out"))?,
        _ = async { while !stop.load(Ordering::Acquire) { tokio::time::sleep(Duration::from_millis(100)).await; } } => Err(io::Error::new(io::ErrorKind::Interrupted, "service is stopping")),
    }
}

async fn ui_worker(
    ui: Arc<Ui>,
    mut receiver: queue::Receiver<Approval>,
    stop: Arc<AtomicBool>,
    epoch: Arc<AtomicU64>,
    disconnect: queue::UnboundedSender<()>,
) {
    let mut connection = None;
    let mut tick = tokio::time::interval(Duration::from_millis(500));
    while !stop.load(Ordering::Acquire) {
        tokio::select! {
            approval = receiver.recv() => {
                let Some(Approval { command, mut reply }) = approval else { break; };
                if reply.is_closed() { continue; }
                let expected = match command { UiCommand::Approve { request_id, .. } | UiCommand::AgentApprove {request_id,..} => request_id, _ => 0 };
                let result = tokio::select! {
                    biased;
                    _ = reply.closed() => {
                        // Dropping the job also destroys the child's modal dialog.
                        connection = None;
                        continue;
                    }
                    result = async {
                        maintain(&mut connection, epoch.load(Ordering::Acquire)).await?;
                        exchange(connection.as_mut().expect("user interface connected"), command, &stop).await
                    } => result,
                };
                let allow = matches!(result, Ok(UiResponse::Approved { request_id, allow: true }) if request_id == expected);
                if result.is_err() { connection = None; }
                let _ = reply.send(allow);
            }
            _ = tick.tick() => {
                let result = async {
                    maintain(&mut connection, epoch.load(Ordering::Acquire)).await?;
                    let panel = ui.panel.load(Ordering::Acquire);
                    let controllers = ui.controllers.lock().expect("controller names poisoned").clone();
                    exchange(connection.as_mut().expect("user interface connected"), UiCommand::State { active: if panel { 0 } else { ui.active.load(Ordering::Acquire) },agents:if panel { 0 } else { ui.agents.load(Ordering::Acquire) },paused:if panel { 0 } else { ui.paused.load(Ordering::Acquire) },controllers }, &stop).await
                }.await;
                match result {
                    Ok(UiResponse::State { disconnect: true }) => { let _ = disconnect.send(()); }
                    Ok(_) => {},
                    Err(_) => connection = None,
                }
            }
        }
    }
}

#[async_trait::async_trait(?Send)]
impl crate::control::Fallback for Arc<Ui> {
    async fn approve(&self, request: kd_core::ApprovalRequest) -> bool {
        Ui::approve(self, request).await
    }
    async fn agent(&self, id: u64, method: String, params: serde_json::Value) -> bool {
        self.approve_agent(id, method, params).await
    }
    fn controllers(&self, controllers: Vec<(String, String)>) {
        *self.controllers.lock().expect("controller names poisoned") = controllers;
    }
    fn attached(&self, attached: bool) {
        self.panel.store(attached, Ordering::Release);
    }
}

const UI_MESSAGE: u32 = WM_APP + 1;
const UI_END: u32 = WM_APP + 2;
struct WindowRequest {
    command: UiCommand,
    reply: mpsc::SyncSender<UiResponse>,
}
struct State {
    active: usize,
    disconnect: bool,
    label: HWND,
    description: String,
}

unsafe extern "system" fn window_proc(
    window: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    // SAFETY: the pointer is set during WM_NCCREATE and stays live through DestroyWindow.
    unsafe {
        if message == WM_NCCREATE {
            let create = &*(lparam as *const CREATESTRUCTW);
            SetWindowLongPtrW(window, GWLP_USERDATA, create.lpCreateParams as isize);
        }
        let state = GetWindowLongPtrW(window, GWLP_USERDATA) as *mut State;
        if !state.is_null() {
            match message {
                UI_MESSAGE => {
                    let request = Box::from_raw(lparam as *mut WindowRequest);
                    let response = match request.command {
                        UiCommand::AgentApprove {
                            request_id,
                            method,
                            params,
                        } => {
                            let language = crate::native_text::Language::current();
                            let text = wide(&language.agent(&method, &params));
                            let allow = MessageBoxW(
                                window,
                                text.as_ptr(),
                                wide(language.text("Agent confirmation", "自动化操作确认"))
                                    .as_ptr(),
                                MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2 | MB_TOPMOST,
                            ) == IDYES;
                            UiResponse::Approved { request_id, allow }
                        }
                        UiCommand::Approve {
                            request_id,
                            name,
                            controller_id,
                            fingerprint,
                            sas,
                            permissions,
                            online_participants,
                            first_contact,
                        } => {
                            let language = crate::native_text::Language::current();
                            let online = online_participants
                                .into_iter()
                                .map(|(name, _)| name)
                                .collect::<Vec<_>>();
                            let text = language.approval(
                                (&name, &controller_id),
                                &fingerprint,
                                &sas,
                                &permissions,
                                &online,
                                first_contact,
                            );
                            let allow = if first_contact {
                                consent::approve(window, &text, language)
                            } else {
                                let text = wide(&text);
                                let title = wide(kd_core::build_config().product_name);
                                MessageBoxW(
                                    window,
                                    text.as_ptr(),
                                    title.as_ptr(),
                                    MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2 | MB_TOPMOST,
                                ) == IDYES
                            };
                            UiResponse::Approved { request_id, allow }
                        }
                        UiCommand::State {
                            active,
                            agents,
                            paused,
                            controllers,
                        } => {
                            let state = &mut *state;
                            state.active = active;
                            let description = crate::native_text::Language::current().active(
                                active,
                                agents,
                                paused,
                                &controllers,
                            );
                            if state.description != description {
                                // Multiline edit controls only break lines at CRLF.
                                SetWindowTextW(
                                    state.label,
                                    wide(&description.replace('\n', "\r\n")).as_ptr(),
                                );
                                state.description = description;
                            }
                            ShowWindow(
                                window,
                                if active > 0 || agents > 0 {
                                    SW_SHOWNOACTIVATE
                                } else {
                                    SW_HIDE
                                },
                            );
                            UiResponse::State {
                                disconnect: std::mem::take(&mut state.disconnect),
                            }
                        }
                    };
                    let _ = request.reply.send(response);
                    return 0;
                }
                WM_COMMAND if wparam & 0xffff == 1 => {
                    (*state).disconnect = true;
                    return 0;
                }
                WM_CLOSE => {
                    if (*state).active > 0 {
                        (*state).disconnect = true;
                    }
                    return 0;
                }
                UI_END => {
                    DestroyWindow(window);
                    return 0;
                }
                WM_DESTROY => {
                    PostQuitMessage(0);
                    return 0;
                }
                _ => {}
            }
        }
        DefWindowProcW(window, message, wparam, lparam)
    }
}

/// Runs a native user-token approval dialog and an active-control stop bar.
pub fn run(name: String, parent: u32) -> anyhow::Result<()> {
    // SAFETY: this retrieves the current module without acquiring another reference.
    let instance = unsafe { GetModuleHandleW(ptr::null()) };
    let class_name = wide(&format!(
        "{}.status",
        kd_core::build_config().application_id
    ));
    let class = WNDCLASSW {
        lpfnWndProc: Some(window_proc),
        hInstance: instance,
        lpszClassName: class_name.as_ptr(),
        hbrBackground: (windows_sys::Win32::Graphics::Gdi::COLOR_WINDOW + 1) as _,
        ..Default::default()
    };
    // SAFETY: class buffers live through registration; callback has the Win32 ABI.
    if unsafe { RegisterClassW(&class) } == 0 {
        return Err(io::Error::last_os_error().into());
    }
    let mut state = Box::new(State {
        active: 0,
        disconnect: false,
        label: ptr::null_mut(),
        description: String::new(),
    });
    // SAFETY: State remains at a stable address until the window is destroyed.
    let window = unsafe {
        CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_TOOLWINDOW,
            class_name.as_ptr(),
            wide(kd_core::build_config().product_name).as_ptr(),
            WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU,
            20,
            20,
            640,
            270,
            ptr::null_mut(),
            ptr::null_mut(),
            instance,
            (&mut *state as *mut State).cast(),
        )
    };
    if window.is_null() {
        return Err(io::Error::last_os_error().into());
    }
    // SAFETY: both controls are owned by the live parent window.
    unsafe {
        state.label = CreateWindowExW(
            0,
            wide("EDIT").as_ptr(),
            wide(
                crate::native_text::Language::current().text("Remote control active", "远程控制中"),
            )
            .as_ptr(),
            WS_CHILD
                | WS_VISIBLE
                | WS_VSCROLL
                | ES_MULTILINE as u32
                | ES_READONLY as u32
                | ES_AUTOVSCROLL as u32,
            12,
            12,
            440,
            205,
            window,
            ptr::null_mut(),
            instance,
            ptr::null(),
        );
        CreateWindowExW(
            0,
            wide("BUTTON").as_ptr(),
            wide(crate::native_text::Language::current().disconnect()).as_ptr(),
            WS_CHILD | WS_VISIBLE | WS_TABSTOP,
            460,
            8,
            125,
            30,
            window,
            1usize as _,
            instance,
            ptr::null(),
        );
    }
    let window_id = window as usize;
    let worker = thread::Builder::new()
        .name("tray.pipe".into())
        .spawn(move || {
            let result = (|| -> anyhow::Result<()> {
                let runtime = tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()?;
                let mut client = runtime.block_on(pipe::connect(&name, parent))?;
                loop {
                    let request = runtime.block_on(protocol::read::<UiCommand>(&mut client))?;
                    let (reply, receive) = mpsc::sync_channel(1);
                    let request = Box::into_raw(Box::new(WindowRequest {
                        command: request.message,
                        reply,
                    }));
                    // SAFETY: the GUI thread takes ownership of the heap request.
                    if unsafe { PostMessageW(window_id as HWND, UI_MESSAGE, 0, request as isize) }
                        == 0
                    {
                        // SAFETY: posting failed, so ownership was not transferred.
                        unsafe {
                            drop(Box::from_raw(request));
                        }
                        return Err(io::Error::last_os_error().into());
                    }
                    let response = receive.recv()?;
                    runtime.block_on(protocol::write(&mut client, &Packet::new(response)))?;
                }
            })();
            if let Err(error) = result {
                tracing::debug!(%error, "user interface parent disconnected");
            }
            // SAFETY: the handle is used only to request GUI-thread destruction.
            unsafe {
                PostMessageW(window_id as HWND, UI_END, 0, 0);
            }
        })?;
    let mut message = MSG::default();
    // SAFETY: standard message loop; the current thread owns every UI handle.
    unsafe {
        while GetMessageW(&mut message, ptr::null_mut(), 0, 0) > 0 {
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
    }
    let _ = worker.join();
    Ok(())
}
