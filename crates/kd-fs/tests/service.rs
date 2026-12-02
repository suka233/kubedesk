use std::{path::Path, time::Duration};

use kd_fs::{
    CHUNK_SIZE, DIRECTORY_PAGE_SIZE, FileService, MessageChannel, ServiceOptions, message_channel,
};
use kd_proto::v1::{self as proto, session_message::Payload};

fn start(
    root: Option<&Path>,
    allowed: bool,
) -> (
    MessageChannel,
    kd_fs::ServiceHandle,
    tokio::task::JoinHandle<kd_fs::Result<()>>,
) {
    let (client, channel) = message_channel(1);
    let service = FileService::new(ServiceOptions {
        root: root.map(Path::to_owned),
        allow_file_access: allowed,
    })
    .unwrap();
    let handle = service.handle();
    (client, handle, tokio::spawn(service.run(channel)))
}

async fn send(channel: &MessageChannel, payload: Payload) {
    channel
        .outgoing
        .send(proto::SessionMessage {
            payload: Some(payload),
        })
        .await
        .unwrap();
}

async fn recv(channel: &mut MessageChannel) -> Payload {
    tokio::time::timeout(Duration::from_secs(15), channel.incoming.recv())
        .await
        .unwrap()
        .unwrap()
        .payload
        .unwrap()
}

fn error(payload: Payload, code: proto::FileErrorCode) {
    assert!(matches!(payload, Payload::FileError(value) if value.code == code as i32));
}

#[tokio::test]
async fn read_and_write_grants_are_independent() {
    let root = tempfile::tempdir().unwrap();
    std::fs::write(root.path().join("file.txt"), b"text").unwrap();
    let (mut channel, handle, service) = start(Some(root.path()), false);
    handle.set_permissions(true, false);
    send(
        &channel,
        Payload::ListDir(proto::ListDir {
            request_id: 2,
            path: String::new(),
        }),
    )
    .await;
    assert!(matches!(recv(&mut channel).await, Payload::DirListing(_)));
    send(
        &channel,
        Payload::OpenWrite(proto::OpenWrite {
            request_id: 4,
            path: "new.txt".into(),
            total_size: 0,
            conflict_policy: proto::ConflictPolicy::Overwrite as i32,
            ..Default::default()
        }),
    )
    .await;
    error(
        recv(&mut channel).await,
        proto::FileErrorCode::PermissionDenied,
    );
    handle.set_permissions(false, true);
    send(
        &channel,
        Payload::Stat(proto::Stat {
            request_id: 6,
            path: "file.txt".into(),
        }),
    )
    .await;
    error(
        recv(&mut channel).await,
        proto::FileErrorCode::PermissionDenied,
    );
    send(
        &channel,
        Payload::Mkdir(proto::Mkdir {
            request_id: 8,
            path: "folder".into(),
        }),
    )
    .await;
    assert!(matches!(recv(&mut channel).await, Payload::FileAck(_)));
    drop(channel);
    service.await.unwrap().unwrap();
}

#[tokio::test]
async fn browse_paginate_stat_and_manage_directories() {
    let root = tempfile::tempdir().unwrap();
    for i in 0..1001 {
        std::fs::write(root.path().join(format!("item-{i}")), b"x").unwrap();
    }
    let (mut channel, _, service) = start(Some(root.path()), true);
    send(
        &channel,
        Payload::ListDir(proto::ListDir {
            request_id: 2,
            path: "".into(),
        }),
    )
    .await;
    let mut count = 0;
    let mut pages = 0;
    loop {
        let Payload::DirListing(listing) = recv(&mut channel).await else {
            panic!("expected listing");
        };
        assert!(listing.entries.len() <= DIRECTORY_PAGE_SIZE);
        assert_eq!(listing.request_id, 2);
        count += listing.entries.len();
        pages += 1;
        if listing.complete {
            break;
        }
    }
    assert_eq!((count, pages), (1001, 3));
    send(
        &channel,
        Payload::Stat(proto::Stat {
            request_id: 4,
            path: "item-0".into(),
        }),
    )
    .await;
    assert!(
        matches!(recv(&mut channel).await, Payload::StatResult(value) if value.entry.as_ref().unwrap().size == 1)
    );
    send(
        &channel,
        Payload::Mkdir(proto::Mkdir {
            request_id: 6,
            path: "folder".into(),
        }),
    )
    .await;
    assert!(matches!(recv(&mut channel).await, Payload::FileAck(_)));
    send(
        &channel,
        Payload::Rename(proto::Rename {
            request_id: 8,
            from_path: "item-0".into(),
            to_path: "folder/新 名称".into(),
        }),
    )
    .await;
    assert!(matches!(recv(&mut channel).await, Payload::FileAck(_)));
    send(
        &channel,
        Payload::Rename(proto::Rename {
            request_id: 10,
            from_path: "item-1".into(),
            to_path: "item-2".into(),
        }),
    )
    .await;
    error(
        recv(&mut channel).await,
        proto::FileErrorCode::AlreadyExists,
    );
    send(
        &channel,
        Payload::Remove(proto::Remove {
            request_id: 12,
            path: "folder".into(),
            recursive: false,
        }),
    )
    .await;
    assert!(matches!(recv(&mut channel).await, Payload::FileError(_)));
    assert!(root.path().join("folder/新 名称").exists());
    send(
        &channel,
        Payload::Remove(proto::Remove {
            request_id: 14,
            path: "folder".into(),
            recursive: true,
        }),
    )
    .await;
    assert!(matches!(recv(&mut channel).await, Payload::FileAck(_)));
    assert!(!root.path().join("folder").exists());
    drop(channel);
    service.await.unwrap().unwrap();
}

#[tokio::test]
async fn permission_and_path_boundaries() {
    let root = tempfile::tempdir().unwrap();
    std::fs::write(root.path().join("visible"), b"safe").unwrap();
    let (mut channel, handle, service) = start(Some(root.path()), false);
    send(
        &channel,
        Payload::Stat(proto::Stat {
            request_id: 2,
            path: "visible".into(),
        }),
    )
    .await;
    error(
        recv(&mut channel).await,
        proto::FileErrorCode::PermissionDenied,
    );
    handle.set_allowed(true);
    for (index, path) in [
        "..",
        "../outside",
        "nested/../../outside",
        "/outside",
        "a\\..\\outside",
        "C:/outside",
        "a\0b",
    ]
    .into_iter()
    .enumerate()
    {
        send(
            &channel,
            Payload::Stat(proto::Stat {
                request_id: 4 + index as u64 * 2,
                path: path.into(),
            }),
        )
        .await;
        error(recv(&mut channel).await, proto::FileErrorCode::InvalidPath);
    }
    send(
        &channel,
        Payload::Stat(proto::Stat {
            request_id: 20,
            path: "./unused/../visible".into(),
        }),
    )
    .await;
    assert!(matches!(recv(&mut channel).await, Payload::StatResult(_)));
    send(
        &channel,
        Payload::Remove(proto::Remove {
            request_id: 22,
            path: "".into(),
            recursive: true,
        }),
    )
    .await;
    error(recv(&mut channel).await, proto::FileErrorCode::InvalidPath);
    drop(channel);
    service.await.unwrap().unwrap();
}

#[cfg(unix)]
#[tokio::test]
async fn symlinks_never_escape_or_modify_their_targets() {
    use std::os::unix::fs::symlink;
    let root = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    std::fs::write(outside.path().join("secret"), b"untouched").unwrap();
    symlink(outside.path(), root.path().join("escape")).unwrap();
    symlink(
        outside.path().join("secret"),
        root.path().join("file.kdpart"),
    )
    .unwrap();
    let (mut channel, _, service) = start(Some(root.path()), true);
    send(
        &channel,
        Payload::OpenRead(proto::OpenRead {
            request_id: 2,
            path: "escape/secret".into(),
            ..Default::default()
        }),
    )
    .await;
    assert!(matches!(recv(&mut channel).await, Payload::FileError(_)));
    send(
        &channel,
        Payload::OpenWrite(proto::OpenWrite {
            request_id: 4,
            path: "file".into(),
            total_size: 9,
            conflict_policy: proto::ConflictPolicy::Overwrite as i32,
            ..Default::default()
        }),
    )
    .await;
    assert!(matches!(recv(&mut channel).await, Payload::FileError(_)));
    send(
        &channel,
        Payload::Mkdir(proto::Mkdir {
            request_id: 6,
            path: "escape/new".into(),
        }),
    )
    .await;
    assert!(matches!(recv(&mut channel).await, Payload::FileError(_)));
    send(
        &channel,
        Payload::Remove(proto::Remove {
            request_id: 8,
            path: "escape".into(),
            recursive: true,
        }),
    )
    .await;
    assert!(matches!(recv(&mut channel).await, Payload::FileAck(_)));
    assert_eq!(
        std::fs::read(outside.path().join("secret")).unwrap(),
        b"untouched"
    );
    assert!(!outside.path().join("new").exists());
    drop(channel);
    service.await.unwrap().unwrap();
}

#[tokio::test]
async fn unrestricted_root_has_platform_shortcuts() {
    let (mut channel, _, service) = start(None, true);
    send(
        &channel,
        Payload::ListDir(proto::ListDir {
            request_id: 2,
            path: "".into(),
        }),
    )
    .await;
    let Payload::DirListing(listing) = recv(&mut channel).await else {
        panic!("expected listing");
    };
    assert!(listing.complete);
    #[cfg(unix)]
    assert!(
        listing
            .entries
            .iter()
            .any(|entry| entry.name == "/" && entry.relative_path == "root")
    );
    #[cfg(windows)]
    assert!(
        listing
            .entries
            .iter()
            .any(|entry| entry.name.ends_with(':'))
    );
    if let Some(entry) = listing.entries.into_iter().next() {
        send(
            &channel,
            Payload::Stat(proto::Stat {
                request_id: 4,
                path: entry.relative_path,
            }),
        )
        .await;
        assert!(matches!(recv(&mut channel).await, Payload::StatResult(_)));
    }
    drop(channel);
    service.await.unwrap().unwrap();
}

#[tokio::test]
async fn validate_offsets_checksums_limits_and_cancel_retention() {
    let root = tempfile::tempdir().unwrap();
    let (mut channel, handle, service) = start(Some(root.path()), true);
    let open = |id, path: &str| {
        Payload::OpenWrite(proto::OpenWrite {
            request_id: id,
            path: path.into(),
            total_size: 4,
            conflict_policy: proto::ConflictPolicy::Overwrite as i32,
            ..Default::default()
        })
    };
    send(&channel, open(2, "one")).await;
    assert!(
        matches!(recv(&mut channel).await, Payload::FileAck(value) if value.offset == 0 && value.prefix_checksum == blake3::hash(b"").as_bytes())
    );
    send(
        &channel,
        Payload::FileChunk(proto::FileChunk {
            request_id: 2,
            offset: 1,
            data: b"bad".to_vec(),
        }),
    )
    .await;
    error(
        recv(&mut channel).await,
        proto::FileErrorCode::InvalidOffset,
    );
    send(&channel, open(4, "one")).await;
    let _ = recv(&mut channel).await;
    send(
        &channel,
        Payload::FileChunk(proto::FileChunk {
            request_id: 4,
            offset: 0,
            data: b"ab".to_vec(),
        }),
    )
    .await;
    send(
        &channel,
        Payload::FileError(proto::FileError {
            request_id: 4,
            code: proto::FileErrorCode::Cancelled as i32,
        }),
    )
    .await;
    error(recv(&mut channel).await, proto::FileErrorCode::Cancelled);
    assert_eq!(
        std::fs::read(root.path().join("one.kdpart")).unwrap(),
        b"ab"
    );
    send(&channel, open(6, "one")).await;
    assert!(
        matches!(recv(&mut channel).await, Payload::FileAck(value) if value.offset == 2 && value.prefix_checksum == blake3::hash(b"ab").as_bytes())
    );
    send(
        &channel,
        Payload::FileChunk(proto::FileChunk {
            request_id: 6,
            offset: 2,
            data: b"cd".to_vec(),
        }),
    )
    .await;
    send(
        &channel,
        Payload::FileDone(proto::FileDone {
            request_id: 6,
            algorithm: proto::ChecksumAlgorithm::Blake3 as i32,
            checksum: vec![0; 32],
        }),
    )
    .await;
    error(
        recv(&mut channel).await,
        proto::FileErrorCode::ChecksumMismatch,
    );
    assert!(!root.path().join("one").exists());
    send(&channel, open(8, "one")).await;
    let _ = recv(&mut channel).await;
    send(&channel, open(10, "two")).await;
    let _ = recv(&mut channel).await;
    send(&channel, open(12, "three")).await;
    error(recv(&mut channel).await, proto::FileErrorCode::Busy);
    send(
        &channel,
        Payload::FileChunk(proto::FileChunk {
            request_id: 10,
            offset: 0,
            data: vec![0; CHUNK_SIZE + 1],
        }),
    )
    .await;
    error(
        recv(&mut channel).await,
        proto::FileErrorCode::InvalidOffset,
    );
    handle.set_allowed(false);
    error(
        recv(&mut channel).await,
        proto::FileErrorCode::PermissionDenied,
    );
    drop(channel);
    service.await.unwrap().unwrap();
}

#[tokio::test]
async fn read_prefix_is_checked_before_any_data_is_sent() {
    let root = tempfile::tempdir().unwrap();
    std::fs::write(root.path().join("data"), b"abcdefgh").unwrap();
    let (mut channel, _, service) = start(Some(root.path()), true);
    send(
        &channel,
        Payload::OpenRead(proto::OpenRead {
            request_id: 2,
            path: "data".into(),
            offset: 4,
            prefix_checksum: vec![0; 32],
            ..Default::default()
        }),
    )
    .await;
    error(
        recv(&mut channel).await,
        proto::FileErrorCode::ChecksumMismatch,
    );
    send(
        &channel,
        Payload::OpenRead(proto::OpenRead {
            request_id: 4,
            path: "data".into(),
            offset: 4,
            prefix_checksum: blake3::hash(b"abcd").as_bytes().to_vec(),
            ..Default::default()
        }),
    )
    .await;
    assert!(matches!(recv(&mut channel).await, Payload::FileAck(value) if value.offset == 4));
    assert!(
        matches!(recv(&mut channel).await, Payload::FileChunk(value) if value.offset == 4 && value.data == b"efgh")
    );
    let Payload::FileDone(done) = recv(&mut channel).await else {
        panic!("expected checksum");
    };
    assert_eq!(done.checksum, blake3::hash(b"abcdefgh").as_bytes());
    send(&channel, Payload::FileDone(done)).await;
    send(
        &channel,
        Payload::OpenRead(proto::OpenRead {
            request_id: 6,
            path: "data".into(),
            offset: 8,
            prefix_checksum: blake3::hash(b"abcdefgh").as_bytes().to_vec(),
            ..Default::default()
        }),
    )
    .await;
    let _ = recv(&mut channel).await;
    let Payload::FileDone(mut done) = recv(&mut channel).await else {
        panic!("expected completion");
    };
    done.checksum[0] ^= 1;
    send(&channel, Payload::FileDone(done)).await;
    error(
        recv(&mut channel).await,
        proto::FileErrorCode::ChecksumMismatch,
    );
    drop(channel);
    service.await.unwrap().unwrap();
}

#[tokio::test]
async fn local_conflict_approval_applies_to_all_pending_and_later_writes() {
    let root = tempfile::tempdir().unwrap();
    for name in ["one", "two"] {
        std::fs::write(root.path().join(name), b"old").unwrap();
    }
    let (mut channel, handle, service) = start(Some(root.path()), true);
    let mut events = handle.subscribe();
    for (id, name) in [(2, "one"), (4, "two")] {
        send(
            &channel,
            Payload::OpenWrite(proto::OpenWrite {
                request_id: id,
                path: name.into(),
                total_size: 3,
                conflict_policy: proto::ConflictPolicy::Ask as i32,
                ..Default::default()
            }),
        )
        .await;
        assert!(
            matches!(recv(&mut channel).await, Payload::FileConflict(value) if value.request_id == id)
        );
        assert!(
            matches!(events.recv().await.unwrap(), kd_fs::ServiceEvent::Conflict { request_id, .. } if request_id == id)
        );
    }
    assert!(
        handle
            .resolve_conflict(2, proto::ConflictPolicy::Ask, false)
            .await
            .is_err()
    );
    handle
        .resolve_conflict(2, proto::ConflictPolicy::Skip, true)
        .await
        .unwrap();
    for _ in 0..2 {
        assert!(matches!(recv(&mut channel).await, Payload::FileAck(value) if value.skipped));
    }
    send(
        &channel,
        Payload::FileConflictResolution(proto::FileConflictResolution {
            request_id: 2,
            policy: proto::ConflictPolicy::Overwrite as i32,
            apply_to_all: false,
        }),
    )
    .await;
    send(
        &channel,
        Payload::OpenWrite(proto::OpenWrite {
            request_id: 6,
            path: "one".into(),
            total_size: 3,
            conflict_policy: proto::ConflictPolicy::Ask as i32,
            ..Default::default()
        }),
    )
    .await;
    assert!(matches!(recv(&mut channel).await, Payload::FileAck(value) if value.skipped));
    assert_eq!(std::fs::read(root.path().join("one")).unwrap(), b"old");
    drop(channel);
    service.await.unwrap().unwrap();
}

#[tokio::test]
async fn invalid_request_ids_policies_and_resume_offsets_fail_closed() {
    let root = tempfile::tempdir().unwrap();
    std::fs::write(root.path().join("file.kdpart"), b"ab").unwrap();
    let (mut channel, _, service) = start(Some(root.path()), true);
    for (id, policy) in [(0, 1), (1, 1), (2, 0), (2, 1), (4, i32::MAX)] {
        send(
            &channel,
            Payload::OpenWrite(proto::OpenWrite {
                request_id: id,
                path: "file".into(),
                total_size: 4,
                conflict_policy: policy,
                ..Default::default()
            }),
        )
        .await;
        error(
            recv(&mut channel).await,
            proto::FileErrorCode::InvalidRequest,
        );
    }
    send(
        &channel,
        Payload::OpenWrite(proto::OpenWrite {
            request_id: 6,
            path: "file".into(),
            total_size: 4,
            resume_offset: 1,
            conflict_policy: proto::ConflictPolicy::Overwrite as i32,
        }),
    )
    .await;
    error(
        recv(&mut channel).await,
        proto::FileErrorCode::InvalidOffset,
    );
    send(
        &channel,
        Payload::OpenWrite(proto::OpenWrite {
            request_id: 8,
            path: "file".into(),
            total_size: 1,
            conflict_policy: proto::ConflictPolicy::Overwrite as i32,
            ..Default::default()
        }),
    )
    .await;
    error(
        recv(&mut channel).await,
        proto::FileErrorCode::InvalidOffset,
    );
    assert_eq!(
        std::fs::read(root.path().join("file.kdpart")).unwrap(),
        b"ab"
    );
    assert!(!root.path().join("file").exists());
    send(
        &channel,
        Payload::OpenWrite(proto::OpenWrite {
            request_id: 10,
            path: "other.KDPART".into(),
            total_size: 0,
            conflict_policy: proto::ConflictPolicy::Overwrite as i32,
            ..Default::default()
        }),
    )
    .await;
    error(recv(&mut channel).await, proto::FileErrorCode::InvalidPath);
    drop(channel);
    service.await.unwrap().unwrap();
}

#[tokio::test]
async fn active_upload_prevents_partial_path_replacement_by_other_commands() {
    let root = tempfile::tempdir().unwrap();
    std::fs::write(root.path().join("other"), b"different").unwrap();
    let (mut channel, _, service) = start(Some(root.path()), true);
    send(
        &channel,
        Payload::OpenWrite(proto::OpenWrite {
            request_id: 2,
            path: "file".into(),
            total_size: 4,
            conflict_policy: proto::ConflictPolicy::Overwrite as i32,
            ..Default::default()
        }),
    )
    .await;
    assert!(matches!(recv(&mut channel).await, Payload::FileAck(_)));
    send(
        &channel,
        Payload::Remove(proto::Remove {
            request_id: 4,
            path: "file.kdpart".into(),
            recursive: false,
        }),
    )
    .await;
    error(recv(&mut channel).await, proto::FileErrorCode::Busy);
    send(
        &channel,
        Payload::Rename(proto::Rename {
            request_id: 6,
            from_path: "other".into(),
            to_path: "file.kdpart".into(),
        }),
    )
    .await;
    error(recv(&mut channel).await, proto::FileErrorCode::Busy);
    send(
        &channel,
        Payload::FileChunk(proto::FileChunk {
            request_id: 2,
            offset: 0,
            data: b"data".to_vec(),
        }),
    )
    .await;
    send(
        &channel,
        Payload::FileDone(proto::FileDone {
            request_id: 2,
            algorithm: proto::ChecksumAlgorithm::Blake3 as i32,
            checksum: blake3::hash(b"data").as_bytes().to_vec(),
        }),
    )
    .await;
    assert!(matches!(recv(&mut channel).await, Payload::FileDone(_)));
    assert_eq!(std::fs::read(root.path().join("file")).unwrap(), b"data");
    send(
        &channel,
        Payload::Remove(proto::Remove {
            request_id: 8,
            path: "file".into(),
            recursive: false,
        }),
    )
    .await;
    assert!(matches!(recv(&mut channel).await, Payload::FileAck(_)));
    drop(channel);
    service.await.unwrap().unwrap();
}
