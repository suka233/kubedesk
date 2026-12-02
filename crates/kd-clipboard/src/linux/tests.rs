use super::*;
use std::{
    io::{Cursor, Read, Write},
    process::{Child, Command, Stdio},
    sync::atomic::{AtomicUsize, Ordering},
};

struct External(Child);
impl Drop for External {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn xclip_get(target: &str) -> std::process::Output {
    Command::new("xclip")
        .args(["-selection", "clipboard", "-out", "-target", target])
        .output()
        .unwrap()
}

fn xclip_read(target: &str) -> Vec<u8> {
    let output = xclip_get(target);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    output.stdout
}

fn xclip_write(target: &str, bytes: &[u8]) -> External {
    let (conn, _) = x11rb::connect(None).unwrap();
    let atom = Atoms::new(&conn).unwrap().clipboard;
    let before = conn
        .get_selection_owner(atom)
        .unwrap()
        .reply()
        .unwrap()
        .owner;
    let child = Command::new("xclip")
        .args([
            "-selection",
            "clipboard",
            "-in",
            "-target",
            target,
            "-quiet",
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    let mut external = External(child);
    external.0.stdin.take().unwrap().write_all(bytes).unwrap();
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let owner = conn
            .get_selection_owner(atom)
            .unwrap()
            .reply()
            .unwrap()
            .owner;
        if owner != before && owner != x11rb::NONE {
            break;
        }
        assert!(Instant::now() < deadline, "xclip did not take ownership");
        assert!(
            external.0.try_wait().unwrap().is_none(),
            "xclip stopped before owning selection"
        );
        thread::sleep(Duration::from_millis(5));
    }
    external
}

fn png() -> Vec<u8> {
    let mut output = Cursor::new(Vec::new());
    image::RgbaImage::from_pixel(4, 3, image::Rgba([12, 34, 56, 255]))
        .write_to(&mut output, image::ImageFormat::Png)
        .unwrap();
    output.into_inner()
}

#[test]
#[ignore = "replaces isolated X11 clipboard and requires xclip"]
fn x11_clipboard_xclip_text_png_html_and_incr() {
    let clipboard = crate::clipboard().unwrap();
    let events = clipboard.watch().unwrap();
    clipboard.write_text("剪贴板 🦀").unwrap();
    assert_eq!(xclip_read("UTF8_STRING"), "剪贴板 🦀".as_bytes());
    assert_eq!(
        clipboard.read().unwrap().contents,
        [ClipboardContent::Text("剪贴板 🦀".into())]
    );
    let other = crate::clipboard().unwrap();
    other.write_text("another local handle").unwrap();
    assert!(events.recv_timeout(Duration::from_millis(150)).is_err());
    clipboard.write_html("<b>中文</b>", "中文").unwrap();
    assert_eq!(xclip_read("text/html"), "<b>中文</b>".as_bytes());
    assert_eq!(xclip_read("UTF8_STRING"), "中文".as_bytes());
    assert_eq!(
        other.read().unwrap().contents,
        [
            ClipboardContent::Html {
                html: "<b>中文</b>".into(),
                alt_text: "中文".into()
            },
            ClipboardContent::Text("中文".into())
        ]
    );
    let image = png();
    clipboard.write_image(&image).unwrap();
    assert_eq!(xclip_read("image/png"), image);
    let external_image = xclip_write("image/png", &image);
    events.recv_timeout(Duration::from_secs(2)).unwrap();
    assert_eq!(
        clipboard.read().unwrap().contents,
        [ClipboardContent::Image(image)]
    );
    let large = "clipboard 你好 🦀\n".repeat(100_000);
    clipboard.write_text(&large).unwrap();
    assert_eq!(xclip_read("UTF8_STRING"), large.as_bytes());
    let external_text = xclip_write("UTF8_STRING", large.as_bytes());
    events.recv_timeout(Duration::from_secs(2)).unwrap();
    assert_eq!(
        clipboard.read().unwrap().contents,
        [ClipboardContent::Text(large.clone())]
    );
    println!(
        "clipboard: xclip bidirectional UTF-8/PNG, HTML, watch suppression, INCR={} bytes passed",
        large.len()
    );
    drop((external_image, external_text));
}

struct Provider {
    opens: AtomicUsize,
    bytes: Vec<u8>,
    slow: bool,
}
impl FileContentProvider for Provider {
    fn open(&self, _: usize) -> std::io::Result<Box<dyn Read + Send>> {
        self.opens.fetch_add(1, Ordering::SeqCst);
        if self.slow {
            thread::sleep(Duration::from_millis(250));
        }
        Ok(Box::new(Cursor::new(self.bytes.clone())))
    }
}

#[test]
#[ignore = "replaces isolated X11 clipboard and requires xclip"]
fn x11_clipboard_deferred_files_and_failure() {
    use std::os::unix::fs::PermissionsExt;
    let clipboard = crate::clipboard().unwrap();
    let provider = Arc::new(Provider {
        opens: AtomicUsize::new(0),
        bytes: b"file payload".to_vec(),
        slow: true,
    });
    clipboard
        .write_files_deferred(
            vec![
                FileDescriptor {
                    path: "目录".into(),
                    size: 0,
                    is_directory: true,
                    modified_unix_ms: Some(1_600_000_000_000),
                },
                FileDescriptor {
                    path: "目录/中文 #%.txt".into(),
                    size: 12,
                    is_directory: false,
                    modified_unix_ms: Some(1_700_000_000_000),
                },
                FileDescriptor {
                    path: "empty.txt".into(),
                    size: 12,
                    is_directory: false,
                    modified_unix_ms: None,
                },
            ],
            provider.clone(),
        )
        .unwrap();
    assert_eq!(provider.opens.load(Ordering::SeqCst), 0);
    assert!(
        matches!(clipboard.read().unwrap().contents.as_slice(), [ClipboardContent::Files(entries)] if entries.len() == 3)
    );
    let targets = xclip_read("TARGETS");
    assert!(String::from_utf8_lossy(&targets).contains("text/uri-list"));
    assert_eq!(
        provider.opens.load(Ordering::SeqCst),
        0,
        "metadata must stay lazy"
    );
    let consumer = Command::new("xclip")
        .args([
            "-selection",
            "clipboard",
            "-out",
            "-target",
            "text/uri-list",
        ])
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let deadline = Instant::now() + Duration::from_secs(3);
    while provider.opens.load(Ordering::SeqCst) == 0 {
        assert!(Instant::now() < deadline);
        thread::sleep(Duration::from_millis(5));
    }
    let time = Instant::now();
    xclip_read("TARGETS");
    assert!(
        time.elapsed() < Duration::from_millis(250),
        "file provider must not block the selection event loop"
    );
    let output = consumer.wait_with_output().unwrap();
    assert!(output.status.success());
    let paths = files::paths(&output.stdout, false).unwrap();
    assert_eq!(paths.len(), 2);
    assert_eq!(
        std::fs::read(paths[0].join("中文 #%.txt")).unwrap(),
        b"file payload"
    );
    assert_eq!(std::fs::read(&paths[1]).unwrap(), b"file payload");
    assert_eq!(
        std::fs::metadata(&paths[0])
            .unwrap()
            .modified()
            .unwrap()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_millis(),
        1_600_000_000_000
    );
    assert_eq!(
        std::fs::metadata(paths[0].join("中文 #%.txt"))
            .unwrap()
            .modified()
            .unwrap()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_millis(),
        1_700_000_000_000
    );
    assert_eq!(
        std::fs::metadata(paths[0].parent().unwrap())
            .unwrap()
            .permissions()
            .mode()
            & 0o777,
        0o700
    );
    let gnome = xclip_read("x-special/gnome-copied-files");
    assert!(gnome.starts_with(b"copy\n"));
    assert!(!gnome.contains(&b'\r'), "copied-files uses LF separators");
    assert_eq!(files::paths(&gnome, true).unwrap(), paths);
    assert_eq!(
        provider.opens.load(Ordering::SeqCst),
        2,
        "repeat consumers must reuse completed files"
    );
    let external = crate::clipboard().unwrap();
    let snapshot = external.read().unwrap();
    assert!(
        matches!(snapshot.contents.as_slice(), [ClipboardContent::Files(entries)] if entries.len() == 3)
    );
    let mut bytes = Vec::new();
    snapshot
        .file_provider
        .unwrap()
        .open(1)
        .unwrap()
        .read_to_end(&mut bytes)
        .unwrap();
    assert_eq!(bytes, b"file payload");
    let selection = xclip_write("text/uri-list", &output.stdout);
    assert!(
        matches!(clipboard.read().unwrap().contents.as_slice(), [ClipboardContent::Files(entries)] if entries.len() == 3)
    );
    clipboard.write_text("replacement").unwrap();
    assert!(
        paths.iter().all(|path| path.exists()),
        "published file URLs survive later copies"
    );
    let broken = Arc::new(Provider {
        opens: AtomicUsize::new(0),
        bytes: b"short".to_vec(),
        slow: false,
    });
    clipboard
        .write_files_deferred(
            vec![FileDescriptor {
                path: "complete.txt".into(),
                size: 10,
                is_directory: false,
                modified_unix_ms: None,
            }],
            broken.clone(),
        )
        .unwrap();
    assert!(!xclip_get("text/uri-list").status.success());
    assert!(!xclip_get("text/uri-list").status.success());
    assert_eq!(broken.opens.load(Ordering::SeqCst), 1);
    drop((clipboard, selection, external));
    assert!(paths.iter().all(|path| !path.exists()));
    println!(
        "clipboard: lazy files, URI/gnome formats, metadata, private cache, responsive owner and failed-provider rejection passed"
    );
}

fn next_selection(conn: &RustConnection, window: Window) -> SelectionNotifyEvent {
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        assert!(Instant::now() < deadline, "selection reply timed out");
        if let Some(Event::SelectionNotify(event)) = conn.poll_for_event().unwrap()
            && event.requestor == window
        {
            return event;
        }
        thread::sleep(Duration::from_millis(2));
    }
}

#[test]
#[ignore = "requires isolated X11 clipboard"]
fn x11_clipboard_multiple_and_incr_after_replacement() {
    let clipboard = crate::clipboard().unwrap();
    clipboard.write_html("<i>value</i>", "value").unwrap();
    let (conn, screen) = x11rb::connect(None).unwrap();
    let atoms = Atoms::new(&conn).unwrap();
    let window = request_window(&conn, conn.setup().roots[screen].root).unwrap();
    let prop = |name: &[u8]| conn.intern_atom(false, name).unwrap().reply().unwrap().atom;
    let (one, two, bad) = (
        prop(b"_KD_TEST_ONE"),
        prop(b"_KD_TEST_TWO"),
        prop(b"_KD_TEST_BAD"),
    );
    conn.change_property32(
        PropMode::REPLACE,
        window,
        atoms.data,
        atoms.atom_pair,
        &[atoms.utf8, one, atoms.html, two, bad, bad],
    )
    .unwrap()
    .check()
    .unwrap();
    conn.convert_selection(
        window,
        atoms.clipboard,
        atoms.multiple,
        atoms.data,
        x11rb::CURRENT_TIME,
    )
    .unwrap()
    .check()
    .unwrap();
    assert_eq!(next_selection(&conn, window).property, atoms.data);
    let pairs = conn
        .get_property(true, window, atoms.data, atoms.atom_pair, 0, 100)
        .unwrap()
        .reply()
        .unwrap()
        .value32()
        .unwrap()
        .collect::<Vec<_>>();
    assert_eq!(pairs, [atoms.utf8, one, atoms.html, two, bad, x11rb::NONE]);
    assert_eq!(
        conn.get_property(true, window, one, atoms.utf8, 0, 100)
            .unwrap()
            .reply()
            .unwrap()
            .value,
        b"value"
    );
    assert_eq!(
        conn.get_property(true, window, two, atoms.html, 0, 100)
            .unwrap()
            .reply()
            .unwrap()
            .value,
        b"<i>value</i>"
    );
    let large = "old selection".repeat(20_000);
    clipboard.write_text(&large).unwrap();
    conn.convert_selection(
        window,
        atoms.clipboard,
        atoms.utf8,
        atoms.data,
        x11rb::CURRENT_TIME,
    )
    .unwrap()
    .check()
    .unwrap();
    assert_eq!(next_selection(&conn, window).property, atoms.data);
    let initial = conn
        .get_property(false, window, atoms.data, AtomEnum::ANY, 0, 100)
        .unwrap()
        .reply()
        .unwrap();
    assert_eq!(initial.type_, atoms.incr);
    while conn.poll_for_event().unwrap().is_some() {}
    clipboard.write_text("new selection").unwrap();
    conn.delete_property(window, atoms.data)
        .unwrap()
        .check()
        .unwrap();
    let mut received = Vec::new();
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        assert!(
            Instant::now() < deadline,
            "ongoing INCR transfer stopped after a new copy"
        );
        if let Some(Event::PropertyNotify(event)) = conn.poll_for_event().unwrap()
            && event.window == window
            && event.atom == atoms.data
            && event.state == Property::NEW_VALUE
        {
            let part = conn
                .get_property(true, window, atoms.data, atoms.utf8, 0, 100_000)
                .unwrap()
                .reply()
                .unwrap();
            if part.value.is_empty() {
                break;
            }
            received.extend_from_slice(&part.value);
        }
        thread::sleep(Duration::from_millis(2));
    }
    assert_eq!(received, large.as_bytes());
    conn.destroy_window(window).unwrap().check().unwrap();
    println!("clipboard: MULTIPLE conversions and ongoing INCR after replacement passed");
}
