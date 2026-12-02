#[cfg(all(target_os = "windows", feature = "native"))]
fn main() -> anyhow::Result<()> {
    probe::run()
}

#[cfg(not(all(target_os = "windows", feature = "native")))]
fn main() -> anyhow::Result<()> {
    anyhow::bail!("capture_window requires Windows and the native feature")
}

#[cfg(all(target_os = "windows", feature = "native"))]
mod probe {
    use anyhow::{Context, Result, anyhow, bail, ensure};
    use kd_capture::{Frame, WindowCaptureProgress as Progress, WindowTarget};
    use std::{
        fs::File,
        io::BufWriter,
        path::{Path, PathBuf},
        sync::mpsc::{self, Sender},
        thread,
        time::{Duration, Instant},
    };
    use windows::{
        Win32::{
            Foundation::{HWND, LPARAM},
            UI::WindowsAndMessaging::{
                EnumWindows, GetWindowTextLengthW, GetWindowTextW, GetWindowThreadProcessId,
                IsWindowVisible,
            },
        },
        core::BOOL,
    };

    const USAGE: &str = "capture_window (--title SUBSTRING | --hwnd HANDLE) [--output FILE] [--timeout-ms MS] [--warp]";

    enum Selector {
        Title(String),
        Handle(u64),
    }

    enum Event {
        Progress(Progress),
        Done(Result<()>),
    }

    pub(super) fn run() -> Result<()> {
        let mut args = std::env::args().skip(1);
        let mut selector = None;
        let mut output = PathBuf::from("capture-window.png");
        let mut timeout = Duration::from_secs(8);
        let mut warp = false;
        while let Some(arg) = args.next() {
            match arg.as_str() {
                "-h" | "--help" => {
                    println!("{USAGE}");
                    return Ok(());
                }
                "--title" | "--hwnd" => {
                    ensure!(selector.is_none(), "{USAGE}");
                    let value = args
                        .next()
                        .with_context(|| format!("{arg} needs a value"))?;
                    selector = Some(if arg == "--title" {
                        ensure!(!value.is_empty(), "empty title substring");
                        Selector::Title(value.to_lowercase())
                    } else {
                        let handle = if let Some(hex) = value
                            .strip_prefix("0x")
                            .or_else(|| value.strip_prefix("0X"))
                        {
                            u64::from_str_radix(hex, 16)?
                        } else {
                            value.parse()?
                        };
                        ensure!(
                            handle != 0 && usize::try_from(handle).is_ok(),
                            "invalid HWND"
                        );
                        Selector::Handle(handle)
                    });
                }
                "--output" => output = PathBuf::from(args.next().context("--output needs a path")?),
                "--timeout-ms" => {
                    let ms = args.next().context("--timeout-ms needs a value")?.parse()?;
                    ensure!(ms > 0, "--timeout-ms must be positive");
                    timeout = Duration::from_millis(ms);
                }
                "--warp" => warp = true,
                _ => bail!("{USAGE}"),
            }
        }
        let selector = selector.context(USAGE)?;
        let (tx, rx) = mpsc::channel();
        // The main thread owns the deadline and can exit even when a native
        // call on this worker cannot be interrupted.
        thread::Builder::new()
            .name("capture.window.diagnostic".into())
            .spawn(move || {
                let result = (|| {
                    let window = step(&tx, "Find window", || find_window(selector))?;
                    println!("HWND 0x{:x}, PID {}", window.id, window.owner_pid);
                    let frame = kd_capture::windows_first_window_frame(window, warp, |progress| {
                        let _ = tx.send(Event::Progress(progress));
                    })?;
                    step(&tx, "Write PNG", || save_png(&frame, &output))?;
                    println!(
                        "Saved {} x {} to {}",
                        frame.width,
                        frame.height,
                        output.display()
                    );
                    Ok(())
                })();
                let _ = tx.send(Event::Done(result));
            })?;
        let mut current = "Start diagnostic worker";
        let mut started = Instant::now();
        loop {
            let notice = rx
                .recv_timeout(timeout.saturating_sub(started.elapsed()))
                .map_err(|error| match error {
                    mpsc::RecvTimeoutError::Timeout => {
                        anyhow!("timed out in {current} after {} ms", timeout.as_millis())
                    }
                    mpsc::RecvTimeoutError::Disconnected => {
                        anyhow!("worker exited during {current}")
                    }
                })?;
            match notice {
                Event::Progress(Progress::Started { step }) => {
                    current = step;
                    started = Instant::now();
                    println!("{step}...");
                }
                Event::Progress(Progress::Finished {
                    step,
                    elapsed,
                    success,
                }) => {
                    ensure!(
                        elapsed <= timeout,
                        "timed out in {step} after {} ms",
                        timeout.as_millis()
                    );
                    let result = if success { "ok" } else { "failed" };
                    println!(
                        "{step}: {result} ({:.2} ms)",
                        elapsed.as_secs_f64() * 1000.0
                    );
                }
                Event::Done(result) => return result,
            }
        }
    }

    fn step<T>(
        tx: &Sender<Event>,
        step: &'static str,
        work: impl FnOnce() -> Result<T>,
    ) -> Result<T> {
        let started = Instant::now();
        let _ = tx.send(Event::Progress(Progress::Started { step }));
        let result = work();
        let _ = tx.send(Event::Progress(Progress::Finished {
            step,
            elapsed: started.elapsed(),
            success: result.is_ok(),
        }));
        result
    }

    struct Search {
        title: String,
        matches: Vec<(u64, String)>,
    }

    unsafe extern "system" fn window_title(hwnd: HWND, data: LPARAM) -> BOOL {
        // SAFETY: The synchronous caller owns this Search and EnumWindows supplies an HWND.
        unsafe {
            if IsWindowVisible(hwnd).as_bool() {
                let length = GetWindowTextLengthW(hwnd).clamp(0, 32_767) as usize;
                let mut buffer = vec![0; length + 1];
                let length = GetWindowTextW(hwnd, &mut buffer).max(0) as usize;
                let title = String::from_utf16_lossy(&buffer[..length]);
                let search = &mut *(data.0 as *mut Search);
                if title.to_lowercase().contains(&search.title) {
                    search.matches.push((hwnd.0 as usize as u64, title));
                }
            }
        }
        true.into()
    }

    fn find_window(selector: Selector) -> Result<WindowTarget> {
        let id = match selector {
            Selector::Handle(id) => id,
            Selector::Title(title) => {
                let mut search = Search {
                    title,
                    matches: Vec::new(),
                };
                // SAFETY: The pointer stays valid until EnumWindows returns.
                unsafe {
                    EnumWindows(
                        Some(window_title),
                        LPARAM(&mut search as *mut Search as isize),
                    )
                }?;
                match search.matches.as_slice() {
                    [(id, _)] => *id,
                    [] => bail!("no visible window has the requested title"),
                    matches => {
                        for (id, title) in matches {
                            eprintln!("0x{id:x}  {title}");
                        }
                        bail!("multiple windows matched, select one with --hwnd");
                    }
                }
            }
        };
        let hwnd = HWND(id as usize as *mut _);
        let mut owner_pid = 0;
        // SAFETY: Windows validates HWND and owner_pid points to writable storage.
        let thread = unsafe { GetWindowThreadProcessId(hwnd, Some(&mut owner_pid)) };
        ensure!(
            thread != 0 && owner_pid != 0,
            "invalid or closed HWND 0x{id:x}"
        );
        Ok(WindowTarget { id, owner_pid })
    }

    fn save_png(frame: &Frame, path: &Path) -> Result<()> {
        let pixels = frame.to_rgba()?;
        let file = BufWriter::new(File::create(path)?);
        let mut encoder = png::Encoder::new(file, frame.width, frame.height);
        encoder.set_color(png::ColorType::Rgba);
        encoder.set_depth(png::BitDepth::Eight);
        let mut writer = encoder.write_header()?;
        writer.write_image_data(&pixels)?;
        writer.finish()?;
        Ok(())
    }
}
