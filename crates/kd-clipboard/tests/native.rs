//! Opt-in tests which temporarily replace the system clipboard.
use kd_clipboard::{ClipboardContent, FileContentProvider, FileDescriptor, clipboard};
use std::{
    io::Cursor,
    sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    },
    time::Duration,
};

struct Provider(Arc<AtomicUsize>);
impl FileContentProvider for Provider {
    fn open(&self, _: usize) -> std::io::Result<Box<dyn std::io::Read + Send>> {
        self.0.fetch_add(1, Ordering::SeqCst);
        Ok(Box::new(Cursor::new(b"clipboard payload".to_vec())))
    }
}

#[test]
#[ignore = "replaces the interactive system clipboard"]
fn native_round_trip() {
    let clipboard = clipboard().unwrap();
    let events = clipboard.watch().unwrap();
    clipboard.write_text("剪贴板 🦀").unwrap();
    assert_eq!(
        clipboard.read().unwrap().contents,
        vec![ClipboardContent::Text("剪贴板 🦀".into())]
    );
    clipboard.write_html("<b>中文</b>", "中文").unwrap();
    assert_eq!(
        clipboard.read().unwrap().contents,
        vec![
            ClipboardContent::Html {
                html: "<b>中文</b>".into(),
                alt_text: "中文".into()
            },
            ClipboardContent::Text("中文".into())
        ]
    );
    let mut png = Cursor::new(Vec::new());
    image::RgbaImage::from_pixel(2, 2, image::Rgba([12, 34, 56, 255]))
        .write_to(&mut png, image::ImageFormat::Png)
        .unwrap();
    clipboard.write_image(png.get_ref()).unwrap();
    assert!(
        matches!(&clipboard.read().unwrap().contents[..],[ClipboardContent::Image(bytes)] if bytes.starts_with(b"\x89PNG\r\n\x1a\n"))
    );
    assert!(
        events.recv_timeout(Duration::from_millis(600)).is_err(),
        "own writes must be suppressed"
    );
    let external = kd_clipboard::clipboard().unwrap();
    external
        .write_text("another handle in this process")
        .unwrap();
    assert!(
        events.recv_timeout(Duration::from_millis(600)).is_err(),
        "writes from another local handle must be suppressed"
    );
    #[cfg(target_os = "macos")]
    {
        use std::{
            io::Write,
            process::{Command, Stdio},
        };
        let mut process = Command::new("pbcopy")
            .stdin(Stdio::piped())
            .spawn()
            .unwrap();
        process
            .stdin
            .take()
            .unwrap()
            .write_all(b"external clipboard change")
            .unwrap();
        assert!(process.wait().unwrap().success());
    }
    #[cfg(target_os = "windows")]
    assert!(
        std::process::Command::new("powershell.exe")
            .args([
                "-NoProfile",
                "-Command",
                "Set-Clipboard -Value 'external clipboard change'"
            ])
            .status()
            .unwrap()
            .success()
    );
    events.recv_timeout(Duration::from_secs(2)).unwrap();
    let opens = Arc::new(AtomicUsize::new(0));
    clipboard
        .write_files_deferred(
            vec![
                FileDescriptor {
                    path: "中文文件.txt".into(),
                    size: 17,
                    modified_unix_ms: None,
                    is_directory: false,
                },
                FileDescriptor {
                    path: "子目录".into(),
                    size: 0,
                    modified_unix_ms: None,
                    is_directory: true,
                },
                FileDescriptor {
                    path: "子目录/数据.bin".into(),
                    size: 17,
                    modified_unix_ms: None,
                    is_directory: false,
                },
            ],
            Arc::new(Provider(opens.clone())),
        )
        .unwrap();
    assert_eq!(opens.load(Ordering::SeqCst), 0);
    assert!(
        matches!(&clipboard.read().unwrap().contents[0],ClipboardContent::Files(entries) if entries.len()==3)
    );
    assert_eq!(
        opens.load(Ordering::SeqCst),
        0,
        "reading owned metadata must not fetch file bytes"
    );
    #[cfg(target_os = "macos")]
    {
        let received = external.read().unwrap();
        assert_eq!(opens.load(Ordering::SeqCst), 2);
        assert!(
            matches!(&received.contents[0],ClipboardContent::Files(entries) if entries.iter().map(|e|e.path.as_str()).collect::<Vec<_>>()==["中文文件.txt","子目录","子目录/数据.bin"])
        );
        let provider = received.file_provider.unwrap();
        for index in [0, 2] {
            let mut bytes = Vec::new();
            provider
                .open(index)
                .unwrap()
                .read_to_end(&mut bytes)
                .unwrap();
            assert_eq!(&bytes, b"clipboard payload");
        }
        assert!(
            events.recv_timeout(Duration::from_millis(600)).is_err(),
            "deferred rendering must not create an external event"
        );
    }
}
