use std::{
    fs::{self, File, OpenOptions},
    io::{self, Write},
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicU64, Ordering},
        mpsc as sync_mpsc,
    },
    thread,
    time::{Duration, Instant},
};

use tokio::sync::mpsc::{self, error::TrySendError};
use tracing_subscriber::fmt::MakeWriter;

const QUEUE_CAPACITY: usize = 1024;
const SHUTDOWN_FLUSH_TIMEOUT: Duration = Duration::from_millis(250);
const PANIC_FLUSH_TIMEOUT: Duration = Duration::from_millis(50);

static LOG: OnceLock<Option<LogQueue>> = OnceLock::new();

#[cfg(target_os = "android")]
static ANDROID_DEBUGGABLE: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

#[cfg(target_os = "android")]
pub(super) fn set_android_debuggable(debuggable: bool) {
    ANDROID_DEBUGGABLE.store(debuggable, Ordering::Relaxed);
}

pub(super) fn initialize() {
    LOG.get_or_init(|| {
        let queue = LogQueue::spawn(
            QUEUE_CAPACITY,
            LogOutput {
                file: None,
                stderr: debug_stderr(),
            },
        )
        .ok();
        let _ = tracing_subscriber::fmt()
            .with_env_filter(tracing_subscriber::EnvFilter::try_from_default_env()
                    // Self-signed servers fall back to the identity binding after the
                    // platform verifier rejects them; its error is expected there.
                    .unwrap_or_else(|_| {
                        "info,quinn=warn,quinn_udp=warn,rustls_platform_verifier=off".into()
                    }))
            .with_ansi(false)
            .log_internal_errors(false)
            .with_writer(LogWriters(queue.clone()))
            .try_init();
        std::panic::set_hook(Box::new(|info| {
            // The default hook can block on stderr even during unwinding.
            if let Some(queue) = LOG.get().and_then(Option::as_ref) {
                queue.write_line(format!("ERROR native core panicked: {info}\n").as_bytes());
                queue.flush(PANIC_FLUSH_TIMEOUT);
            }
        }));
        queue
    });
}

pub(super) fn set_directory(directory: &str) {
    if let Some(queue) = LOG.get().and_then(Option::as_ref) {
        queue.set_directory(PathBuf::from(directory));
    }
}

pub(super) fn flush_on_shutdown() {
    if let Some(queue) = LOG.get().and_then(Option::as_ref) {
        queue.flush(SHUTDOWN_FLUSH_TIMEOUT);
    }
}

fn debug_stderr() -> bool {
    #[cfg(windows)]
    if let Some(debug) = std::env::var_os("KD_FLUTTER_DEBUG_STDERR") {
        // The runner builds the native library with Cargo's release profile in every mode.
        return debug == "1";
    }
    #[cfg(target_os = "ios")]
    if let Some(configuration) = option_env!("CONFIGURATION") {
        // The Xcode phase uses the same Cargo profile for all configurations.
        return configuration == "Debug";
    }
    cfg!(any(debug_assertions, target_os = "android"))
}

struct LogWriters(Option<LogQueue>);

struct LogWriter<'a> {
    queue: Option<&'a LogQueue>,
    #[cfg(target_os = "android")]
    log_codec: bool,
}

impl<'a> MakeWriter<'a> for LogWriters {
    type Writer = LogWriter<'a>;

    fn make_writer(&'a self) -> Self::Writer {
        LogWriter {
            queue: self.0.as_ref(),
            #[cfg(target_os = "android")]
            log_codec: false,
        }
    }

    #[cfg(target_os = "android")]
    fn make_writer_for(&'a self, metadata: &tracing::Metadata<'_>) -> Self::Writer {
        LogWriter {
            log_codec: metadata.target() == "kd_codec",
            ..self.make_writer()
        }
    }
}

#[cfg(target_os = "android")]
#[link(name = "log")]
unsafe extern "C" {
    fn __android_log_write(
        priority: std::ffi::c_int,
        tag: *const std::ffi::c_char,
        text: *const std::ffi::c_char,
    ) -> std::ffi::c_int;
}

impl Write for LogWriter<'_> {
    fn write(&mut self, line: &[u8]) -> io::Result<usize> {
        #[cfg(target_os = "android")]
        if self.log_codec
            && let Ok(line) = std::ffi::CString::new(line.strip_suffix(b"\n").unwrap_or(line))
        {
            // SAFETY: both C strings are valid for the duration of the Android log call.
            unsafe { __android_log_write(4, c"KdCodec".as_ptr(), line.as_ptr()) };
        }
        if let Some(queue) = self.queue {
            queue.write_line(line);
        }
        Ok(line.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

enum Message {
    Line(Vec<u8>),
    Wake,
    Flush(sync_mpsc::SyncSender<()>),
}

#[derive(Default)]
struct LogState {
    dropped: AtomicU64,
    directory: Mutex<Option<PathBuf>>,
}

#[derive(Clone)]
struct LogQueue {
    sender: mpsc::Sender<Message>,
    state: Arc<LogState>,
}

impl LogQueue {
    fn spawn(capacity: usize, output: LogOutput) -> io::Result<Self> {
        let (sender, receiver) = mpsc::channel(capacity);
        let state = Arc::new(LogState::default());
        let worker_state = state.clone();
        thread::Builder::new()
            .name("diagnostic-log".into())
            .spawn(move || run(receiver, &worker_state, output))?;
        Ok(Self { sender, state })
    }

    fn write_line(&self, line: &[u8]) {
        match self.sender.try_reserve() {
            Ok(permit) => permit.send(Message::Line(line.to_vec())),
            Err(TrySendError::Full(())) => {
                self.state.dropped.fetch_add(1, Ordering::Relaxed);
            }
            Err(TrySendError::Closed(())) => {}
        }
    }

    fn set_directory(&self, directory: PathBuf) {
        *self
            .state
            .directory
            .lock()
            .unwrap_or_else(|e| e.into_inner()) = Some(directory);
        // If the queue is full, the worker already has a message to wake it.
        let _ = self.sender.try_send(Message::Wake);
    }

    fn flush(&self, timeout: Duration) -> bool {
        let deadline = Instant::now() + timeout;
        let (done, completed) = sync_mpsc::sync_channel(1);
        let mut message = Message::Flush(done);
        loop {
            match self.sender.try_send(message) {
                Ok(()) => {
                    return completed
                        .recv_timeout(deadline.saturating_duration_since(Instant::now()))
                        .is_ok();
                }
                Err(TrySendError::Closed(_)) => return false,
                Err(TrySendError::Full(pending)) => message = pending,
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return false;
            }
            thread::sleep(remaining.min(Duration::from_millis(1)));
        }
    }
}

struct LogOutput {
    file: Option<Box<dyn Write + Send>>,
    stderr: bool,
}

impl LogOutput {
    fn stderr_enabled(&self) -> bool {
        #[cfg(target_os = "android")]
        if !ANDROID_DEBUGGABLE.load(Ordering::Relaxed) {
            return false;
        }
        self.stderr
    }

    fn write_line(&mut self, line: &[u8]) -> bool {
        let file_written = self
            .file
            .as_mut()
            .is_some_and(|file| file.write_all(line).is_ok());
        let stderr_written = self.stderr_enabled() && io::stderr().write_all(line).is_ok();
        file_written || stderr_written
    }

    fn flush(&mut self) {
        if let Some(file) = &mut self.file {
            let _ = file.flush();
        }
        if self.stderr_enabled() {
            let _ = io::stderr().flush();
        }
    }
}

fn run(mut receiver: mpsc::Receiver<Message>, state: &LogState, mut output: LogOutput) {
    while let Some(message) = receiver.blocking_recv() {
        let directory = state
            .directory
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take();
        if let Some(directory) = directory
            && let Ok(file) = open_log(&directory)
        {
            output.file = Some(Box::new(file));
        }

        let dropped = state.dropped.swap(0, Ordering::Relaxed);
        if dropped != 0
            && !output.write_line(
                format!("WARN diagnostic log queue full, dropped {dropped} lines\n").as_bytes(),
            )
        {
            state.dropped.fetch_add(dropped, Ordering::Relaxed);
        }

        match message {
            Message::Line(line) => {
                output.write_line(&line);
            }
            Message::Wake => {}
            Message::Flush(done) => {
                output.flush();
                let _ = done.try_send(());
            }
        }
    }
    output.flush();
}

fn open_log(directory: &Path) -> io::Result<File> {
    let dir = directory.join("logs");
    fs::create_dir_all(&dir)?;
    let path = dir.join("kubedesk.log");
    if fs::metadata(&path).is_ok_and(|m| m.len() > 8 * 1024 * 1024) {
        let _ = fs::rename(&path, dir.join("kubedesk.log.1"));
    }
    OpenOptions::new().create(true).append(true).open(path)
}

#[cfg(test)]
mod tests {
    use super::*;

    const TEST_TIMEOUT: Duration = Duration::from_secs(5);

    #[derive(Clone, Default)]
    struct RecordedLog(Arc<Mutex<Vec<u8>>>);

    impl Write for RecordedLog {
        fn write(&mut self, line: &[u8]) -> io::Result<usize> {
            self.0.lock().unwrap().write(line)
        }

        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    struct BlockedFile {
        entered: Option<sync_mpsc::Sender<()>>,
        resume: sync_mpsc::Receiver<()>,
        log: RecordedLog,
    }

    impl Write for BlockedFile {
        fn write(&mut self, line: &[u8]) -> io::Result<usize> {
            if let Some(entered) = self.entered.take() {
                entered.send(()).unwrap();
                let _ = self.resume.recv();
            }
            self.log.write(line)
        }

        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    fn file_queue(capacity: usize, writer: impl Write + Send + 'static) -> LogQueue {
        LogQueue::spawn(
            capacity,
            LogOutput {
                file: Some(Box::new(writer)),
                stderr: false,
            },
        )
        .unwrap()
    }

    #[test]
    fn blocked_writer_drops_lines_and_reports_the_count_on_recovery() {
        let (entered, blocked) = sync_mpsc::channel();
        let (resume, wait) = sync_mpsc::channel();
        let log = RecordedLog::default();
        let queue = file_queue(
            2,
            BlockedFile {
                entered: Some(entered),
                resume: wait,
                log: log.clone(),
            },
        );
        let (burst, start_burst) = sync_mpsc::channel();
        let (finished, written) = sync_mpsc::channel();
        let writer_queue = queue.clone();
        let producer = thread::spawn(move || {
            let writers = LogWriters(Some(writer_queue));
            let mut writer = writers.make_writer();
            writer.write_all(b"in flight\n").unwrap();
            start_burst.recv().unwrap();
            for line in [
                "queued 1\n",
                "queued 2\n",
                "lost 1\n",
                "lost 2\n",
                "lost 3\n",
            ] {
                writer.write_all(line.as_bytes()).unwrap();
            }
            let _ = finished.send(());
        });
        blocked.recv_timeout(TEST_TIMEOUT).unwrap();
        burst.send(()).unwrap();
        written.recv_timeout(TEST_TIMEOUT).unwrap();
        producer.join().unwrap();
        assert_eq!(queue.state.dropped.load(Ordering::Relaxed), 3);

        let (flush_done, flush_result) = sync_mpsc::channel();
        let flush_queue = queue.clone();
        thread::spawn(move || {
            let _ = flush_done.send(flush_queue.flush(PANIC_FLUSH_TIMEOUT));
        });
        assert!(!flush_result.recv_timeout(TEST_TIMEOUT).unwrap());

        resume.send(()).unwrap();
        assert!(queue.flush(TEST_TIMEOUT));
        assert_eq!(queue.state.dropped.load(Ordering::Relaxed), 0);
        assert_eq!(
            log.0.lock().unwrap().as_slice(),
            b"in flight\nWARN diagnostic log queue full, dropped 3 lines\nqueued 1\nqueued 2\n",
        );
    }

    #[test]
    fn shutdown_flushes_buffered_lines() {
        let log = RecordedLog::default();
        let queue = file_queue(2, io::BufWriter::new(log.clone()));
        queue.write_line(b"first\n");
        queue.write_line(b"second\n");
        assert!(log.0.lock().unwrap().is_empty());
        assert!(queue.flush(SHUTDOWN_FLUSH_TIMEOUT));
        assert_eq!(log.0.lock().unwrap().as_slice(), b"first\nsecond\n");
    }

    #[test]
    fn opens_and_rotates_the_log_when_the_queue_is_full() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("logs/kubedesk.log");
        fs::create_dir(path.parent().unwrap()).unwrap();
        let old_size = 8 * 1024 * 1024 + 1;
        File::create(&path).unwrap().set_len(old_size).unwrap();

        let (entered, blocked) = sync_mpsc::channel();
        let (resume, wait) = sync_mpsc::channel();
        let queue = file_queue(
            1,
            BlockedFile {
                entered: Some(entered),
                resume: wait,
                log: RecordedLog::default(),
            },
        );
        queue.write_line(b"previous destination\n");
        blocked.recv_timeout(TEST_TIMEOUT).unwrap();
        queue.write_line(b"new destination\n");
        queue.set_directory(directory.path().to_path_buf());
        resume.send(()).unwrap();
        assert!(queue.flush(TEST_TIMEOUT));
        assert_eq!(fs::read(&path).unwrap(), b"new destination\n");
        assert_eq!(
            fs::metadata(path.with_extension("log.1")).unwrap().len(),
            old_size
        );
    }
}
