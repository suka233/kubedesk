//! Keeps logind from suspending or idling the desktop during a remote session.

use std::{
    sync::{Arc, Weak},
    time::Duration,
};

use ashpd::zbus::{self, Connection, zvariant::OwnedFd};
use tokio::{sync::Mutex, time::timeout};

static ACTIVE: Mutex<Weak<SleepInhibitor>> = Mutex::const_new(Weak::new());

/// A logind block inhibitor shared by the active host sessions in this process.
#[must_use]
pub struct SleepInhibitor {
    _fd: OwnedFd,
}

impl SleepInhibitor {
    /// Holds sleep and idle inhibition until the last handle is dropped.
    pub async fn acquire() -> Option<Arc<Self>> {
        match timeout(
            Duration::from_secs(2),
            share(&ACTIVE, async {
                Self::request(&Connection::system().await?).await
            }),
        )
        .await
        {
            Ok(Ok(inhibitor)) => Some(inhibitor),
            Ok(Err(error)) => {
                tracing::debug!(%error, "could not inhibit sleep through logind");
                None
            }
            Err(_) => {
                tracing::debug!("logind sleep inhibition timed out");
                None
            }
        }
    }

    async fn request(bus: &Connection) -> zbus::Result<Self> {
        let response = bus
            .call_method(
                Some("org.freedesktop.login1"),
                "/org/freedesktop/login1",
                Some("org.freedesktop.login1.Manager"),
                "Inhibit",
                &(
                    "sleep:idle",
                    "KubeDesk",
                    "Remote desktop session is active",
                    "block",
                ),
            )
            .await?;
        Ok(Self {
            _fd: response.body().deserialize()?,
        })
    }
}

async fn share(
    active: &Mutex<Weak<SleepInhibitor>>,
    acquire: impl Future<Output = zbus::Result<SleepInhibitor>>,
) -> zbus::Result<Arc<SleepInhibitor>> {
    let mut active = active.lock().await;
    if let Some(inhibitor) = active.upgrade() {
        return Ok(inhibitor);
    }
    let inhibitor = Arc::new(acquire.await?);
    *active = Arc::downgrade(&inhibitor);
    Ok(inhibitor)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{io::Read, os::unix::net::UnixStream};

    #[tokio::test]
    async fn inhibitor_fd_is_shared_and_closed_after_the_last_connection() {
        let active = Mutex::new(Weak::new());
        let (mut logind, fd) = UnixStream::pair().unwrap();
        logind.set_nonblocking(true).unwrap();
        let first = share(&active, async {
            Ok(SleepInhibitor {
                _fd: std::os::fd::OwnedFd::from(fd).into(),
            })
        })
        .await
        .unwrap();
        let second = share(&active, async { panic!("already inhibited") })
            .await
            .unwrap();
        drop(first);
        let mut byte = [0];
        assert_eq!(
            logind.read(&mut byte).unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock
        );
        drop(second);
        assert_eq!(logind.read(&mut byte).unwrap(), 0);
    }
}
