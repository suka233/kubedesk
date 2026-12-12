use std::{thread, time::Duration};

use futures::future::BoxFuture;
use kd_codec::{CodecKind, Error, Result};
use tokio::{
    sync::{mpsc, oneshot},
    time::Instant,
};

pub(super) const CODEC_TIMEOUT: Duration = Duration::from_secs(2);
// Software codecs always return; a slow frame on a busy host must not end the
// stream. The bound only catches a worker that has stopped making progress.
const SOFTWARE_CODEC_TIMEOUT: Duration = Duration::from_secs(10);

pub(super) fn uses_media_foundation(kind: CodecKind) -> bool {
    cfg!(windows) && matches!(kind, CodecKind::H264 | CodecKind::H265 | CodecKind::Av1)
}

/// Media Foundation transforms can stall indefinitely; software codecs only slow down.
pub(super) fn codec_timeout(kind: CodecKind) -> Duration {
    if uses_media_foundation(kind) {
        CODEC_TIMEOUT
    } else {
        SOFTWARE_CODEC_TIMEOUT
    }
}

#[cfg(any(windows, test))]
pub(super) async fn initialize_on_worker<T: Send + 'static>(
    operation: &'static str,
    timeout: Duration,
    initialize: impl FnOnce() -> Result<T> + Send + 'static,
) -> Result<T> {
    let deadline = Instant::now() + timeout;
    let (ready, initialized) = oneshot::channel();
    // A driver can keep the initializer blocked even after the caller times out.
    // The detached thread is independent of the runtime and its shutdown.
    thread::Builder::new()
        .name("initialize-video-encoder".into())
        .spawn(move || {
            let _ = ready.send(initialize());
        })
        .map_err(|error| Error::Codec {
            operation,
            message: error.to_string(),
        })?;
    reply(operation, deadline, initialized).await?
}

type Job<T> = Box<dyn FnOnce(&mut T) + Send>;

pub(super) enum SessionCodec<T> {
    Inline(T),
    // Dropping the sender never waits for the codec call or its destructor.
    Worker(mpsc::UnboundedSender<Job<T>>, Duration),
}

impl<T: Send + 'static> SessionCodec<T> {
    pub(super) async fn start<M: Send + 'static>(
        operation: &'static str,
        timeout: Duration,
        initialize: impl FnOnce() -> Result<(T, M)> + Send + 'static,
    ) -> Result<(Self, M)> {
        let (sender, mut jobs) = mpsc::unbounded_channel::<Job<T>>();
        let (ready, initialized) = oneshot::channel();
        thread::Builder::new()
            .name("session-video-codec".into())
            .spawn(move || {
                let (mut codec, metadata) = match initialize() {
                    Ok(value) => value,
                    Err(error) => {
                        let _ = ready.send(Err(error));
                        return;
                    }
                };
                if ready.send(Ok(metadata)).is_err() {
                    return;
                }
                while let Some(job) = jobs.blocking_recv() {
                    job(&mut codec);
                }
            })
            .map_err(|error| Error::Codec {
                operation,
                message: error.to_string(),
            })?;

        let metadata = reply(operation, Instant::now() + timeout, initialized).await??;
        Ok((Self::Worker(sender, timeout), metadata))
    }

    pub(super) async fn call<R: Send + 'static>(
        &mut self,
        operation: &'static str,
        call: impl FnOnce(&mut T) -> R + Send + 'static,
    ) -> Result<R> {
        self.submit(operation, call).await
    }

    // The reply owns its deadline and can be polled alongside session I/O.
    pub(super) fn submit<R: Send + 'static>(
        &mut self,
        operation: &'static str,
        call: impl FnOnce(&mut T) -> R + Send + 'static,
    ) -> BoxFuture<'static, Result<R>> {
        let (sender, timeout) = match self {
            Self::Inline(codec) => return Box::pin(std::future::ready(Ok(call(codec)))),
            Self::Worker(sender, timeout) => (sender, *timeout),
        };
        let deadline = Instant::now() + timeout;
        let (result, response) = oneshot::channel();
        if sender
            .send(Box::new(move |codec| {
                if !result.is_closed() {
                    let _ = result.send(call(codec));
                }
            }))
            .is_err()
        {
            return Box::pin(std::future::ready(Err(disconnected(operation))));
        }
        Box::pin(reply(operation, deadline, response))
    }
}

async fn reply<T>(
    operation: &'static str,
    deadline: Instant,
    response: oneshot::Receiver<T>,
) -> Result<T> {
    tokio::time::timeout_at(deadline, response)
        .await
        .map_err(|_| Error::WorkerTimedOut { operation })?
        .map_err(|_| disconnected(operation))
}

fn disconnected(operation: &'static str) -> Error {
    Error::Codec {
        operation,
        message: "codec worker stopped".into(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test(flavor = "current_thread")]
    async fn stalled_encoder_start_does_not_block_other_work() {
        let (started, entered) = oneshot::channel();
        let (release, stalled) = std::sync::mpsc::channel();
        let mut first = Box::pin(initialize_on_worker(
            "initialize first encoder",
            CODEC_TIMEOUT,
            move || {
                let _ = started.send(());
                let _ = stalled.recv();
                Ok(1)
            },
        ));
        assert!(futures::poll!(&mut first).is_pending());
        entered.await.unwrap();

        assert_eq!(
            initialize_on_worker("initialize second encoder", CODEC_TIMEOUT, || Ok(2))
                .await
                .unwrap(),
            2,
        );
        assert!(futures::poll!(&mut first).is_pending());
        tokio::time::pause();
        tokio::time::advance(CODEC_TIMEOUT).await;
        assert!(matches!(
            first.await,
            Err(Error::WorkerTimedOut {
                operation: "initialize first encoder"
            })
        ));
        release.send(()).unwrap();
    }

    #[tokio::test]
    async fn pending_call_keeps_its_deadline_and_does_not_join_on_drop() {
        let (mut codec, ()) = SessionCodec::start("initialize", CODEC_TIMEOUT, || Ok(((), ())))
            .await
            .unwrap();
        tokio::time::pause();
        let (started, entered) = oneshot::channel();
        let (release, blocked) = std::sync::mpsc::channel();
        let mut reply = codec.submit("encode", move |_| {
            let _ = started.send(());
            let _ = blocked.recv();
        });
        entered.await.unwrap();
        assert!(futures::poll!(&mut reply).is_pending());
        tokio::time::advance(CODEC_TIMEOUT).await;
        assert!(matches!(
            reply.await,
            Err(Error::WorkerTimedOut {
                operation: "encode"
            })
        ));
        drop(codec);
        release.send(()).unwrap();
    }

    #[tokio::test]
    async fn slow_software_encode_outlives_the_media_foundation_deadline() {
        assert_eq!(codec_timeout(CodecKind::Vp9), SOFTWARE_CODEC_TIMEOUT);
        let (mut codec, ()) =
            SessionCodec::start("initialize", codec_timeout(CodecKind::Vp9), || Ok(((), ())))
                .await
                .unwrap();
        tokio::time::pause();
        let (started, entered) = oneshot::channel();
        let (release, blocked) = std::sync::mpsc::channel();
        let mut reply = codec.submit("encode", move |_| {
            let _ = started.send(());
            let _ = blocked.recv();
            7
        });
        entered.await.unwrap();
        tokio::time::advance(CODEC_TIMEOUT * 2).await;
        assert!(futures::poll!(&mut reply).is_pending());
        // Resume the clock while the native worker finishes and sends its reply.
        tokio::time::resume();
        release.send(()).unwrap();
        assert_eq!(reply.await.unwrap(), 7);
    }
}
