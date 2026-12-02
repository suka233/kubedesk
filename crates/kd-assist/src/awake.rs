//! Process-owned sleep inhibition, released on drop or process exit.
#[cfg(not(target_os = "macos"))]
use crate::Error;
use crate::Result;

/// Prevents idle system and display sleep while held.
pub struct KeepAwake {
    #[cfg(target_os = "macos")]
    child: std::process::Child,
    #[cfg(windows)]
    stop: Option<std::sync::mpsc::Sender<()>>,
    #[cfg(windows)]
    thread: Option<std::thread::JoinHandle<()>>,
}

impl KeepAwake {
    /// Acquires a native process-lifetime inhibitor.
    pub fn acquire() -> Result<Self> {
        #[cfg(target_os = "macos")]
        {
            let child = std::process::Command::new("/usr/bin/caffeinate")
                .args(["-d", "-i", "-w", &std::process::id().to_string()])
                .stdin(std::process::Stdio::null())
                .stdout(std::process::Stdio::null())
                .stderr(std::process::Stdio::null())
                .spawn()?;
            Ok(Self { child })
        }
        #[cfg(windows)]
        {
            let (stop, receiver) = std::sync::mpsc::channel();
            let (ready, result) = std::sync::mpsc::sync_channel(1);
            let thread = std::thread::spawn(move || {
                // SAFETY: The flags are documented execution-state constants. Both
                // acquisition and release happen on this dedicated thread.
                let state = unsafe { SetThreadExecutionState(0x80000003) };
                let _ = ready.send(state != 0);
                if state != 0 {
                    let _ = receiver.recv();
                    unsafe {
                        SetThreadExecutionState(0x80000000);
                    }
                }
            });
            if !result.recv().unwrap_or(false) {
                let _ = thread.join();
                return Err(Error::Platform("sleep inhibition failed".into()));
            }
            Ok(Self {
                stop: Some(stop),
                thread: Some(thread),
            })
        }
        #[cfg(not(any(windows, target_os = "macos")))]
        {
            Err(Error::Unsupported("idle sleep inhibition"))
        }
    }
}

impl Drop for KeepAwake {
    fn drop(&mut self) {
        #[cfg(target_os = "macos")]
        {
            let _ = self.child.kill();
            let _ = self.child.wait();
        }
        #[cfg(windows)]
        {
            self.stop.take();
            if let Some(thread) = self.thread.take() {
                let _ = thread.join();
            }
        }
    }
}

#[cfg(windows)]
#[link(name = "kernel32")]
unsafe extern "system" {
    fn SetThreadExecutionState(flags: u32) -> u32;
}
