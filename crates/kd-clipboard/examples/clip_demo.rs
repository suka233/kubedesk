use anyhow::{Context, Result, bail};
use kd_clipboard::{ClipboardContent, FileContentProvider, FileProgress, LocalFiles, clipboard};
use std::{
    io::{self, Read},
    path::PathBuf,
    sync::Arc,
    thread,
    time::Duration,
};

struct SlowProvider {
    files: LocalFiles,
}
impl FileContentProvider for SlowProvider {
    fn open(&self, index: usize) -> io::Result<Box<dyn Read + Send>> {
        let entry = self.files.descriptors().get(index).ok_or_else(|| {
            io::Error::new(io::ErrorKind::InvalidInput, "file index out of range")
        })?;
        println!("fetch index={index} path={:?}", entry.path);
        thread::sleep(Duration::from_secs(1));
        self.files.open(index)
    }
    fn progress(&self, progress: FileProgress) {
        println!("{progress:?}");
    }
}

fn main() -> Result<()> {
    #[cfg(target_os = "macos")]
    {
        // AppKit delivers cross-process pasteboard promises on the main run loop.
        // Keep CLI input and blocking clipboard calls on another OS thread.
        let task = thread::spawn(run);
        while !task.is_finished() {
            objc2::rc::autoreleasepool(|_| {
                objc2_foundation::NSRunLoop::currentRunLoop().runUntilDate(
                    &objc2_foundation::NSDate::dateWithTimeIntervalSinceNow(0.01),
                );
            });
            thread::sleep(Duration::from_millis(2));
        }
        task.join()
            .map_err(|_| anyhow::anyhow!("clipboard command panicked"))?
    }
    #[cfg(not(target_os = "macos"))]
    run()
}

fn run() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let command = args.next().context("usage: clip_demo watch | put-text <text> | put-html <html> <alt-text> | put-image <png> | put-files-deferred <directory> | dump")?;
    let clipboard = clipboard()?;
    match command.as_str() {
        "watch" => {
            for event in clipboard.watch()? {
                println!("changed sequence={}", event.sequence);
            }
        }
        "put-text" => clipboard.write_text(&args.next().context("missing text")?)?,
        "put-html" => clipboard.write_html(
            &args.next().context("missing HTML")?,
            &args.next().context("missing alternative text")?,
        )?,
        "put-image" => {
            clipboard.write_image(&std::fs::read(args.next().context("missing PNG path")?)?)?
        }
        "put-files-deferred" => {
            let directory = PathBuf::from(args.next().context("missing directory")?);
            let mut roots = std::fs::read_dir(directory)?
                .map(|entry| entry.map(|entry| entry.path()))
                .collect::<io::Result<Vec<_>>>()?;
            roots.sort();
            let files = LocalFiles::from_paths(roots)?;
            let entries = files.descriptors().to_vec();
            println!("offering {} entries (no file bytes read)", entries.len());
            clipboard.write_files_deferred(entries, Arc::new(SlowProvider { files }))?;
            println!("Ready. Paste into an application; press Enter to release the clipboard.");
            let mut line = String::new();
            io::stdin().read_line(&mut line)?;
        }
        "dump" => {
            let snapshot = clipboard.read()?;
            println!("sequence={}", snapshot.sequence);
            for content in snapshot.contents {
                match content {
                    ClipboardContent::Image(png) => println!("Image: PNG, {} bytes", png.len()),
                    ClipboardContent::Files(entries) => {
                        println!("Files: {}", serde_json::to_string_pretty(&entries)?)
                    }
                    other => println!("{other:?}"),
                }
            }
        }
        _ => bail!("unknown subcommand: {command}"),
    }
    Ok(())
}
