use crate::{CaptureError, FrameReceiver, FrameSender, Result, frame_channel};
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc,
    },
    thread::{self, JoinHandle},
    time::Duration,
};

const STOP_TIMEOUT: Duration = Duration::from_millis(250);

pub(crate) struct Worker {
    stop: Arc<AtomicBool>,
    done: mpsc::Receiver<()>,
    handle: JoinHandle<()>,
}

impl Worker {
    pub(crate) fn spawn(
        run: impl FnOnce(Arc<AtomicBool>, FrameSender, mpsc::SyncSender<Result<()>>) + Send + 'static,
    ) -> Result<(Self, FrameReceiver, mpsc::Receiver<Result<()>>)> {
        let stop = Arc::new(AtomicBool::new(false));
        let stopped = stop.clone();
        let (sender, frames) = frame_channel();
        let (ready, started) = mpsc::sync_channel(1);
        let (finish, done) = mpsc::sync_channel(1);
        let handle = thread::Builder::new()
            .name("capture.frames".into())
            .spawn(move || {
                run(stopped, sender, ready);
                let _ = finish.send(());
            })
            .map_err(|error| CaptureError::Platform(error.to_string()))?;
        Ok((Self { stop, done, handle }, frames, started))
    }

    pub(crate) fn stop(self) -> Result<Option<JoinHandle<()>>> {
        self.stop.store(true, Ordering::Release);
        self.handle.thread().unpark();
        match self.done.recv_timeout(STOP_TIMEOUT) {
            Ok(()) => Ok(None),
            Err(mpsc::RecvTimeoutError::Disconnected) => {
                Err(CaptureError::Platform("capture worker panicked".into()))
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {
                tracing::warn!(?STOP_TIMEOUT, "capture worker still running after stop");
                Ok(Some(self.handle))
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stopping_a_stuck_startup_does_not_wait_for_its_thread() {
        let (entered, wait_for_entry) = mpsc::channel();
        let (release, wait_for_release) = mpsc::channel();
        let (worker, _frames, startup) = Worker::spawn(move |stop, _, _ready| {
            entered.send(()).unwrap();
            wait_for_release.recv().unwrap();
            assert!(stop.load(Ordering::Acquire));
        })
        .unwrap();
        wait_for_entry.recv_timeout(Duration::from_secs(5)).unwrap();
        assert!(matches!(
            startup.recv_timeout(Duration::from_millis(10)),
            Err(mpsc::RecvTimeoutError::Timeout)
        ));
        let (stopped, wait_for_stop) = mpsc::sync_channel(1);
        thread::spawn(move || {
            let _ = stopped.send(worker.stop());
        });
        let previous = wait_for_stop
            .recv_timeout(Duration::from_secs(5))
            .expect("stop returned while startup was blocked")
            .unwrap()
            .expect("stalled worker was detached");
        let (replacement, _frames, startup) = Worker::spawn(|_, _, ready| {
            ready.send(Ok(())).unwrap();
        })
        .unwrap();
        startup
            .recv_timeout(Duration::from_secs(5))
            .unwrap()
            .unwrap();
        assert!(replacement.stop().unwrap().is_none());
        release.send(()).unwrap();
        previous.join().unwrap();
    }
}
