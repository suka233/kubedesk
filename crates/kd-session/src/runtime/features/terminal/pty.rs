use portable_pty::{CommandBuilder, MasterPty, PtySize};
use std::io::{self, Read, Write};

pub struct SpawnedPty {
    pub process: PtyProcess,
    pub reader: Box<dyn Read + Send>,
    pub writer: Box<dyn Write + Send>,
}

pub fn spawn(command: CommandBuilder, dimensions: PtySize) -> io::Result<SpawnedPty> {
    let pair = portable_pty::native_pty_system()
        .openpty(dimensions)
        .map_err(io::Error::other)?;
    let child = pair
        .slave
        .spawn_command(command)
        .map_err(io::Error::other)?;
    // On Windows the backend already closes the pipe ends passed to ConPTY
    // and installs PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE when spawning the child.
    drop(pair.slave);
    let process = PtyProcess {
        master: Some(pair.master),
        child: Some(child),
        reaped: false,
    };
    let master = process.master.as_ref().expect("open PTY");
    let reader = master.try_clone_reader().map_err(io::Error::other)?;
    let writer = master.take_writer().map_err(io::Error::other)?;
    Ok(SpawnedPty {
        process,
        reader,
        writer,
    })
}

pub struct PtyProcess {
    master: Option<Box<dyn MasterPty + Send>>,
    child: Option<Box<dyn portable_pty::Child + Send + Sync>>,
    reaped: bool,
}

impl PtyProcess {
    pub fn poll_exit(&mut self) -> io::Result<Option<i32>> {
        let status = self.child.as_mut().expect("owned PTY child").try_wait()?;
        if status.is_some() {
            self.reaped = true;
            // EOF can depend on ClosePseudoConsole. Close it on another thread
            // while the reader keeps draining its final frame, including on Win10.
            if let Some(master) = self.master.take() {
                std::thread::spawn(move || drop(master));
            }
        }
        Ok(status.map(|status| status.exit_code() as i32))
    }

    pub fn resize(&self, dimensions: PtySize) -> io::Result<()> {
        if let Some(master) = &self.master {
            master.resize(dimensions).map_err(io::Error::other)?;
        }
        Ok(())
    }
}

impl Drop for PtyProcess {
    fn drop(&mut self) {
        let master = self.master.take();
        let child = self.child.take();
        let reaped = self.reaped;
        // Neither process cleanup nor ClosePseudoConsole may block the async
        // executor. On cancellation the output receiver drops and unblocks reads.
        std::thread::spawn(move || {
            if let Some(mut child) = child
                && !reaped
                && !matches!(child.try_wait(), Ok(Some(_)))
            {
                #[cfg(unix)]
                if let Some(pid) = child.process_id().and_then(|pid| i32::try_from(pid).ok()) {
                    let _ = nix::sys::signal::killpg(
                        nix::unistd::Pid::from_raw(pid),
                        nix::sys::signal::Signal::SIGKILL,
                    );
                }
                let _ = child.kill();
                let _ = child.wait();
            }
            drop(master);
        });
    }
}

/// Handles only the first ConPTY cursor-inheritance query. Application queries
/// after startup are left intact for the controller's terminal emulator.
pub struct StartupCursor {
    waiting: bool,
    pending: Vec<u8>,
}

impl StartupCursor {
    pub fn new() -> Self {
        Self {
            waiting: cfg!(windows),
            pending: Vec::new(),
        }
    }

    pub fn ready(&self) -> bool {
        !self.waiting
    }

    pub fn filter(&mut self, bytes: &[u8]) -> (Vec<u8>, bool) {
        if !self.waiting {
            return (bytes.to_vec(), false);
        }
        const QUERY: &[u8] = b"\x1b[6n";
        self.pending.extend_from_slice(bytes);
        if let Some(offset) = self.pending.windows(QUERY.len()).position(|s| s == QUERY) {
            self.pending.drain(offset..offset + QUERY.len());
            self.waiting = false;
            return (std::mem::take(&mut self.pending), true);
        }
        let keep = (1..QUERY.len())
            .rev()
            .find(|n| self.pending.ends_with(&QUERY[..*n]))
            .unwrap_or(0);
        let length = self.pending.len() - keep;
        (self.pending.drain(..length).collect(), false)
    }

    pub fn finish(&mut self) -> Vec<u8> {
        std::mem::take(&mut self.pending)
    }
}

#[cfg(test)]
mod tests {
    use super::StartupCursor;

    #[test]
    fn cursor_query_is_consumed_once_at_every_split_and_other_bytes_survive() {
        let bytes = b"prefix\x1b[6nsuffix\x1b[6n";
        for split in 0..=bytes.len() {
            let mut cursor = StartupCursor {
                waiting: true,
                pending: Vec::new(),
            };
            let (mut data, first) = cursor.filter(&bytes[..split]);
            let (tail, second) = cursor.filter(&bytes[split..]);
            data.extend(tail);
            data.extend(cursor.finish());
            assert_eq!(data, b"prefixsuffix\x1b[6n");
            assert_eq!(u8::from(first) + u8::from(second), 1);
            assert!(cursor.ready());
        }
        let mut cursor = StartupCursor {
            waiting: true,
            pending: Vec::new(),
        };
        let (mut data, reply) = cursor.filter(b"other\x1b[");
        assert!(!reply);
        data.extend(cursor.finish());
        assert_eq!(data, b"other\x1b[");
    }
}
