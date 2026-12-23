#![cfg(feature = "runtime")]
#[path = "support/clipboard.rs"]
mod clipboard;
#[path = "support/paused_open.rs"]
mod paused_open;
mod support;
use clipboard::{BytesProvider, FakeClipboard};
use kd_clipboard::{Clipboard, ClipboardContent as Content, FileDescriptor};
use kd_proto::v1::{self as wire, Permission as P, session_message::Payload};
use kd_session::{HostSession, ViewerSession, core::ChannelKind, runtime::*};
use kd_testkit::terminal::terminal_lines;
use std::{
    io::Read,
    pin::Pin,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    task::{Context, Poll},
    time::Duration,
};
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWriteExt, ReadBuf},
    task::LocalSet,
};

fn permissions() -> Vec<P> {
    vec![
        P::ClipboardRead,
        P::ClipboardWrite,
        P::FileRead,
        P::FileWrite,
        P::Chat,
        P::Terminal,
        P::Tunnel,
    ]
}
struct Running {
    host: tokio::task::JoinHandle<kd_session::Result<SessionEnd>>,
    viewer: tokio::task::JoinHandle<kd_session::Result<SessionEnd>>,
    host_handle: HostHandle,
    viewer_handle: ViewerHandle,
    host_features: FeatureHandle,
    viewer_features: FeatureHandle,
}
async fn authenticated_pair() -> support::Pair {
    let mut pair = support::pair(Default::default()).await;
    let policy = support::policy(false);
    policy.lock().unwrap().permissions = permissions();
    let (host, viewer) = support::authenticate(
        &mut pair,
        policy,
        &Default::default(),
        &Default::default(),
        &permissions(),
    )
    .await;
    host.unwrap();
    viewer.unwrap();
    pair
}

impl Running {
    async fn new(
        root: Option<std::path::PathBuf>,
        host_clip: Arc<FakeClipboard>,
        viewer_clip: Arc<FakeClipboard>,
    ) -> Self {
        Self::from_pair(authenticated_pair().await, root, host_clip, viewer_clip)
    }
    fn from_pair(
        pair: support::Pair,
        root: Option<std::path::PathBuf>,
        host_clip: Arc<FakeClipboard>,
        viewer_clip: Arc<FakeClipboard>,
    ) -> Self {
        Self::with_viewer_options(
            pair,
            root,
            host_clip,
            FeatureOptions {
                clipboard: Some(viewer_clip),
                ..Default::default()
            },
        )
    }

    fn with_viewer_options(
        pair: support::Pair,
        root: Option<std::path::PathBuf>,
        host_clip: Arc<FakeClipboard>,
        viewer_options: FeatureOptions,
    ) -> Self {
        let (host, host_handle) = HostSession::new(
            pair.host,
            support::resources(Arc::new(Mutex::new(Vec::new())), 32, 32),
            Box::new(support::HostUi::default()),
        )
        .unwrap();
        let (host, host_features) = host.with_features(FeatureOptions {
            file_root: root,
            clipboard: Some(host_clip),
            ..Default::default()
        });
        let (viewer, viewer_handle, _) = ViewerSession::new(pair.viewer).unwrap();
        let (viewer, viewer_features) = viewer.with_features(viewer_options);
        Self {
            host: tokio::task::spawn_local(host.run()),
            viewer: tokio::task::spawn_local(viewer.run()),
            host_handle,
            viewer_handle,
            host_features,
            viewer_features,
        }
    }
    async fn close(self) {
        self.viewer_handle
            .close(wire::CloseReason::Normal)
            .await
            .unwrap();
        assert!(matches!(
            self.viewer.await.unwrap().unwrap(),
            SessionEnd::Closed(_)
        ));
        assert!(matches!(
            self.host.await.unwrap().unwrap(),
            SessionEnd::Closed(_)
        ));
    }
}
async fn next_chat(events: &mut tokio::sync::broadcast::Receiver<FeatureEvent>) -> String {
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            if let FeatureEvent::Chat(text) = events.recv().await.unwrap() {
                return text;
            }
        }
    })
    .await
    .unwrap()
}
#[tokio::test]
async fn chat_round_trip_and_revocation() {
    LocalSet::new()
        .run_until(async {
            let running = Running::new(None, Arc::default(), Arc::default()).await;
            let mut host_events = running.host_features.subscribe();
            let mut viewer_events = running.viewer_features.subscribe();
            running
                .viewer_features
                .send_chat("hello host")
                .await
                .unwrap();
            assert_eq!(next_chat(&mut host_events).await, "hello host");
            running
                .host_features
                .send_chat("hello viewer")
                .await
                .unwrap();
            assert_eq!(next_chat(&mut viewer_events).await, "hello viewer");
            running
                .host_handle
                .set_permissions(Vec::new())
                .await
                .unwrap();
            support::wait_for(|| running.viewer_handle.permissions().is_empty()).await;
            assert!(matches!(
                running.viewer_features.send_chat("denied").await,
                Err(kd_session::Error::PermissionDenied)
            ));
            running
                .host_handle
                .set_permissions(permissions())
                .await
                .unwrap();
            support::wait_for(|| running.viewer_handle.permissions().contains(&P::Chat)).await;
            running
                .viewer_features
                .send_chat("chat restored")
                .await
                .unwrap();
            assert_eq!(next_chat(&mut host_events).await, "chat restored");
            running.close().await;
        })
        .await;
}

async fn assert_clipboard_event(
    events: &mut tokio::sync::broadcast::Receiver<FeatureEvent>,
    expected_format: wire::ClipboardFormat,
    expected_received: bool,
    expected_preview: Option<&str>,
) {
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            if let FeatureEvent::Clipboard {
                format,
                received,
                preview,
                content: None,
                unsupported: false,
            } = events.recv().await.unwrap()
            {
                assert_eq!(format, expected_format);
                assert_eq!(received, expected_received);
                assert_eq!(preview.as_deref(), expected_preview);
                break;
            }
        }
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn clipboard_app_managed_round_trip_without_system_backend() {
    LocalSet::new()
        .run_until(async {
            let host: Arc<FakeClipboard> = Arc::default();
            let running = Running::with_viewer_options(
                authenticated_pair().await,
                None,
                host.clone(),
                FeatureOptions {
                    app_clipboard: true,
                    ..Default::default()
                },
            );
            let features = &running.viewer_features;
            let mut events = features.subscribe();
            let mut state = features.clipboard_state();
            let outbound = Content::Text("来自手机 🌎".repeat(20_000));
            assert!(features.clipboard_app_managed());
            assert!(!state.borrow().enabled);
            assert!(matches!(
                features.send_clipboard(outbound.clone()).await,
                Err(kd_session::Error::PermissionDenied)
            ));
            features.set_clipboard_enabled(true).await.unwrap();
            assert!(state.borrow().enabled);
            support::wait_for(|| running.host_features.clipboard_enabled()).await;

            let mut png = std::io::Cursor::new(Vec::new());
            image::DynamicImage::new_rgba8(2, 2)
                .write_to(&mut png, image::ImageFormat::Png)
                .unwrap();
            let image = Content::Image(png.into_inner());
            let remote_text = Content::Text("来自桌面\r\n你好".into());
            let html_text = Content::Text("rich & plain".into());
            for (format, offered, expected) in [
                (
                    wire::ClipboardFormat::Text,
                    remote_text.clone(),
                    remote_text,
                ),
                (
                    wire::ClipboardFormat::Html,
                    Content::Html {
                        html: "<b>rich &amp; plain</b>".into(),
                        alt_text: "rich & plain".into(),
                    },
                    html_text,
                ),
                (wire::ClipboardFormat::Png, image.clone(), image.clone()),
            ] {
                host.external(vec![offered], None);
                let event = tokio::time::timeout(Duration::from_secs(5), events.recv())
                    .await
                    .unwrap()
                    .unwrap();
                assert!(
                    matches!(&event, FeatureEvent::Clipboard {
                    format: actual, received: true, content: Some(content), unsupported: false, ..
                } if *actual == format && **content == expected),
                    "{event:?}"
                );
            }

            let files = Arc::new(BytesProvider {
                bytes: vec![1, 2, 3],
                opens: Default::default(),
            });
            host.external(
                vec![Content::Files(vec![FileDescriptor {
                    path: "example.txt".into(),
                    size: 3,
                    modified_unix_ms: None,
                    is_directory: false,
                }])],
                Some(files.clone()),
            );
            let event = tokio::time::timeout(Duration::from_secs(5), events.recv())
                .await
                .unwrap()
                .unwrap();
            assert!(matches!(
                event,
                FeatureEvent::Clipboard {
                    format: wire::ClipboardFormat::Files,
                    received: true,
                    content: None,
                    unsupported: true,
                    ..
                }
            ));
            assert_eq!(files.opens.load(Ordering::SeqCst), 0);

            for content in [outbound.clone(), image] {
                features.send_clipboard(content.clone()).await.unwrap();
                support::wait_for(|| host.contents() == [content.clone()]).await;
            }
            assert!(matches!(
                features.send_clipboard(Content::Image(vec![0])).await,
                Err(kd_session::Error::Clipboard(_))
            ));
            assert!(matches!(
                features
                    .send_clipboard(Content::Text("a".repeat(kd_proto::MAX_MESSAGE_SIZE - 1)))
                    .await,
                Err(kd_session::Error::Protocol("message exceeds size limit"))
            ));
            assert!(features.clipboard_enabled());

            running
                .host_handle
                .set_permissions(vec![P::ClipboardRead])
                .await
                .unwrap();
            support::wait_for(|| features.permissions() == [P::ClipboardRead]).await;
            assert!(features.clipboard_enabled());
            assert!(matches!(
                features.send_clipboard(outbound.clone()).await,
                Err(kd_session::Error::PermissionDenied)
            ));
            running
                .host_handle
                .set_permissions(Vec::new())
                .await
                .unwrap();
            tokio::time::timeout(
                Duration::from_secs(5),
                state.wait_for(|state| !state.enabled),
            )
            .await
            .unwrap()
            .unwrap();
            assert!(matches!(
                features.set_clipboard_enabled(true).await,
                Err(kd_session::Error::PermissionDenied)
            ));
            running
                .host_handle
                .set_permissions(permissions())
                .await
                .unwrap();
            support::wait_for(|| features.permissions().contains(&P::ClipboardWrite)).await;
            features.set_clipboard_enabled(true).await.unwrap();
            assert!(features.clipboard_enabled());
            features.set_clipboard_enabled(false).await.unwrap();
            assert!(!features.clipboard_enabled());
            assert!(matches!(
                features.send_clipboard(outbound).await,
                Err(kd_session::Error::PermissionDenied)
            ));
            features.set_clipboard_enabled(true).await.unwrap();
            running.close().await;
            assert!(!state.borrow().enabled);
        })
        .await;
}

#[tokio::test]
async fn clipboard_formats_lazy_files_loop_guard_and_revocation() {
    LocalSet::new()
        .run_until(async {
            let host: Arc<FakeClipboard> = Arc::default();
            let viewer: Arc<FakeClipboard> = Arc::default();
            let running = Running::new(None, host.clone(), viewer.clone()).await;
            running
                .host_handle
                .set_permissions(vec![P::ClipboardRead, P::ClipboardWrite, P::Chat])
                .await
                .unwrap();
            support::wait_for(|| !running.viewer_handle.permissions().contains(&P::FileRead)).await;
            running
                .viewer_features
                .set_clipboard_enabled(true)
                .await
                .unwrap();
            support::wait_for(|| {
                host.watchers.load(Ordering::SeqCst) > 0
                    && viewer.watchers.load(Ordering::SeqCst) > 0
                    && running.host_features.clipboard_enabled()
            })
            .await;
            let mut host_events = running.host_features.subscribe();
            let mut viewer_events = running.viewer_features.subscribe();
            viewer.external(vec![Content::Text("clipboard text 测试".into())], None);
            assert_clipboard_event(
                &mut viewer_events,
                wire::ClipboardFormat::Text,
                false,
                Some("clipboard text 测试"),
            )
            .await;
            assert_clipboard_event(&mut host_events, wire::ClipboardFormat::Text, true, None).await;
            assert_eq!(
                host.contents(),
                vec![Content::Text("clipboard text 测试".into())]
            );

            let prefix = "中".repeat(33);
            let text = format!("{prefix}\r\n🙂\n文\r末😀尾");
            let preview = format!("{prefix} 🙂 文 末😀");
            host.external(vec![Content::Text(text.clone())], None);
            assert_clipboard_event(&mut host_events, wire::ClipboardFormat::Text, false, None)
                .await;
            assert_clipboard_event(
                &mut viewer_events,
                wire::ClipboardFormat::Text,
                true,
                Some(&preview),
            )
            .await;
            assert_eq!(viewer.contents(), vec![Content::Text(text)]);

            let mut png = std::io::Cursor::new(Vec::new());
            image::DynamicImage::new_rgba8(2, 2)
                .write_to(&mut png, image::ImageFormat::Png)
                .unwrap();
            let picture = Content::Image(png.into_inner());
            #[cfg(feature = "files")]
            let image_file = Arc::new(BytesProvider {
                bytes: vec![0],
                opens: Default::default(),
            });
            #[cfg(feature = "files")]
            host.external(
                vec![
                    picture.clone(),
                    Content::Files(vec![FileDescriptor {
                        path: "image.png".into(),
                        size: 1,
                        modified_unix_ms: None,
                        is_directory: false,
                    }]),
                ],
                Some(image_file.clone()),
            );
            #[cfg(not(feature = "files"))]
            host.external(vec![picture.clone()], None);
            assert_clipboard_event(&mut viewer_events, wire::ClipboardFormat::Png, true, None)
                .await;
            assert_eq!(viewer.contents(), vec![picture.clone()]);
            #[cfg(feature = "files")]
            assert_eq!(image_file.opens.load(Ordering::SeqCst), 0);

            let mut png = std::io::Cursor::new(Vec::new());
            image::DynamicImage::new_rgba8(3, 2)
                .write_to(&mut png, image::ImageFormat::Png)
                .unwrap();
            let reverse_picture = Content::Image(png.into_inner());
            viewer.external(vec![reverse_picture.clone()], None);
            assert_clipboard_event(&mut viewer_events, wire::ClipboardFormat::Png, false, None)
                .await;
            support::wait_for(|| host.contents() == vec![reverse_picture.clone()]).await;
            viewer.external(
                vec![
                    Content::Html {
                        html: "<b>hello</b>".into(),
                        alt_text: "hello".into(),
                    },
                    Content::Text("hello".into()),
                ],
                None,
            );
            assert_clipboard_event(
                &mut viewer_events,
                wire::ClipboardFormat::Html,
                false,
                Some("hello"),
            )
            .await;
            support::wait_for(|| {
                host.contents().first()
                    == Some(&Content::Html {
                        html: "<b>hello</b>".into(),
                        alt_text: "hello".into(),
                    })
            })
            .await;
            let provider = Arc::new(BytesProvider {
                bytes: vec![31; 700_000],
                opens: Default::default(),
            });
            let descriptors = vec![FileDescriptor {
                path: "文档.txt".into(),
                size: provider.bytes.len() as u64,
                modified_unix_ms: Some(1700000000000),
                is_directory: false,
            }];
            viewer.external(
                vec![Content::Files(descriptors.clone())],
                Some(provider.clone()),
            );
            assert_clipboard_event(
                &mut viewer_events,
                wire::ClipboardFormat::Files,
                false,
                None,
            )
            .await;
            support::wait_for(|| host.contents() == vec![Content::Files(descriptors.clone())])
                .await;
            assert_eq!(
                provider.opens.load(Ordering::SeqCst),
                0,
                "advertisement fetched file data"
            );
            let deferred = host.read().unwrap().file_provider.unwrap();
            let copy = deferred.clone();
            let data = tokio::task::spawn_blocking(move || {
                let mut data = Vec::new();
                copy.open(0).unwrap().read_to_end(&mut data).unwrap();
                data
            })
            .await
            .unwrap();
            assert_eq!(data, provider.bytes);
            assert_eq!(provider.opens.load(Ordering::SeqCst), 1);
            running
                .viewer_features
                .set_clipboard_enabled(false)
                .await
                .unwrap();
            support::wait_for(|| !running.host_features.clipboard_enabled()).await;
            let stopped_provider = deferred.clone();
            assert!(
                tokio::task::spawn_blocking(move || {
                    let mut bytes = Vec::new();
                    stopped_provider
                        .open(0)
                        .and_then(|mut reader| reader.read_to_end(&mut bytes))
                })
                .await
                .unwrap()
                .is_err()
            );
            assert_eq!(provider.opens.load(Ordering::SeqCst), 1);
            running
                .viewer_features
                .set_clipboard_enabled(true)
                .await
                .unwrap();
            support::wait_for(|| running.host_features.clipboard_enabled()).await;
            let reverse = Arc::new(BytesProvider {
                bytes: vec![23; 300_000],
                opens: Default::default(),
            });
            let descriptors = vec![FileDescriptor {
                path: "reverse.txt".into(),
                size: reverse.bytes.len() as u64,
                modified_unix_ms: None,
                is_directory: false,
            }];
            host.external(
                vec![Content::Files(descriptors.clone())],
                Some(reverse.clone()),
            );
            support::wait_for(|| viewer.contents() == vec![Content::Files(descriptors.clone())])
                .await;
            assert_eq!(reverse.opens.load(Ordering::SeqCst), 0);
            let reverse_reader = viewer.read().unwrap().file_provider.unwrap();
            let data = tokio::task::spawn_blocking(move || {
                let mut bytes = Vec::new();
                reverse_reader
                    .open(0)
                    .unwrap()
                    .read_to_end(&mut bytes)
                    .unwrap();
                bytes
            })
            .await
            .unwrap();
            assert_eq!(data, reverse.bytes);
            assert_eq!(reverse.opens.load(Ordering::SeqCst), 1);
            // Only remote writes count; notifications from those writes must not be re-offered.
            tokio::time::sleep(Duration::from_millis(200)).await;
            assert_eq!(host.writes.load(Ordering::SeqCst), 4); // Text, PNG, HTML, files.
            assert_eq!(viewer.writes.load(Ordering::SeqCst), 3);
            running
                .host_handle
                .set_permissions(vec![P::Chat])
                .await
                .unwrap();
            support::wait_for(|| running.viewer_handle.permissions() == vec![P::Chat]).await;
            let denied = tokio::task::spawn_blocking(move || {
                let mut bytes = Vec::new();
                deferred
                    .open(0)
                    .and_then(|mut reader| reader.read_to_end(&mut bytes))
            })
            .await
            .unwrap();
            assert!(denied.is_err());
            assert_eq!(provider.opens.load(Ordering::SeqCst), 1);
            viewer.external(vec![Content::Text("revoked".into())], None);
            tokio::time::sleep(Duration::from_millis(150)).await;
            assert_eq!(host.writes.load(Ordering::SeqCst), 4);
            running.close().await;
            assert_eq!(
                Arc::strong_count(&host),
                1,
                "deferred provider retained host clipboard"
            );
            assert_eq!(
                Arc::strong_count(&viewer),
                1,
                "deferred provider retained viewer clipboard"
            );
        })
        .await;
}

#[tokio::test]
async fn clipboard_activation_replays_text_and_png_to_a_different_writable_peer() {
    LocalSet::new()
        .run_until(async {
            let local: Arc<FakeClipboard> = Arc::default();
            let host_a: Arc<FakeClipboard> = Arc::default();
            let host_b: Arc<FakeClipboard> = Arc::default();
            let a = Running::new(None, host_a.clone(), local.clone()).await;
            let b = Running::new(None, host_b.clone(), local.clone()).await;
            for link in [&a, &b] {
                link.viewer_features
                    .set_clipboard_enabled(true)
                    .await
                    .unwrap();
            }
            support::wait_for(|| {
                a.host_features.clipboard_enabled() && b.host_features.clipboard_enabled()
            })
            .await;

            let mut png = std::io::Cursor::new(Vec::new());
            image::DynamicImage::new_rgba8(2, 2)
                .write_to(&mut png, image::ImageFormat::Png)
                .unwrap();
            let text = Content::Text("Copied on the first device".into());
            for (index, item) in [text, Content::Image(png.into_inner())]
                .into_iter()
                .enumerate()
            {
                host_a.external(vec![item.clone()], None);
                support::wait_for(|| local.contents() == std::slice::from_ref(&item)).await;

                a.viewer_features.sync_clipboard_from_peer().unwrap();
                assert_eq!(host_b.writes.load(Ordering::SeqCst), index);
                b.viewer_features.sync_clipboard_from_peer().unwrap();
                support::wait_for(|| host_b.contents() == std::slice::from_ref(&item)).await;
                assert_eq!(host_a.writes.load(Ordering::SeqCst), 0);
            }

            b.host_handle
                .set_permissions(vec![P::ClipboardRead])
                .await
                .unwrap();
            support::wait_for(|| !b.viewer_handle.permissions().contains(&P::ClipboardWrite)).await;
            host_a.external(
                vec![Content::Text("Read only in the second session".into())],
                None,
            );
            support::wait_for(|| {
                local.contents() == [Content::Text("Read only in the second session".into())]
            })
            .await;
            assert!(matches!(
                b.viewer_features.sync_clipboard_from_peer(),
                Err(kd_session::Error::PermissionDenied)
            ));

            b.host_handle
                .set_permissions(vec![P::ClipboardRead, P::ClipboardWrite])
                .await
                .unwrap();
            support::wait_for(|| b.viewer_handle.permissions().contains(&P::ClipboardWrite)).await;
            b.viewer_features
                .set_clipboard_enabled(false)
                .await
                .unwrap();
            assert!(matches!(
                b.viewer_features.sync_clipboard_from_peer(),
                Err(kd_session::Error::PermissionDenied)
            ));
            assert_eq!(host_b.writes.load(Ordering::SeqCst), 2);
            a.close().await;
            b.close().await;
        })
        .await;
}

#[tokio::test]
async fn clipboard_disable_or_revoke_during_file_open_preserves_session() {
    LocalSet::new()
        .run_until(async {
            let (viewer_link, host_link) =
                kd_testkit::memory_link_pair(Default::default()).unwrap();
            let gate = Arc::new(paused_open::OpenGate::default());
            let mut pair = support::pair_on(
                viewer_link,
                Box::new(paused_open::PausedOpen {
                    link: host_link,
                    gate: gate.clone(),
                }),
                &mut kd_crypto::MemoryKnownPeers::new(),
            )
            .await;
            let policy = support::policy(false);
            policy.lock().unwrap().permissions = permissions();
            let (host_auth, viewer_auth) = support::authenticate(
                &mut pair,
                policy,
                &Default::default(),
                &Default::default(),
                &permissions(),
            )
            .await;
            host_auth.unwrap();
            viewer_auth.unwrap();
            let host: Arc<FakeClipboard> = Arc::default();
            let viewer: Arc<FakeClipboard> = Arc::default();
            let running = Running::from_pair(pair, None, host.clone(), viewer.clone());
            let mut host_events = running.host_features.subscribe();
            for revoke in [false, true] {
                running
                    .viewer_features
                    .set_clipboard_enabled(true)
                    .await
                    .unwrap();
                support::wait_for(|| {
                    running.host_features.clipboard_enabled()
                        && host.watchers.load(Ordering::SeqCst) > 0
                        && viewer.watchers.load(Ordering::SeqCst) > 0
                })
                .await;
                let provider = Arc::new(BytesProvider {
                    bytes: vec![42; 1024],
                    opens: Default::default(),
                });
                let descriptors = vec![FileDescriptor {
                    path: format!("deferred-{revoke}.txt"),
                    size: provider.bytes.len() as u64,
                    modified_unix_ms: None,
                    is_directory: false,
                }];
                viewer.external(
                    vec![Content::Files(descriptors.clone())],
                    Some(provider.clone()),
                );
                support::wait_for(|| host.contents() == vec![Content::Files(descriptors.clone())])
                    .await;
                let deferred = host.read().unwrap().file_provider.unwrap();
                gate.armed.store(true, Ordering::SeqCst);
                let read = tokio::task::spawn_blocking(move || {
                    let mut bytes = Vec::new();
                    deferred
                        .open(0)
                        .and_then(|mut reader| reader.read_to_end(&mut bytes))
                });
                tokio::time::timeout(Duration::from_secs(5), gate.entered.notified())
                    .await
                    .unwrap();
                if revoke {
                    running
                        .host_handle
                        .set_permissions(vec![P::Chat])
                        .await
                        .unwrap();
                    support::wait_for(|| running.viewer_handle.permissions() == vec![P::Chat])
                        .await;
                } else {
                    running
                        .viewer_features
                        .set_clipboard_enabled(false)
                        .await
                        .unwrap();
                    support::wait_for(|| !running.host_features.clipboard_enabled()).await;
                }
                gate.resume.notify_one();
                assert!(
                    tokio::time::timeout(Duration::from_secs(5), read)
                        .await
                        .unwrap()
                        .unwrap()
                        .is_err()
                );
                assert_eq!(provider.opens.load(Ordering::SeqCst), 0);
                if revoke {
                    running
                        .host_handle
                        .set_permissions(permissions())
                        .await
                        .unwrap();
                    support::wait_for(|| {
                        running
                            .viewer_handle
                            .permissions()
                            .contains(&P::ClipboardRead)
                    })
                    .await;
                }
                running
                    .viewer_features
                    .set_clipboard_enabled(true)
                    .await
                    .unwrap();
                support::wait_for(|| running.host_features.clipboard_enabled()).await;
                running
                    .viewer_features
                    .send_chat("still connected")
                    .await
                    .unwrap();
                assert_eq!(next_chat(&mut host_events).await, "still connected");
                viewer.external(vec![Content::Text(format!("restored-{revoke}"))], None);
                support::wait_for(|| {
                    host.contents() == vec![Content::Text(format!("restored-{revoke}"))]
                })
                .await;
            }
            running.close().await;
        })
        .await;
}

async fn finish_job(
    files: &FileTransfer,
    id: TaskId,
    events: &mut tokio::sync::broadcast::Receiver<TransferEvent>,
    pause: bool,
) -> u64 {
    tokio::time::timeout(Duration::from_secs(15), async {
        let mut paused = false;
        let mut actual = 0;
        loop {
            match events.recv().await.unwrap() {
                TransferEvent::Progress(progress) if progress.task_id == id => {
                    actual = progress.transferred_bytes;
                    if pause && !paused {
                        files.pause(id).unwrap();
                        paused = true;
                    }
                }
                TransferEvent::Paused { task_id } if task_id == id => files.resume(id).unwrap(),
                TransferEvent::Completed { task_id, .. } if task_id == id => return actual,
                TransferEvent::Failed { message, .. } => panic!("{message}"),
                _ => {}
            }
        }
    })
    .await
    .unwrap()
}
#[tokio::test]
async fn file_upload_download_resume_conflicts_and_permissions() {
    LocalSet::new()
        .run_until(async {
            let host_root = tempfile::tempdir().unwrap();
            let local = tempfile::tempdir().unwrap();
            let bytes: Vec<_> = (0..2_000_000).map(|n| (n % 251) as u8).collect();
            std::fs::write(local.path().join("sample.bin"), &bytes).unwrap();
            std::fs::write(
                host_root.path().join("sample.bin.kdpart"),
                &bytes[..500_000],
            )
            .unwrap();
            let running = Running::new(
                Some(host_root.path().into()),
                Arc::default(),
                Arc::default(),
            )
            .await;
            let files = running.viewer_features.files(local.path()).await.unwrap();
            let mut events = files.subscribe();
            let job = files
                .upload(
                    vec!["sample.bin".into()],
                    String::new(),
                    wire::ConflictPolicy::Overwrite,
                )
                .unwrap();
            assert!(finish_job(&files, job.id, &mut events, true).await < bytes.len() as u64);
            assert_eq!(
                std::fs::read(host_root.path().join("sample.bin")).unwrap(),
                bytes
            );
            assert_eq!(
                files
                    .list_remote("")
                    .await
                    .unwrap()
                    .iter()
                    .filter(|e| e.name == "sample.bin")
                    .count(),
                1
            );
            files.mkdir_remote("folder").await.unwrap();
            files.rename_remote("folder", "renamed").await.unwrap();
            files.remove_remote("renamed", false).await.unwrap();
            std::fs::create_dir(local.path().join("download")).unwrap();
            std::fs::write(
                local.path().join("download/sample.bin.kdpart"),
                &bytes[..600_000],
            )
            .unwrap();
            let job = files
                .download(
                    vec!["sample.bin".into()],
                    "download".into(),
                    wire::ConflictPolicy::Overwrite,
                )
                .unwrap();
            assert!(finish_job(&files, job.id, &mut events, true).await < bytes.len() as u64);
            assert_eq!(
                std::fs::read(local.path().join("download/sample.bin")).unwrap(),
                bytes
            );
            let job = files
                .upload(
                    vec!["sample.bin".into()],
                    String::new(),
                    wire::ConflictPolicy::Ask,
                )
                .unwrap();
            tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    if matches!(events.recv().await.unwrap(), TransferEvent::Conflict { .. }) {
                        break;
                    }
                }
            })
            .await
            .unwrap();
            support::wait_for(|| {
                files
                    .current_jobs()
                    .iter()
                    .any(|j| j.id == job.id && j.state == TransferState::Conflict)
            })
            .await;
            files
                .resolve_conflict(job.id, wire::ConflictPolicy::Skip, true)
                .unwrap();
            finish_job(&files, job.id, &mut events, false).await;
            running
                .host_handle
                .set_permissions(vec![P::FileRead])
                .await
                .unwrap();
            support::wait_for(|| running.viewer_handle.permissions() == vec![P::FileRead]).await;
            assert!(
                files
                    .upload(
                        vec!["sample.bin".into()],
                        String::new(),
                        wire::ConflictPolicy::Overwrite
                    )
                    .is_err()
            );
            assert!(files.mkdir_remote("denied").await.is_err());
            assert!(files.list_remote("").await.is_ok());
            running.close().await;
        })
        .await;
}

#[tokio::test]
async fn terminal_echo_resize_and_exit() {
    LocalSet::new()
        .run_until(async {
            let running = Running::new(None, Arc::default(), Arc::default()).await;
            let mut terminal = running
                .viewer_features
                .open_terminal(if cfg!(windows) { "cmd.exe" } else { "/bin/sh" }, 24, 80)
                .await
                .unwrap();
            terminal.resize(37, 111).await.unwrap();
            terminal
                .write(if cfg!(unix) {
                    b"stty size\recho hello\r"
                } else {
                    b"echo hello\r"
                })
                .await
                .unwrap();
            let mut output = Vec::new();
            tokio::time::timeout(Duration::from_secs(8), async {
                loop {
                    if let TerminalEvent::Data(bytes) = terminal.read().await.unwrap() {
                        output.extend(bytes);
                        let lines = terminal_lines(&String::from_utf8_lossy(&output));
                        if lines.split_inclusive('\n').any(|line| line == "hello\n") {
                            break;
                        }
                    }
                }
            })
            .await
            .unwrap_or_else(|_| {
                panic!(
                    "terminal did not echo hello: {:?}",
                    String::from_utf8_lossy(&output)
                )
            });
            if cfg!(unix) {
                assert!(output.windows(6).any(|w| w == b"37 111"));
            }
            println!("PTY: {}", String::from_utf8_lossy(&output));
            terminal.write(b"exit\r").await.unwrap();
            tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    if let TerminalEvent::Exit(code) = terminal.read().await.unwrap() {
                        assert_eq!(code, 0);
                        break;
                    }
                }
            })
            .await
            .unwrap();
            let mut live = running
                .viewer_features
                .open_terminal(if cfg!(windows) { "cmd.exe" } else { "/bin/sh" }, 24, 80)
                .await
                .unwrap();
            live.write(b"echo ready\r").await.unwrap();
            tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    if let TerminalEvent::Data(bytes) = live.read().await.unwrap()
                        && bytes.windows(5).any(|w| w == b"ready")
                    {
                        break;
                    }
                }
            })
            .await
            .unwrap();
            running
                .host_handle
                .set_permissions(Vec::new())
                .await
                .unwrap();
            tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    if let TerminalEvent::Exit(code) = live.read().await.unwrap() {
                        assert_eq!(code, -1);
                        break;
                    }
                }
            })
            .await
            .unwrap();
            running.close().await;
        })
        .await;
}

#[tokio::test]
async fn tunnel_raw_bytes_half_close_and_live_revocation() {
    LocalSet::new()
        .run_until(async {
            let echo = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let port = echo.local_addr().unwrap().port();
            let server = tokio::spawn(async move {
                loop {
                    let (stream, _) = echo.accept().await.unwrap();
                    tokio::spawn(async move {
                        let (mut r, mut w) = stream.into_split();
                        let _ = tokio::io::copy(&mut r, &mut w).await;
                    });
                }
            });
            let running = Running::new(None, Arc::default(), Arc::default()).await;
            let forward = running
                .viewer_features
                .open_port_forward(0, "localhost", port)
                .await
                .unwrap();
            let mut stream = tokio::net::TcpStream::connect(forward.local_addr())
                .await
                .unwrap();
            let bytes: Vec<_> = (0..170_000).map(|n| (n % 256) as u8).collect();
            let output = tokio::time::timeout(Duration::from_secs(5), async {
                let (mut read, mut write) = stream.split();
                let sending = async {
                    write.write_all(&bytes).await.unwrap();
                    write.shutdown().await.unwrap();
                };
                let receiving = async {
                    let mut data = Vec::new();
                    read.read_to_end(&mut data).await.unwrap();
                    data
                };
                let (_, data) = tokio::join!(sending, receiving);
                data
            })
            .await
            .unwrap();
            assert_eq!(output, bytes);
            let mut live = tokio::net::TcpStream::connect(forward.local_addr())
                .await
                .unwrap();
            live.write_all(b"ready").await.unwrap();
            let mut ready = [0; 5];
            live.read_exact(&mut ready).await.unwrap();
            running
                .host_handle
                .set_permissions(Vec::new())
                .await
                .unwrap();
            support::wait_for(|| running.viewer_handle.permissions().is_empty()).await;
            assert!(
                running
                    .viewer_features
                    .open_port_forward(0, "localhost", port)
                    .await
                    .is_err()
            );
            let mut tail = Vec::new();
            tokio::time::timeout(Duration::from_secs(5), live.read_to_end(&mut tail))
                .await
                .unwrap()
                .unwrap();
            forward.close();
            running.close().await;
            server.abort();
        })
        .await;
}

#[tokio::test]
async fn port_probes_report_the_answer_and_forwards_count_their_connections() {
    use kd_proto::v1::TunnelStatus;

    LocalSet::new()
        .run_until(async {
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let open = listener.local_addr().unwrap().port();
            let unused = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let closed = unused.local_addr().unwrap().port();
            drop(unused);
            let running = Running::new(None, Arc::default(), Arc::default()).await;
            let features = &running.viewer_features;
            for (host, port, status) in [
                ("127.0.0.1", open, TunnelStatus::Success),
                ("127.0.0.1", closed, TunnelStatus::Refused),
                ("192.0.2.1", open, TunnelStatus::PermissionDenied),
            ] {
                assert_eq!(features.probe_port(host, port).await.unwrap(), status);
            }
            // The probe leaves no connection behind.
            let (mut probed, _) = listener.accept().await.unwrap();
            assert_eq!(probed.read(&mut [0]).await.unwrap(), 0);

            let forward = features
                .open_port_forward(0, "127.0.0.1", open)
                .await
                .unwrap();
            let mut connections = forward.connections();
            assert_eq!(*connections.borrow(), 0);
            let mut streams = Vec::new();
            for count in 1..=2 {
                streams.push(
                    tokio::net::TcpStream::connect(forward.local_addr())
                        .await
                        .unwrap(),
                );
                let _ = listener.accept().await.unwrap();
                tokio::time::timeout(
                    Duration::from_secs(5),
                    connections.wait_for(|connections| *connections == count),
                )
                .await
                .unwrap()
                .unwrap();
            }
            drop(streams);
            tokio::time::timeout(
                Duration::from_secs(5),
                connections.wait_for(|connections| *connections == 0),
            )
            .await
            .unwrap()
            .unwrap();
            forward.close();

            running
                .host_handle
                .set_permissions(Vec::new())
                .await
                .unwrap();
            support::wait_for(|| running.viewer_handle.permissions().is_empty()).await;
            assert!(matches!(
                features.probe_port("127.0.0.1", open).await,
                Err(kd_session::Error::PermissionDenied)
            ));
            running.close().await;
        })
        .await;
}

#[tokio::test]
async fn unauthorized_wire_requests_are_refused_by_host() {
    LocalSet::new().run_until(async {
    let mut pair = support::pair(Default::default()).await; let policy = support::policy(false); policy.lock().unwrap().permissions = Vec::new();
    let (host, viewer) = support::authenticate(&mut pair, policy, &Default::default(), &Default::default(), &permissions()).await; host.unwrap(); viewer.unwrap();
    let (file_tx, mut file_rx) = pair.viewer.open_channel(ChannelKind::File).await.unwrap();
    let (term_tx, mut term_rx) = pair.viewer.open_channel(ChannelKind::Terminal).await.unwrap();
    let (tunnel_tx, mut tunnel_rx) = pair.viewer.open_channel(ChannelKind::Tunnel).await.unwrap();
    let host_clip: Arc<FakeClipboard> = Arc::default(); let running = Running::from_pair(pair, None, host_clip.clone(), Arc::default());
    file_tx.send(wire::SessionMessage { payload: Some(Payload::ListDir(wire::ListDir { request_id: 2, path: String::new() })) }).await.unwrap();
    assert!(matches!(file_rx.recv().await.unwrap().payload, Some(Payload::FileError(error)) if error.code == wire::FileErrorCode::PermissionDenied as i32));
    term_tx.send(wire::SessionMessage { payload: Some(Payload::TermOpen(wire::TermOpen { rows: 24, columns: 80, shell: String::new() })) }).await.unwrap();
    assert!(matches!(term_rx.recv().await.unwrap().payload, Some(Payload::TermExit(exit)) if exit.exit_code == -1));
    tunnel_tx.send(wire::SessionMessage { payload: Some(Payload::TunnelOpen(wire::TunnelOpen { host: "127.0.0.1".into(), port: 9 })) }).await.unwrap();
    assert!(matches!(tunnel_rx.recv().await.unwrap().payload, Some(Payload::TunnelResult(result)) if result.status == wire::TunnelStatus::PermissionDenied as i32));
    assert!(running.viewer_features.send_chat("denied").await.is_err()); assert!(running.viewer_features.set_clipboard_enabled(true).await.is_err()); assert_eq!(host_clip.writes.load(Ordering::SeqCst), 0);
    running.close().await;
}).await;
}

#[derive(Default)]
struct ClosingSnapshot {
    wrap_next_stream: AtomicBool,
    ready: AtomicBool,
    observed: AtomicBool,
}

struct ClosingSnapshotReader {
    reader: kd_transport::BoxRecvStream,
    snapshot: Arc<ClosingSnapshot>,
}

impl AsyncRead for ClosingSnapshotReader {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<std::io::Result<()>> {
        let remaining = buf.remaining();
        let result = Pin::new(&mut self.reader).poll_read(cx, buf);
        if matches!(result, Poll::Ready(Ok(()))) && remaining > 0 && buf.remaining() == remaining {
            // The feature task checks the snapshot while handling EOF in this poll.
            self.snapshot.ready.store(true, Ordering::SeqCst);
        }
        result
    }
}

struct ClosingSnapshotLink {
    link: Box<dyn kd_transport::Link>,
    snapshot: Arc<ClosingSnapshot>,
}
#[async_trait::async_trait]
impl kd_transport::Link for ClosingSnapshotLink {
    async fn open_stream(
        &self,
    ) -> kd_transport::Result<(kd_transport::BoxSendStream, kd_transport::BoxRecvStream)> {
        self.link.open_stream().await
    }
    async fn accept_stream(
        &self,
    ) -> kd_transport::Result<(kd_transport::BoxSendStream, kd_transport::BoxRecvStream)> {
        let (writer, mut reader) = self.link.accept_stream().await?;
        if self.snapshot.wrap_next_stream.swap(false, Ordering::SeqCst) {
            reader = Box::new(ClosingSnapshotReader {
                reader,
                snapshot: self.snapshot.clone(),
            });
        }
        Ok((writer, reader))
    }
    fn max_datagram_size(&self) -> Option<usize> {
        self.link.max_datagram_size()
    }
    async fn send_datagram(&self, data: bytes::Bytes) -> kd_transport::Result<()> {
        self.link.send_datagram(data).await
    }
    async fn recv_datagram(&self) -> kd_transport::Result<bytes::Bytes> {
        self.link.recv_datagram().await
    }
    fn metrics(&self) -> kd_transport::LinkMetrics {
        self.link.metrics()
    }
    fn close(&self, reason: &str) {
        self.link.close(reason)
    }
    async fn closed(&self) {
        if self.snapshot.ready.swap(false, Ordering::SeqCst) {
            self.snapshot.observed.store(true, Ordering::SeqCst);
            return;
        }
        self.link.closed().await;
    }
}

#[tokio::test(start_paused = true)]
async fn link_closure_before_end_notification_does_not_emit_a_feature_error() {
    LocalSet::new()
        .run_until(async {
            let (viewer, host) = kd_testkit::memory_link_pair(Default::default()).unwrap();
            let snapshot = Arc::new(ClosingSnapshot::default());
            let mut pair = support::pair_on(
                viewer,
                Box::new(ClosingSnapshotLink {
                    link: host,
                    snapshot: snapshot.clone(),
                }),
                &mut kd_crypto::MemoryKnownPeers::new(),
            )
            .await;
            let policy = support::policy(false);
            policy.lock().unwrap().permissions = vec![P::Chat];
            let mut old_viewer = viewer_hello(&[P::Chat]);
            old_viewer
                .capabilities
                .as_mut()
                .unwrap()
                .features
                .retain(|feature| *feature != wire::Feature::GroupChat as i32);
            let host_ui = support::HostUi::default();
            let viewer_ui = support::ViewerUi::default();
            let (host, viewer) = tokio::join!(
                pair.host.authenticate_host(host_hello(&RegistryEncoderFactory), policy, &host_ui),
                pair.viewer.authenticate_viewer(old_viewer, &viewer_ui, &mut pair.viewer_cache)
            );
            host.unwrap();
            viewer.unwrap();
            let (host, _) = HostSession::new(
                pair.host,
                support::resources(Arc::new(Mutex::new(Vec::new())), 32, 32),
                Box::new(support::HostUi::default()),
            )
            .unwrap();
            let (host, features) = host.with_features(FeatureOptions::default());
            let mut events = features.subscribe();
            let exercise = async {
                snapshot.wrap_next_stream.store(true, Ordering::SeqCst);
                let (sender, mut receiver) = pair
                    .viewer
                    .open_channel(ChannelKind::Chat)
                    .await
                    .unwrap();
                sender
                    .send_wait(wire::SessionMessage {
                        payload: Some(Payload::ChatMessage(wire::ChatMessage {
                            text: "before closure".into(),
                        })),
                    })
                    .await
                    .unwrap();
                assert!(
                    matches!(events.recv().await.unwrap(), FeatureEvent::Chat(text) if text == "before closure")
                );
                sender.finish().await.unwrap();
                let reply = receiver.recv().await;
                let event = events.try_recv();
                assert!(
                    matches!(event, Err(tokio::sync::broadcast::error::TryRecvError::Empty)),
                    "{event:?}"
                );
                assert!(
                    matches!(reply, Err(kd_session::Error::EmptyChannel)),
                    "{reply:?}"
                );
                assert!(
                    snapshot.observed.load(Ordering::SeqCst),
                    "expected the feature task to observe the closing snapshot"
                );
                assert_eq!(pair.viewer.end(), SessionEnd::Open);
                pair.viewer.close(wire::CloseReason::Normal).await.unwrap();
                pair.viewer.shutdown().await;
            };
            let (end, ()) = tokio::join!(host.run(), exercise);
            assert_eq!(end.unwrap(), SessionEnd::Closed(wire::CloseReason::Normal));
        })
        .await;
}

#[cfg(feature = "screen")]
mod annotation {
    use super::*;
    use kd_assist::annotation::{Overlay, Update};
    use kd_proto::v1::CloseReason;

    #[derive(Default)]
    struct FakeOverlay(Mutex<Vec<Update>>);

    impl Overlay for FakeOverlay {
        fn apply(&self, update: Update) -> kd_assist::Result<()> {
            self.0.lock().unwrap().push(update);
            Ok(())
        }
    }

    struct Connected {
        host: tokio::task::JoinHandle<kd_session::Result<SessionEnd>>,
        viewer: tokio::task::JoinHandle<kd_session::Result<SessionEnd>>,
        host_handle: HostHandle,
        viewer_handle: ViewerHandle,
        host_state: tokio::sync::watch::Receiver<AnnotationStatus>,
        send: AnnotationSender,
    }

    impl Connected {
        async fn open(board: AnnotationHost, collaboration: &CollaborationHost) -> Self {
            let mut pair = support::pair(Default::default()).await;
            let policy = support::policy(true);
            policy.lock().unwrap().permissions.push(P::Annotation);
            let mut host_hello = host_hello(&RegistryEncoderFactory);
            advertise_annotation(&mut host_hello);
            let mut viewer_hello = viewer_hello(&[P::View, P::Input]);
            advertise_annotation(&mut viewer_hello);
            assert!(
                !viewer_hello
                    .requested_permissions
                    .contains(&(P::Annotation as i32))
            );
            let host_ui = support::HostUi::default();
            let viewer_ui = support::ViewerUi::default();
            let (host_ready, viewer_ready) = tokio::join!(
                pair.host.authenticate_host(host_hello, policy, &host_ui),
                pair.viewer
                    .authenticate_viewer(viewer_hello, &viewer_ui, &mut pair.viewer_cache),
            );
            assert!(host_ready.unwrap().permissions.contains(&P::Annotation));
            assert!(viewer_ready.unwrap().permissions.contains(&P::Annotation));
            let (host, host_handle) = HostSession::new(
                pair.host,
                support::resources(Arc::default(), 32, 32),
                Box::new(host_ui),
            )
            .unwrap();
            let (host, host_features) = host
                .with_collaboration(collaboration.clone(), "viewer".into())
                .with_features(FeatureOptions {
                    annotation: Some(board),
                    ..Default::default()
                });
            let (viewer, viewer_handle, _) = ViewerSession::new(pair.viewer).unwrap();
            let (viewer, viewer_features) = viewer.with_features(Default::default());
            let send = viewer_features.annotation().unwrap();
            let host_state = host_features.host_annotation().unwrap();
            let host = tokio::task::spawn_local(host.run());
            let viewer = tokio::task::spawn_local(viewer.run());
            tokio::time::timeout(
                Duration::from_secs(5),
                send.status().wait_for(|state| state.available),
            )
            .await
            .unwrap()
            .unwrap();
            Self {
                host,
                viewer,
                host_handle,
                viewer_handle,
                host_state,
                send,
            }
        }

        async fn stroke(&self) {
            let display = self.viewer_handle.wait_displays().await.unwrap().displays[0].id;
            self.send
                .start(
                    display,
                    AnnotationStyle {
                        tool: AnnotationTool::Pen,
                        rgba: 0xff0000ff,
                        width_px: 4.0,
                        fade_after_ms: 0,
                    },
                    AnnotationPoint { x: 0.1, y: 0.2 },
                )
                .await
                .unwrap();
            self.send
                .points(vec![AnnotationPoint { x: 0.4, y: 0.5 }])
                .await
                .unwrap();
            self.send
                .points(vec![AnnotationPoint { x: 0.7, y: 0.8 }])
                .await
                .unwrap();
            self.send.end().await.unwrap();
        }

        async fn close(self) {
            self.viewer_handle.close(CloseReason::Normal).await.unwrap();
            self.viewer.await.unwrap().unwrap();
            self.host.await.unwrap().unwrap();
        }
    }

    #[tokio::test(start_paused = true)]
    async fn ordered_strokes_shared_clear_independent_revocation_and_host_close() {
        LocalSet::new()
            .run_until(async {
                let overlay = Arc::new(FakeOverlay::default());
                let board = AnnotationHost::new(overlay.clone());
                let collaboration = CollaborationHost::default();
                let first = Connected::open(board.clone(), &collaboration).await;
                let second = Connected::open(board.clone(), &collaboration).await;
                first.stroke().await;
                second.stroke().await;
                support::wait_for(|| {
                    overlay
                        .0
                        .lock()
                        .unwrap()
                        .iter()
                        .filter(|u| matches!(u, Update::End { .. }))
                        .count()
                        == 2
                })
                .await;
                {
                    let updates = overlay.0.lock().unwrap();
                    let batches = updates
                        .iter()
                        .filter_map(|update| match update {
                            Update::Points { points, .. } => Some(points.as_slice()),
                            _ => None,
                        })
                        .collect::<Vec<_>>();
                    assert_eq!(batches.len(), 2);
                    assert!(batches.iter().all(|points| *points
                        == [
                            AnnotationPoint { x: 0.4, y: 0.5 },
                            AnnotationPoint { x: 0.7, y: 0.8 },
                        ]));
                    assert_ne!(
                        updates
                            .iter()
                            .find_map(|u| if let Update::Start { owner, .. } = u {
                                Some(owner)
                            } else {
                                None
                            }),
                        updates
                            .iter()
                            .rev()
                            .find_map(|u| if let Update::Start { owner, .. } = u {
                                Some(owner)
                            } else {
                                None
                            }),
                    );
                }
                assert!(first.host_state.borrow().active && second.host_state.borrow().active);

                let first_revision = first.send.status().borrow().revision;
                let second_revision = second.send.status().borrow().revision;
                first
                    .viewer_handle
                    .collaboration()
                    .unwrap()
                    .request_control()
                    .await
                    .unwrap();
                first.send.clear().await.unwrap();
                support::wait_for(|| {
                    first.send.status().borrow().revision > first_revision
                        && second.send.status().borrow().revision > second_revision
                })
                .await;
                assert!(!first.host_state.borrow().active && !second.host_state.borrow().active);
                assert!(matches!(
                    overlay.0.lock().unwrap().last(),
                    Some(Update::Clear)
                ));

                first.stroke().await;
                support::wait_for(|| first.host_state.borrow().active).await;
                first
                    .host_handle
                    .set_permissions(vec![P::View, P::Input])
                    .await
                    .unwrap();
                support::wait_for(|| !first.send.status().borrow().available).await;
                assert!(first.viewer_handle.permissions().contains(&P::Input));
                assert!(matches!(
                    first
                        .send
                        .points(vec![AnnotationPoint { x: 0.5, y: 0.5 }])
                        .await,
                    Err(kd_session::Error::PermissionDenied)
                ));
                assert!(matches!(
                    overlay.0.lock().unwrap().last(),
                    Some(Update::Remove { .. })
                ));
                assert!(second.send.status().borrow().available);

                second.stroke().await;
                support::wait_for(|| second.host_state.borrow().active).await;
                let start_count = || {
                    overlay
                        .0
                        .lock()
                        .unwrap()
                        .iter()
                        .filter(|u| matches!(u, Update::Start { .. }))
                        .count()
                };
                let before = start_count();
                board.close().unwrap();
                support::wait_for(|| {
                    first.send.status().borrow().closed && second.send.status().borrow().closed
                })
                .await;
                assert!(!second.host_state.borrow().active);
                assert!(matches!(
                    second.send.clear().await,
                    Err(kd_session::Error::PermissionDenied)
                ));
                assert_eq!(start_count(), before);
                assert!(
                    overlay
                        .0
                        .lock()
                        .unwrap()
                        .iter()
                        .filter(|u| matches!(u, Update::Clear))
                        .count()
                        >= 2
                );

                first.close().await;
                second.close().await;
            })
            .await;
    }
}
