use std::{
    collections::{HashMap, HashSet},
    path::Path,
    sync::{Arc, Mutex},
    time::Duration,
};

use kd_fs::{
    CHUNK_SIZE, Direction, EngineHandle, FileService, MessageChannel, ServiceOptions, TaskId,
    TransferEngine, TransferEvent, TransferTask, message_channel,
};
use kd_proto::v1::{ConflictPolicy, FileErrorCode, session_message::Payload};
use tokio::{sync::broadcast, task::JoinHandle};

#[derive(Default)]
struct Trace {
    upload_chunks: Vec<(u64, u64, usize)>,
    download_chunks: Vec<(u64, u64, usize)>,
    writes: Vec<(u64, String)>,
    reads: Vec<(u64, String, u64)>,
    active: HashMap<u64, bool>,
    maximum_active: usize,
    cancellations: usize,
}

struct Link {
    forward: JoinHandle<()>,
    reverse: JoinHandle<()>,
    service: JoinHandle<kd_fs::Result<()>>,
    trace: Arc<Mutex<Trace>>,
    service_handle: kd_fs::ServiceHandle,
}

impl Link {
    async fn disconnect(self) {
        self.forward.abort();
        self.reverse.abort();
        let _ = self.forward.await;
        let _ = self.reverse.await;
        let result = self.service.await.unwrap();
        assert!(result.is_ok() || matches!(result, Err(kd_fs::Error::Disconnected)));
    }
}

fn connect(root: &Path, slow: bool, lose_done: bool) -> (MessageChannel, Link) {
    let (client, mut client_bridge) = message_channel(1);
    let (mut server_bridge, server) = message_channel(1);
    let service = FileService::new(ServiceOptions {
        root: Some(root.to_owned()),
        allow_file_access: true,
    })
    .unwrap();
    let service_handle = service.handle();
    let service = tokio::spawn(service.run(server));
    let trace = Arc::new(Mutex::new(Trace::default()));
    let up_trace = trace.clone();
    let down_trace = trace.clone();
    let forward = tokio::spawn(async move {
        while let Some(message) = client_bridge.incoming.recv().await {
            let data = matches!(message.payload, Some(Payload::FileChunk(_)));
            {
                let mut trace = up_trace.lock().unwrap();
                match message.payload.as_ref() {
                    Some(Payload::OpenWrite(value)) => {
                        trace.writes.push((value.request_id, value.path.clone()));
                        trace.active.insert(value.request_id, true);
                    }
                    Some(Payload::OpenRead(value)) => {
                        trace
                            .reads
                            .push((value.request_id, value.path.clone(), value.offset));
                        trace.active.insert(value.request_id, false);
                    }
                    Some(Payload::FileChunk(value)) => {
                        trace
                            .upload_chunks
                            .push((value.request_id, value.offset, value.data.len()))
                    }
                    Some(Payload::FileDone(value))
                        if trace.active.get(&value.request_id) == Some(&false) =>
                    {
                        trace.active.remove(&value.request_id);
                    }
                    _ => {}
                }
                trace.maximum_active = trace.maximum_active.max(trace.active.len());
            }
            if data && slow {
                tokio::time::sleep(Duration::from_millis(2)).await;
            }
            if server_bridge.outgoing.send(message).await.is_err() {
                break;
            }
        }
    });
    let reverse = tokio::spawn(async move {
        while let Some(message) = server_bridge.incoming.recv().await {
            let data = matches!(message.payload, Some(Payload::FileChunk(_)));
            let done = matches!(message.payload, Some(Payload::FileDone(_)));
            {
                let mut trace = down_trace.lock().unwrap();
                match message.payload.as_ref() {
                    Some(Payload::FileChunk(value)) => trace.download_chunks.push((
                        value.request_id,
                        value.offset,
                        value.data.len(),
                    )),
                    Some(Payload::FileDone(value))
                        if trace.active.get(&value.request_id) == Some(&true) =>
                    {
                        trace.active.remove(&value.request_id);
                    }
                    Some(Payload::FileAck(value)) if value.skipped => {
                        trace.active.remove(&value.request_id);
                    }
                    Some(Payload::FileError(value)) => {
                        trace.active.remove(&value.request_id);
                        if value.code == FileErrorCode::Cancelled as i32 {
                            trace.cancellations += 1;
                        }
                    }
                    _ => {}
                }
            }
            if lose_done && done {
                break;
            }
            if data && slow {
                tokio::time::sleep(Duration::from_millis(2)).await;
            }
            if client_bridge.outgoing.send(message).await.is_err() {
                break;
            }
        }
    });
    (
        client,
        Link {
            forward,
            reverse,
            service,
            trace,
            service_handle,
        },
    )
}

fn start_engine(
    root: &Path,
    channel: MessageChannel,
) -> (
    EngineHandle,
    broadcast::Receiver<TransferEvent>,
    JoinHandle<kd_fs::Result<()>>,
) {
    let engine = TransferEngine::new(root, channel).unwrap();
    let handle = engine.handle();
    let events = handle.subscribe();
    (handle, events, tokio::spawn(engine.run()))
}

async fn event(events: &mut broadcast::Receiver<TransferEvent>) -> TransferEvent {
    tokio::time::timeout(Duration::from_secs(60), async {
        loop {
            match events.recv().await {
                Ok(event) => return event,
                Err(broadcast::error::RecvError::Lagged(_)) => continue,
                Err(error) => panic!("event stream closed: {error}"),
            }
        }
    })
    .await
    .expect("event timed out")
}

async fn completed(events: &mut broadcast::Receiver<TransferEvent>, id: TaskId) -> (usize, usize) {
    loop {
        match event(events).await {
            TransferEvent::Completed {
                task_id,
                files,
                skipped,
            } if task_id == id => return (files, skipped),
            TransferEvent::Failed { message, .. } => panic!("transfer failed: {message}"),
            TransferEvent::Cancelled { .. } => panic!("unexpected cancellation"),
            _ => {}
        }
    }
}

fn task(
    direction: Direction,
    sources: &[&str],
    destination: &str,
    policy: ConflictPolicy,
) -> TransferTask {
    TransferTask {
        direction,
        sources: sources.iter().map(|s| (*s).into()).collect(),
        destination: destination.into(),
        conflict_policy: policy,
    }
}

fn assert_same(left: &Path, right: &Path) {
    assert_eq!(
        blake3::hash(&std::fs::read(left).unwrap()),
        blake3::hash(&std::fs::read(right).unwrap())
    );
}

async fn settled_partial_offset(path: &Path) -> u64 {
    let file = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(path)
        .unwrap();
    tokio::time::timeout(Duration::from_secs(15), async {
        loop {
            if file.try_lock().is_ok() {
                return file.metadata().unwrap().len();
            }
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    })
    .await
    .expect("partial writer did not close after disconnect")
}

async fn stop(handle: EngineHandle, engine: JoinHandle<kd_fs::Result<()>>, link: Link) {
    handle.shutdown().unwrap();
    engine.await.unwrap().unwrap();
    link.disconnect().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn round_trip_files_empty_unicode_large_and_folder_tree() {
    let local = tempfile::tempdir().unwrap();
    let remote = tempfile::tempdir().unwrap();
    std::fs::create_dir_all(local.path().join("tree/深层/empty directory")).unwrap();
    std::fs::create_dir(local.path().join("received")).unwrap();
    let mut large = vec![0x5a; 50 * 1024 * 1024];
    large[CHUNK_SIZE - 1] = 17;
    let last = large.len() - 1;
    large[last] = 29;
    for (name, data) in [
        ("single", b"hello".as_slice()),
        ("empty", b""),
        ("中文 file.txt", "文件内容".as_bytes()),
        ("large", large.as_slice()),
        ("tree/深层/file name", b"nested"),
    ] {
        std::fs::write(local.path().join(name), data).unwrap();
    }
    let (channel, link) = connect(remote.path(), false, false);
    let (handle, mut events, engine) = start_engine(local.path(), channel);
    let sources = ["single", "empty", "中文 file.txt", "large", "tree"];
    let upload = handle
        .enqueue(task(
            Direction::Upload,
            &sources,
            "",
            ConflictPolicy::Overwrite,
        ))
        .unwrap();
    assert_eq!(completed(&mut events, upload).await, (5, 0));
    let download = handle
        .enqueue(task(
            Direction::Download,
            &sources,
            "received",
            ConflictPolicy::Overwrite,
        ))
        .unwrap();
    assert_eq!(completed(&mut events, download).await, (5, 0));
    for name in [
        "single",
        "empty",
        "中文 file.txt",
        "large",
        "tree/深层/file name",
    ] {
        assert_same(&local.path().join(name), &remote.path().join(name));
        assert_same(
            &local.path().join(name),
            &local.path().join("received").join(name),
        );
        assert!(!remote.path().join(format!("{name}.kdpart")).exists());
    }
    assert!(
        local
            .path()
            .join("received/tree/深层/empty directory")
            .is_dir()
    );
    {
        let trace = link.trace.lock().unwrap();
        assert_eq!(trace.maximum_active, 2);
        assert!(
            trace
                .upload_chunks
                .iter()
                .chain(&trace.download_chunks)
                .all(|(_, _, size)| *size <= CHUNK_SIZE)
        );
        assert_eq!(
            trace.upload_chunks.iter().map(|(_, _, n)| n).sum::<usize>(),
            50 * 1024 * 1024 + 5 + "文件内容".len() + 6
        );
    }
    stop(handle, engine, link).await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn all_conflict_policies_work_in_both_directions_with_apply_to_all() {
    for direction in [Direction::Upload, Direction::Download] {
        for policy in [
            ConflictPolicy::Overwrite,
            ConflictPolicy::Skip,
            ConflictPolicy::Rename,
            ConflictPolicy::Ask,
        ] {
            let local = tempfile::tempdir().unwrap();
            let remote = tempfile::tempdir().unwrap();
            std::fs::create_dir(local.path().join("out")).unwrap();
            let (source, destination) = match direction {
                Direction::Upload => (local.path().to_owned(), remote.path().to_owned()),
                Direction::Download => (remote.path().to_owned(), local.path().join("out")),
            };
            for name in ["名字.ext", "other"] {
                std::fs::write(source.join(name), b"new content").unwrap();
                std::fs::write(destination.join(name), b"old content").unwrap();
            }
            std::fs::write(destination.join("名字 (1).ext"), b"reserved").unwrap();
            let (channel, link) = connect(remote.path(), false, false);
            let (handle, mut events, engine) = start_engine(local.path(), channel);
            let id = handle
                .enqueue(task(
                    direction,
                    &["名字.ext", "other"],
                    if direction == Direction::Upload {
                        ""
                    } else {
                        "out"
                    },
                    policy,
                ))
                .unwrap();
            let mut prompted = false;
            let (files, skipped) = loop {
                match event(&mut events).await {
                    TransferEvent::Conflict {
                        task_id,
                        conflict_id,
                        ..
                    } => {
                        if !prompted {
                            handle
                                .resolve_conflict(
                                    task_id,
                                    conflict_id,
                                    ConflictPolicy::Rename,
                                    true,
                                )
                                .unwrap();
                            prompted = true;
                        }
                    }
                    TransferEvent::Completed {
                        task_id,
                        files,
                        skipped,
                    } if task_id == id => break (files, skipped),
                    TransferEvent::Failed { message, .. } => {
                        panic!("{direction:?}/{policy:?}: {message}")
                    }
                    _ => {}
                }
            };
            assert_eq!(files, 2);
            assert_eq!(skipped, if policy == ConflictPolicy::Skip { 2 } else { 0 });
            assert_eq!(prompted, policy == ConflictPolicy::Ask);
            let original = std::fs::read(destination.join("名字.ext")).unwrap();
            assert_eq!(
                original,
                if policy == ConflictPolicy::Overwrite {
                    b"new content"
                } else {
                    b"old content"
                }
            );
            if matches!(policy, ConflictPolicy::Rename | ConflictPolicy::Ask) {
                assert_eq!(
                    std::fs::read(destination.join("名字 (2).ext")).unwrap(),
                    b"new content"
                );
                assert_eq!(
                    std::fs::read(destination.join("other (1)")).unwrap(),
                    b"new content"
                );
            }
            stop(handle, engine, link).await;
        }
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn reconnect_resumes_exactly_at_partial_length_and_keeps_completed_files() {
    for direction in [Direction::Upload, Direction::Download] {
        let local = tempfile::tempdir().unwrap();
        let remote = tempfile::tempdir().unwrap();
        std::fs::create_dir(local.path().join("out")).unwrap();
        let source = if direction == Direction::Upload {
            local.path()
        } else {
            remote.path()
        };
        std::fs::write(source.join("small"), b"complete first").unwrap();
        std::fs::write(source.join("large"), vec![91; 12 * 1024 * 1024]).unwrap();
        let (channel, link) = connect(remote.path(), true, false);
        let (handle, mut events, engine) = start_engine(local.path(), channel);
        let id = handle
            .enqueue(task(
                direction,
                &["small", "large"],
                if direction == Direction::Upload {
                    ""
                } else {
                    "out"
                },
                ConflictPolicy::Overwrite,
            ))
            .unwrap();
        loop {
            if matches!(event(&mut events).await, TransferEvent::Progress(p) if p.current_file == "large" && p.completed_bytes >= (CHUNK_SIZE * 5) as u64)
            {
                break;
            }
        }
        link.disconnect().await;
        let destination = if direction == Direction::Upload {
            remote.path().to_owned()
        } else {
            local.path().join("out")
        };
        let offset = settled_partial_offset(&destination.join("large.kdpart")).await;
        assert!(offset > 0 && offset < 12 * 1024 * 1024);
        assert!(destination.join("small").exists());
        let (channel, next_link) = connect(remote.path(), false, false);
        handle.reconnect(channel).unwrap();
        assert_eq!(completed(&mut events, id).await, (2, 0));
        assert_same(&source.join("large"), &destination.join("large"));
        {
            let trace = next_link.trace.lock().unwrap();
            let chunks = if direction == Direction::Upload {
                &trace.upload_chunks
            } else {
                &trace.download_chunks
            };
            assert_eq!(chunks.first().unwrap().1, offset);
            assert_eq!(
                chunks.iter().map(|(_, _, n)| *n as u64).sum::<u64>(),
                12 * 1024 * 1024 - offset
            );
            assert!(trace.writes.iter().all(|(_, path)| path != "small"));
            assert!(
                trace.reads.iter().all(|(_, path, offset)| path != "small"
                    || *offset == b"complete first".len() as u64)
            );
        }
        stop(handle, engine, next_link).await;
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn pause_resume_cancel_and_fifo_queue_preserve_partials() {
    for direction in [Direction::Upload, Direction::Download] {
        let local = tempfile::tempdir().unwrap();
        let remote = tempfile::tempdir().unwrap();
        std::fs::create_dir(local.path().join("out")).unwrap();
        let source = if direction == Direction::Upload {
            local.path()
        } else {
            remote.path()
        };
        std::fs::write(source.join("large"), vec![73; 8 * 1024 * 1024]).unwrap();
        std::fs::write(source.join("next"), b"queued").unwrap();
        let destination = if direction == Direction::Upload {
            ""
        } else {
            "out"
        };
        let destination_root = if direction == Direction::Upload {
            remote.path().to_owned()
        } else {
            local.path().join("out")
        };
        let (channel, link) = connect(remote.path(), true, false);
        let (handle, mut events, engine) = start_engine(local.path(), channel);
        let id = handle
            .enqueue(task(
                direction,
                &["large"],
                destination,
                ConflictPolicy::Overwrite,
            ))
            .unwrap();
        let queued = handle
            .enqueue(task(
                direction,
                &["next"],
                destination,
                ConflictPolicy::Overwrite,
            ))
            .unwrap();
        loop {
            if matches!(event(&mut events).await, TransferEvent::Progress(p) if p.completed_bytes >= CHUNK_SIZE as u64)
            {
                break;
            }
        }
        handle.pause(id).unwrap();
        tokio::time::timeout(Duration::from_secs(15), async {
            while link.trace.lock().unwrap().cancellations == 0 {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .unwrap();
        assert!(!destination_root.join("next").exists());
        let offset = std::fs::metadata(destination_root.join("large.kdpart"))
            .unwrap()
            .len();
        assert!(offset > 0);
        handle.resume(id).unwrap();
        loop {
            if matches!(event(&mut events).await, TransferEvent::Progress(p) if p.completed_bytes > offset + CHUNK_SIZE as u64)
            {
                break;
            }
        }
        handle.cancel(id).unwrap();
        loop {
            if matches!(event(&mut events).await, TransferEvent::Cancelled { task_id } if task_id == id)
            {
                break;
            }
        }
        assert_eq!(completed(&mut events, queued).await, (1, 0));
        assert!(!destination_root.join("large").exists());
        let retained = std::fs::metadata(destination_root.join("large.kdpart"))
            .unwrap()
            .len();
        assert!(retained >= offset && retained < 8 * 1024 * 1024);
        let retry = handle
            .enqueue(task(
                direction,
                &["large"],
                destination,
                ConflictPolicy::Overwrite,
            ))
            .unwrap();
        assert_eq!(completed(&mut events, retry).await, (1, 0));
        assert_same(&source.join("large"), &destination_root.join("large"));
        stop(handle, engine, link).await;
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn corrupt_existing_prefix_is_rejected_in_both_directions() {
    for direction in [Direction::Upload, Direction::Download] {
        let local = tempfile::tempdir().unwrap();
        let remote = tempfile::tempdir().unwrap();
        std::fs::create_dir(local.path().join("out")).unwrap();
        let source = if direction == Direction::Upload {
            local.path()
        } else {
            remote.path()
        };
        let destination = if direction == Direction::Upload {
            remote.path().to_owned()
        } else {
            local.path().join("out")
        };
        std::fs::write(source.join("file"), b"correct contents").unwrap();
        std::fs::write(destination.join("file.kdpart"), b"wrong").unwrap();
        let (channel, link) = connect(remote.path(), false, false);
        let (handle, mut events, engine) = start_engine(local.path(), channel);
        let id = handle
            .enqueue(task(
                direction,
                &["file"],
                if direction == Direction::Upload {
                    ""
                } else {
                    "out"
                },
                ConflictPolicy::Overwrite,
            ))
            .unwrap();
        loop {
            match event(&mut events).await {
                TransferEvent::Failed { task_id, code, .. } if task_id == id => {
                    assert_eq!(code, FileErrorCode::ChecksumMismatch);
                    break;
                }
                TransferEvent::Completed { .. } => panic!("corrupt prefix accepted"),
                _ => {}
            }
        }
        assert!(!destination.join("file").exists());
        assert_eq!(
            std::fs::read(destination.join("file.kdpart")).unwrap(),
            b"wrong"
        );
        stop(handle, engine, link).await;
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn lost_completion_ack_probes_committed_file_without_resending_data() {
    let local = tempfile::tempdir().unwrap();
    let remote = tempfile::tempdir().unwrap();
    std::fs::write(local.path().join("file"), vec![33; 1024 * 1024]).unwrap();
    let (channel, link) = connect(remote.path(), false, true);
    let (handle, mut events, engine) = start_engine(local.path(), channel);
    let id = handle
        .enqueue(task(
            Direction::Upload,
            &["file"],
            "",
            ConflictPolicy::Overwrite,
        ))
        .unwrap();
    loop {
        if matches!(event(&mut events).await, TransferEvent::Disconnected) {
            break;
        }
    }
    link.disconnect().await;
    assert_same(&local.path().join("file"), &remote.path().join("file"));
    let (channel, next) = connect(remote.path(), false, false);
    handle.reconnect(channel).unwrap();
    assert_eq!(completed(&mut events, id).await, (1, 0));
    {
        let trace = next.trace.lock().unwrap();
        assert!(trace.upload_chunks.is_empty());
        assert!(trace.download_chunks.is_empty());
        assert_eq!(trace.reads[0].2, 1024 * 1024);
    }
    stop(handle, engine, next).await;
}

#[tokio::test]
async fn browser_operations_use_the_same_message_adapter() {
    let local = tempfile::tempdir().unwrap();
    let remote = tempfile::tempdir().unwrap();
    let (channel, link) = connect(remote.path(), false, false);
    let (handle, _, engine) = start_engine(local.path(), channel);
    handle.mkdir("folder").await.unwrap();
    assert_eq!(
        handle.stat("folder").await.unwrap().kind,
        kd_proto::v1::FileKind::Directory as i32
    );
    handle.rename("folder", "renamed").await.unwrap();
    let listing = handle.list_dir("").await.unwrap();
    assert_eq!(
        listing
            .iter()
            .map(|entry| entry.name.as_str())
            .collect::<HashSet<_>>(),
        HashSet::from(["renamed"])
    );
    handle.remove("renamed", false).await.unwrap();
    assert!(handle.list_dir("").await.unwrap().is_empty());
    stop(handle, engine, link).await;
}

#[tokio::test]
async fn corrupted_download_completion_preserves_the_existing_destination() {
    use kd_proto::v1::{self as proto, SessionMessage};
    let local = tempfile::tempdir().unwrap();
    std::fs::create_dir(local.path().join("out")).unwrap();
    std::fs::write(local.path().join("out/file"), b"original").unwrap();
    let (channel, mut peer) = message_channel(1);
    let peer_job = tokio::spawn(async move {
        while let Some(message) = peer.incoming.recv().await {
            let responses = match message.payload.unwrap() {
                Payload::Stat(request) => vec![Payload::StatResult(proto::StatResult {
                    request_id: request.request_id,
                    entry: Some(proto::FileEntry {
                        name: "file".into(),
                        relative_path: "file".into(),
                        size: 4,
                        kind: proto::FileKind::Regular as i32,
                        ..Default::default()
                    }),
                })],
                Payload::OpenRead(request) => vec![
                    Payload::FileAck(proto::FileAck {
                        request_id: request.request_id,
                        path: request.path,
                        prefix_checksum: blake3::hash(b"").as_bytes().to_vec(),
                        total_size: 4,
                        ..Default::default()
                    }),
                    Payload::FileChunk(proto::FileChunk {
                        request_id: request.request_id,
                        offset: 0,
                        data: b"data".to_vec(),
                    }),
                    Payload::FileDone(proto::FileDone {
                        request_id: request.request_id,
                        algorithm: proto::ChecksumAlgorithm::Blake3 as i32,
                        checksum: vec![0; 32],
                    }),
                ],
                Payload::FileError(error) => {
                    assert_eq!(error.code, FileErrorCode::ChecksumMismatch as i32);
                    return;
                }
                _ => panic!("unexpected request"),
            };
            for payload in responses {
                peer.outgoing
                    .send(SessionMessage {
                        payload: Some(payload),
                    })
                    .await
                    .unwrap();
            }
        }
        panic!("missing checksum rejection");
    });
    let (handle, mut events, engine) = start_engine(local.path(), channel);
    let id = handle
        .enqueue(task(
            Direction::Download,
            &["file"],
            "out",
            ConflictPolicy::Overwrite,
        ))
        .unwrap();
    loop {
        match event(&mut events).await {
            TransferEvent::Failed { task_id, code, .. } if task_id == id => {
                assert_eq!(code, FileErrorCode::ChecksumMismatch);
                break;
            }
            TransferEvent::Completed { .. } => panic!("corrupt checksum accepted"),
            _ => {}
        }
    }
    peer_job.await.unwrap();
    assert_eq!(
        std::fs::read(local.path().join("out/file")).unwrap(),
        b"original"
    );
    assert_eq!(
        std::fs::read(local.path().join("out/file.kdpart")).unwrap(),
        b"data"
    );
    handle.shutdown().unwrap();
    engine.await.unwrap().unwrap();
}

#[tokio::test]
async fn receiver_local_approval_completes_controller_ask_without_another_reply() {
    let local = tempfile::tempdir().unwrap();
    let remote = tempfile::tempdir().unwrap();
    std::fs::write(local.path().join("file"), b"new").unwrap();
    std::fs::write(remote.path().join("file"), b"old").unwrap();
    let (channel, link) = connect(remote.path(), false, false);
    let mut local_events = link.service_handle.subscribe();
    let (handle, mut events, engine) = start_engine(local.path(), channel);
    let id = handle
        .enqueue(task(Direction::Upload, &["file"], "", ConflictPolicy::Ask))
        .unwrap();
    let kd_fs::ServiceEvent::Conflict { request_id, .. } =
        tokio::time::timeout(Duration::from_secs(15), local_events.recv())
            .await
            .unwrap()
            .unwrap();
    link.service_handle
        .resolve_conflict(request_id, ConflictPolicy::Overwrite, false)
        .await
        .unwrap();
    assert_eq!(completed(&mut events, id).await, (1, 0));
    assert_eq!(std::fs::read(remote.path().join("file")).unwrap(), b"new");
    stop(handle, engine, link).await;
}
