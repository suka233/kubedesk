The crate exposes `FileService` for the receiving device and `TransferEngine`
for the controller. Both exchange only `kd_proto::v1::SessionMessage` through
bounded `MessageChannel` queues. A session adapter forwards these queues over
its reliable file channel, preserving message order and propagating disconnects.

```no_run
use kd_fs::{
    Direction, FileService, ServiceOptions, TransferEngine, TransferEvent,
    TransferTask, message_channel,
};
use kd_proto::v1::ConflictPolicy;

# async fn example(local: &std::path::Path, remote: &std::path::Path) -> kd_fs::Result<()> {
let (controller_channel, device_channel) = message_channel(4);
let service = FileService::new(ServiceOptions {
    root: Some(remote.to_owned()),
    allow_file_access: true,
})?;
let permissions = service.handle();
let engine = TransferEngine::new(local, controller_channel)?;
let handle = engine.handle();
let mut events = handle.subscribe();
let device_job = tokio::spawn(service.run(device_channel));
let controller_job = tokio::spawn(engine.run());

let task = handle.enqueue(TransferTask {
    direction: Direction::Upload,
    sources: vec!["documents/report.txt".into()],
    destination: String::new(),
    conflict_policy: ConflictPolicy::Ask,
})?;
while let Ok(event) = events.recv().await {
    match event {
        TransferEvent::Conflict { task_id, conflict_id, .. } => {
            handle.resolve_conflict(task_id, conflict_id, ConflictPolicy::Rename, true)?;
        }
        TransferEvent::Completed { task_id, .. } if task_id == task => break,
        TransferEvent::Failed { code, .. } => return Err(kd_fs::Error::Rejected(code)),
        _ => {}
    }
}
permissions.set_allowed(false);
handle.shutdown()?;
controller_job.await??;
let _ = device_job.await?;
# Ok(())
# }
```

`EngineHandle` also provides `list_dir`, `stat`, `mkdir`, `remove`, and `rename`.
Call `pause`, `resume`, or `cancel` with a queued task identifier. Tasks run in
FIFO order; directory traversal finishes before directories and files are
transferred. Source basenames are appended to the destination directory, which
must already exist. Existing directories are merged. File data uses 256 KiB
chunks with at most two files active. Progress events include planned bytes,
completion offsets, data bytes transferred, current source, and average speed.
Events use a bounded broadcast queue: consume it continuously and handle lag.

With `ServiceOptions.root`, every protocol path is relative to that root. With
no root restriction, `list_dir("")` lists virtual shortcuts: `root` for `/` on
Unix, drive letters such as `C` for `C:/` on Windows, and `home` when available.
Use the returned `relative_path` to enter a shortcut. Paths use `/`, normalize
`.` and interior `..`, and reject escape above the root, absolute paths, NUL,
backslashes, and alternate streams. Directory components and file opens do not
follow symlinks; listings and stat can describe links, and remove can unlink
them without touching their targets. Directory tree transfers accept regular
files and directories. Names must round-trip through UTF-8 protocol strings.

Access starts denied by default. `ServiceHandle.set_allowed(false)` stops
active operations and closes file handles. Directory listings contain at most
500 entries per message, followed by a message with `complete=true` (possibly
empty). The service streams listings and reads without buffering their entire
contents and rejects more than two simultaneous file transfers.
Remove and rename return `Busy` while an upload is active, preventing a
concurrent command on the channel from replacing its partial file.

Uploads and downloads write `<name>.kdpart` in the destination directory.
That suffix is reserved for partials. Pause, cancel, failure, and disconnect
retain partials; `cancel` stops the queued task permanently, and a new enqueue
can resume its files. To discard an idle partial explicitly, remove its
`.kdpart` path. Partials are exclusively locked while writing. The final file
is published only after checking its size and full BLAKE3 digest and syncing
its contents. Overwrite uses a same-directory atomic rename; other policies
publish without replacement using a hard link, requiring filesystem support.
Rename selects `name (1).ext`, then higher available numbers. ASK waits for a
controller decision or `ServiceHandle.resolve_conflict` from a local UI.
Controller apply-to-all is scoped to a task; receiver-local apply-to-all is
scoped to the current channel. The first valid local or remote decision wins;
late replies are ignored. Skipped files count as completed bytes.

On a lost channel, the engine retains task and completion state in memory.
Run a new `FileService` and pass the new controller endpoint to
`EngineHandle.reconnect`. A resumed upload accepts the peer's partial length
only after comparing its BLAKE3 prefix digest with the local source. Downloads
send their partial digest in `OpenRead`; the service checks it before sending
any suffix bytes. A mismatching prefix fails the task and retains the partial
for inspection. An uncertain final confirmation triggers a complete-file
digest probe with zero data chunks, so committed bytes need no retransmission.
Task queues are not persisted across process restarts. Each file is committed
independently; a cancelled folder transfer can contain already completed files.

The file protocol uses nonzero, increasing even request identifiers from the
controller. Wait for `FileAck` before writing; `offset` and `prefix_checksum`
describe the accepted prefix, and `total_size` describes the complete file.
`OpenWrite.resume_offset=0` discovers the partial length; a nonzero value must
equal that length. `OpenRead` at a nonzero offset requires a prefix digest.
Only BLAKE3 is accepted. The receiver verifies `FileDone` and echoes it on
success. Initiator `FileError(Cancelled)` closes the operation, retains partial
data, and receives a matching cancellation response. `FileConflict` and
`FileConflictResolution` carry remote ASK decisions. Adapters must use peers
supporting these prefix and conflict fields; empty legacy digests fail closed.

Content integrity does not provide a filesystem snapshot. Sources and
destination directories should remain stable during a task. Ordinary `rename`
checks for an existing destination before renaming; independently running local
programs can race that check. Permissions, ownership, timestamps, sparse layout,
and extended attributes are not copied.
