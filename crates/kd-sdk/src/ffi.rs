//! Versioned C entry points. The generated header describes ownership and threading.

use std::{
    cell::RefCell,
    ffi::{CStr, CString, c_char, c_void},
    panic::{AssertUnwindSafe, catch_unwind},
    ptr,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    thread::{self, JoinHandle, ThreadId},
    time::Duration,
};

use serde_json::{Value, json};
use tokio::{
    runtime::Runtime,
    sync::mpsc,
    task::{JoinHandle as Task, LocalSet},
};

type EventCallback = Option<unsafe extern "C" fn(*mut c_void, *const c_char)>;
#[derive(Clone, Copy, Default)]
struct Callback {
    function: EventCallback,
    context: usize,
}
#[derive(Default)]
struct Shared {
    callback: Mutex<Callback>,
    error: Mutex<String>,
    closing: AtomicBool,
}
struct Poller {
    local: LocalSet,
    runtime: Runtime,
    task: Task<()>,
}

/// Opaque client. Poll and destroy on the creating thread (the process main thread
/// for native hosting). Request functions may be called from the event callback.
pub struct KdClient {
    owner: ThreadId,
    requests: Mutex<Option<mpsc::Sender<Value>>>,
    shared: Arc<Shared>,
    poller: RefCell<Option<Poller>>,
    dispatcher: Mutex<Option<JoinHandle<()>>>,
}

thread_local! { static CREATE_ERROR: RefCell<String> = const { RefCell::new(String::new()) }; }

fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|error| error.into_inner())
}
fn error(client: Option<&KdClient>, message: impl Into<String>) -> i32 {
    let message = message.into();
    match client {
        Some(client) => *lock(&client.shared.error) = message,
        None => CREATE_ERROR.with(|error| *error.borrow_mut() = message),
    }
    -1
}

// SAFETY: exported callers guarantee a live client pointer until all concurrent
// requests and callbacks finish. Only owner-thread functions access the LocalSet.
unsafe fn client<'a>(pointer: *mut KdClient) -> Option<&'a KdClient> {
    unsafe { pointer.as_ref() }
}
unsafe fn string(pointer: *const c_char) -> std::result::Result<String, &'static str> {
    if pointer.is_null() {
        return Err("string pointer is null");
    }
    // SAFETY: the C caller supplies a readable NUL-terminated string.
    unsafe { CStr::from_ptr(pointer) }
        .to_str()
        .map(str::to_owned)
        .map_err(|_| "string is not valid UTF-8")
}
fn allocated(value: String) -> *mut c_char {
    CString::new(value.replace('\0', "\\0")).map_or(ptr::null_mut(), CString::into_raw)
}

fn submit(client: &KdClient, id: u64, method: String, params: Value) -> i32 {
    if client.shared.closing.load(Ordering::Acquire) {
        return error(Some(client), "client is closing");
    }
    if !params.is_object() {
        return error(Some(client), "parameters must be a JSON object");
    }
    if method == "initialize" && params.get("pattern").is_some() {
        return error(Some(client), "pattern is selected when creating the client");
    }
    let requests = lock(&client.requests);
    let Some(requests) = requests.as_ref() else {
        return error(Some(client), "client is closed");
    };
    match requests.try_send(json!({"jsonrpc":"2.0", "id":id, "method":method, "params":params})) {
        Ok(()) => 0,
        Err(_) => error(Some(client), "request queue is full or closed"),
    }
}

/// Returns the C ABI major version.
#[unsafe(no_mangle)]
pub extern "C" fn kd_abi_version() -> u32 {
    1
}

/// Creates a client; true selects synthetic capture and no-op input for tests.
/// Register a callback, submit requests, then call kd_client_poll regularly.
/// Returns NULL on failure; kd_last_error(NULL) returns the creation diagnostic.
#[unsafe(no_mangle)]
pub extern "C" fn kd_client_create(pattern: bool) -> *mut KdClient {
    let result = catch_unwind(AssertUnwindSafe(|| -> std::io::Result<KdClient> {
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()?;
        let local = LocalSet::new();
        let (requests, input) = mpsc::channel(32);
        let (events, mut output) = mpsc::channel::<Value>(128);
        let task = local.spawn_local(crate::embedding::serve(input, events, pattern));
        let shared = Arc::new(Shared::default());
        let callback_state = shared.clone();
        let dispatcher = thread::Builder::new()
            .name("sdk-events".into())
            .spawn(move || {
                while let Some(event) = output.blocking_recv() {
                    if let Some(diagnostic) = event.get("error") {
                        *lock(&callback_state.error) = diagnostic.to_string();
                    }
                    let callback = *lock(&callback_state.callback);
                    if let Some(function) = callback.function
                        && let Ok(json) = CString::new(event.to_string())
                    {
                        // SAFETY: the caller keeps callback and context alive through
                        // destroy; json remains borrowed for this invocation only.
                        unsafe {
                            function(callback.context as *mut c_void, json.as_ptr());
                        }
                    }
                }
            })?;
        Ok(KdClient {
            owner: thread::current().id(),
            requests: Mutex::new(Some(requests)),
            shared,
            poller: RefCell::new(Some(Poller {
                runtime,
                local,
                task,
            })),
            dispatcher: Mutex::new(Some(dispatcher)),
        })
    }));
    match result {
        Ok(Ok(client)) => Box::into_raw(Box::new(client)),
        Ok(Err(failure)) => {
            error(None, failure.to_string());
            ptr::null_mut()
        }
        Err(_) => {
            error(None, "client creation panicked");
            ptr::null_mut()
        }
    }
}

/// Replaces the callback. Events and asynchronous replies are JSON-RPC objects.
/// The callback runs on one library thread, never inside kd_client_poll. JSON is
/// borrowed until return. It may submit requests but must not poll or destroy.
/// One old invocation may still be running when this function returns.
///
/// # Safety
/// Client and callback/context must remain valid until destruction completes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_client_set_event_callback(
    pointer: *mut KdClient,
    callback: EventCallback,
    context: *mut c_void,
) -> i32 {
    let Some(client) = (unsafe { client(pointer) }) else {
        return error(None, "client pointer is null");
    };
    *lock(&client.shared.callback) = Callback {
        function: callback,
        context: context as usize,
    };
    0
}

/// Drives network and native resources with an idle wait of 0..1000 milliseconds.
/// Native work can take longer than wait_ms.
/// Returns 0 while running, 1 after shutdown, or -1 on an immediate error. Poll on
/// the creating thread, outside another Tokio runtime; native hosting needs the
/// process main thread. Keep polling while awaiting asynchronous replies.
///
/// # Safety
/// The client is live and no other poll or destroy call overlaps this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_client_poll(pointer: *mut KdClient, wait_ms: u32) -> i32 {
    let Some(client) = (unsafe { client(pointer) }) else {
        return error(None, "client pointer is null");
    };
    if thread::current().id() != client.owner {
        return error(Some(client), "poll must run on the creating thread");
    }
    if wait_ms > 1000 {
        return error(Some(client), "wait_ms exceeds 1000");
    }
    if tokio::runtime::Handle::try_current().is_ok() {
        return error(Some(client), "poll cannot run inside a Tokio runtime");
    }
    match catch_unwind(AssertUnwindSafe(|| {
        let state = client.poller.borrow();
        let Some(poller) = state.as_ref() else {
            return error(Some(client), "client is closing");
        };
        if poller.task.is_finished() {
            return 1;
        }
        poller.local.block_on(&poller.runtime, async {
            let until = tokio::time::Instant::now() + Duration::from_millis(u64::from(wait_ms));
            loop {
                #[cfg(target_os = "macos")]
                crate::platform::pump();
                tokio::task::yield_now().await;
                let remaining = until.saturating_duration_since(tokio::time::Instant::now());
                if remaining.is_zero() {
                    break;
                }
                tokio::time::sleep(remaining.min(Duration::from_millis(8))).await;
            }
        });
        i32::from(poller.task.is_finished())
    })) {
        Ok(status) => status,
        Err(_) => error(Some(client), "client polling panicked"),
    }
}

/// Submits a method with a caller-chosen numeric request ID and JSON parameters.
/// Returns 0 when queued; the final result/error arrives through the callback.
/// Request functions are safe to call from that callback. Use unique in-flight IDs.
///
/// # Safety
/// Client is live; method and parameters are readable UTF-8 C strings.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_client_request(
    pointer: *mut KdClient,
    request_id: u64,
    method: *const c_char,
    parameters: *const c_char,
) -> i32 {
    let Some(client) = (unsafe { client(pointer) }) else {
        return error(None, "client pointer is null");
    };
    let result = catch_unwind(AssertUnwindSafe(|| {
        let method = unsafe { string(method) }?;
        let parameters = unsafe { string(parameters) }?;
        if parameters.len() > 1024 * 1024 {
            return Err("parameters exceed 1 MiB");
        }
        let parameters =
            serde_json::from_str(&parameters).map_err(|_| "parameters are not valid JSON")?;
        Ok(submit(client, request_id, method, parameters))
    }));
    match result {
        Ok(Ok(status)) => status,
        Ok(Err(message)) => error(Some(client), message),
        Err(_) => error(Some(client), "request submission panicked"),
    }
}

/// Initializes storage, identity and server registration.
/// Returns 0 when queued; completion is asynchronous through the callback.
///
/// # Safety
/// Client is live and parameters is a readable UTF-8 JSON C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_client_initialize(
    client: *mut KdClient,
    request_id: u64,
    parameters: *const c_char,
) -> i32 {
    unsafe { kd_client_request(client, request_id, c"initialize".as_ptr(), parameters) }
}

/// Starts hosting with approval and permission options.
/// Returns 0 when queued; completion is asynchronous through the callback.
///
/// # Safety
/// Client is live and parameters is a readable UTF-8 JSON C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_client_host_start(
    client: *mut KdClient,
    request_id: u64,
    parameters: *const c_char,
) -> i32 {
    unsafe { kd_client_request(client, request_id, c"host.start".as_ptr(), parameters) }
}

/// Connects a non-video controller session.
/// Returns 0 when queued; completion is asynchronous through the callback.
///
/// # Safety
/// Client is live and parameters is a readable UTF-8 JSON C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_client_connect(
    client: *mut KdClient,
    request_id: u64,
    parameters: *const c_char,
) -> i32 {
    unsafe { kd_client_request(client, request_id, c"connect".as_ptr(), parameters) }
}

/// Sends a tagged input event to an outgoing session.
/// Returns 0 when queued; completion is asynchronous through the callback.
///
/// # Safety
/// Client is live and parameters is a readable UTF-8 JSON C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_client_send_input(
    client: *mut KdClient,
    request_id: u64,
    parameters: *const c_char,
) -> i32 {
    unsafe {
        kd_client_request(
            client,
            request_id,
            c"session.input.send".as_ptr(),
            parameters,
        )
    }
}

/// Closes the session named by session_id.
/// Returns 0 when queued; completion is asynchronous through the callback.
///
/// # Safety
/// Client is live and parameters is a readable UTF-8 JSON C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_client_close_session(
    client: *mut KdClient,
    request_id: u64,
    parameters: *const c_char,
) -> i32 {
    unsafe { kd_client_request(client, request_id, c"session.close".as_ptr(), parameters) }
}

/// Changes authorized clipboard synchronization.
/// Completion and feature events arrive as JSON-RPC callback objects.
/// Use kd_client_request for the remaining operations on this resource.
///
/// # Safety
/// Client is live and parameters is a readable UTF-8 JSON C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_client_clipboard_set_enabled(
    client: *mut KdClient,
    request_id: u64,
    parameters: *const c_char,
) -> i32 {
    unsafe {
        kd_client_request(
            client,
            request_id,
            c"session.clipboard.set_enabled".as_ptr(),
            parameters,
        )
    }
}

/// Opens a file queue rooted at a caller-selected local directory.
/// Completion and feature events arrive as JSON-RPC callback objects.
/// Use kd_client_request for the remaining operations on this resource.
///
/// # Safety
/// Client is live and parameters is a readable UTF-8 JSON C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_client_files_open(
    client: *mut KdClient,
    request_id: u64,
    parameters: *const c_char,
) -> i32 {
    unsafe {
        kd_client_request(
            client,
            request_id,
            c"session.files.open".as_ptr(),
            parameters,
        )
    }
}

/// Opens an authorized remote terminal.
/// Completion and feature events arrive as JSON-RPC callback objects.
/// Use kd_client_request for the remaining operations on this resource.
///
/// # Safety
/// Client is live and parameters is a readable UTF-8 JSON C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_client_terminal_open(
    client: *mut KdClient,
    request_id: u64,
    parameters: *const c_char,
) -> i32 {
    unsafe {
        kd_client_request(
            client,
            request_id,
            c"session.terminal.open".as_ptr(),
            parameters,
        )
    }
}

/// Creates an authorized loopback port forward.
/// Completion and feature events arrive as JSON-RPC callback objects.
/// Use kd_client_request for the remaining operations on this resource.
///
/// # Safety
/// Client is live and parameters is a readable UTF-8 JSON C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_client_port_forward_open(
    client: *mut KdClient,
    request_id: u64,
    parameters: *const c_char,
) -> i32 {
    unsafe {
        kd_client_request(
            client,
            request_id,
            c"session.forward.open".as_ptr(),
            parameters,
        )
    }
}

/// Stops hosting and closes incoming sessions.
/// Returns 0 when queued; completion is asynchronous through the callback.
///
/// # Safety
/// Client is live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_client_host_stop(client: *mut KdClient, request_id: u64) -> i32 {
    unsafe { kd_client_request(client, request_id, c"host.stop".as_ptr(), c"{}".as_ptr()) }
}

/// Installs a fresh one-time password.
/// Returns 0 when queued; completion is asynchronous through the callback.
///
/// # Safety
/// Client is live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_client_host_refresh_password(
    client: *mut KdClient,
    request_id: u64,
) -> i32 {
    unsafe {
        kd_client_request(
            client,
            request_id,
            c"host.refresh_password".as_ptr(),
            c"{}".as_ptr(),
        )
    }
}

/// Closes all sessions and finishes the service.
/// Returns 0 when queued; completion is asynchronous through the callback.
///
/// # Safety
/// Client is live.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_client_shutdown(client: *mut KdClient, request_id: u64) -> i32 {
    unsafe { kd_client_request(client, request_id, c"shutdown".as_ptr(), c"{}".as_ptr()) }
}

/// Sets a fixed UTF-8 password, or clears it when password is NULL.
/// Returns 0 when queued; completion is asynchronous through the callback.
///
/// # Safety
/// Client is live; a non-NULL password points to a readable UTF-8 C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_client_host_set_password(
    pointer: *mut KdClient,
    request_id: u64,
    password: *const c_char,
) -> i32 {
    let Some(client) = (unsafe { client(pointer) }) else {
        return error(None, "client pointer is null");
    };
    let password = if password.is_null() {
        None
    } else {
        match unsafe { string(password) } {
            Ok(password) => Some(password),
            Err(message) => return error(Some(client), message),
        }
    };
    submit(
        client,
        request_id,
        "host.set_password".into(),
        json!({"password":password}),
    )
}

/// Returns an owned copy of the last error (possibly empty). Pass NULL for the
/// current thread's creation error. Release the result with kd_string_free.
/// Asynchronous errors retain the JSON-RPC error object, including data.code.
///
/// # Safety
/// A non-NULL client must be live throughout the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_last_error(pointer: *mut KdClient) -> *mut c_char {
    let value = match unsafe { client(pointer) } {
        Some(client) => lock(&client.shared.error).clone(),
        None => CREATE_ERROR.with(|error| error.borrow().clone()),
    };
    allocated(value)
}

/// Releases a string returned by this library. NULL is accepted.
///
/// # Safety
/// A non-NULL pointer came from this library and has not already been freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_string_free(string: *mut c_char) {
    if !string.is_null() {
        drop(unsafe { CString::from_raw(string) });
    }
}

/// Stops the service, joins the event thread and frees the handle. Call on the
/// creating thread after all external request calls finish. NULL is accepted.
/// Callback code/context may be released after this returns. Returns 0 on success;
/// -1 leaves the handle alive when called from the wrong thread or a Tokio runtime.
///
/// # Safety
/// Client is NULL or live, and no external call overlaps destruction.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_client_destroy(pointer: *mut KdClient) -> i32 {
    let Some(client) = (unsafe { client(pointer) }) else {
        return 0;
    };
    if thread::current().id() != client.owner || tokio::runtime::Handle::try_current().is_ok() {
        return error(
            Some(client),
            "destroy must run on the creating thread outside a Tokio runtime",
        );
    }
    client.shared.closing.store(true, Ordering::Release);
    lock(&client.requests).take();
    let mut poller = client.poller.borrow_mut().take();
    let result = catch_unwind(AssertUnwindSafe(|| {
        let poller = poller.as_mut().expect("live client runtime");
        poller.local.block_on(&poller.runtime, async {
            if tokio::time::timeout(Duration::from_secs(15), &mut poller.task)
                .await
                .is_err()
            {
                poller.task.abort();
            }
        });
    }));
    // Cancellation closes event senders. Retain the handle allocation while
    // callbacks finish, since an in-progress callback may still submit a request.
    drop(poller);
    if let Some(dispatcher) = lock(&client.dispatcher).take() {
        let _ = dispatcher.join();
    }
    drop(unsafe { Box::from_raw(pointer) });
    if result.is_ok() {
        0
    } else {
        error(None, "client destruction panicked")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Events {
        sender: std::sync::mpsc::Sender<(ThreadId, Value)>,
        client: usize,
    }
    unsafe extern "C" fn on_event(context: *mut c_void, json: *const c_char) {
        // SAFETY: the test retains Events through destroy and the library lends
        // a readable C string for this invocation.
        let events = unsafe { &*context.cast::<Events>() };
        let mut value: Value =
            serde_json::from_str(unsafe { CStr::from_ptr(json) }.to_str().unwrap()).unwrap();
        if value["id"] == 2 {
            // Destruction is driving this reply. The allocation remains live
            // until callback requests finish and the dispatcher has been joined.
            value["reentry_status"] =
                json!(unsafe { kd_client_host_stop(events.client as *mut KdClient, 3) });
        }
        let _ = events.sender.send((thread::current().id(), value));
    }

    #[test]
    fn owned_errors_utf8_callback_thread_and_destruction() {
        let directory = tempfile::tempdir().unwrap();
        let configuration =
            CString::new(json!({"server":"", "data_dir":directory.path()}).to_string()).unwrap();
        let (sender, receiver) = std::sync::mpsc::channel();
        let pointer = kd_client_create(true);
        assert!(!pointer.is_null());
        let mut events = Events {
            sender,
            client: pointer as usize,
        };
        // SAFETY: all test pointers and the callback context remain live through
        // destruction; returned strings are freed exactly once.
        unsafe {
            assert_eq!(kd_abi_version(), 1);
            assert_eq!(
                kd_client_set_event_callback(
                    pointer,
                    Some(on_event),
                    ptr::from_mut(&mut events).cast()
                ),
                0
            );
            assert_eq!(kd_client_initialize(pointer, 1, configuration.as_ptr()), 0);
            assert_eq!(
                kd_client_request(
                    pointer,
                    9,
                    c"sessions.list".as_ptr(),
                    [0xff, 0].as_ptr().cast()
                ),
                -1
            );
            let error = kd_last_error(pointer);
            assert!(CStr::from_ptr(error).to_str().unwrap().contains("UTF-8"));
            kd_string_free(error);
            kd_string_free(ptr::null_mut());
            let deadline = std::time::Instant::now() + Duration::from_secs(5);
            let mut initialized = false;
            while !initialized && std::time::Instant::now() < deadline {
                assert_eq!(kd_client_poll(pointer, 5), 0);
                while let Ok((thread_id, event)) = receiver.try_recv() {
                    assert_ne!(thread_id, thread::current().id());
                    if event["id"] == 1 {
                        assert!(event["result"]["device_id"].is_string());
                        initialized = true;
                    }
                }
            }
            assert!(initialized);
            assert_eq!(kd_client_shutdown(pointer, 2), 0);
            assert_eq!(kd_client_destroy(pointer), 0);
            assert!(receiver.try_iter().any(|(_, event)| event["id"] == 2
                && event["result"] == json!({})
                && event["reentry_status"] == -1));
            assert_eq!(kd_client_destroy(ptr::null_mut()), 0);
        }
    }

    #[test]
    fn owner_thread_and_queue_limits_are_checked() {
        let pointer = kd_client_create(true);
        assert!(!pointer.is_null());
        let address = pointer as usize;
        let status = thread::spawn(move || {
            // SAFETY: the handle is retained by the owner, and this invalid poll
            // is rejected before accessing thread-affine state.
            unsafe { kd_client_poll(address as *mut KdClient, 0) }
        })
        .join()
        .unwrap();
        assert_eq!(status, -1);
        unsafe {
            for id in 0..32 {
                assert_eq!(kd_client_host_stop(pointer, id), 0);
            }
            assert_eq!(kd_client_host_stop(pointer, 32), -1);
            assert_eq!(kd_client_poll(pointer, 1001), -1);
            assert_eq!(kd_client_destroy(pointer), 0);
        }
    }
}
