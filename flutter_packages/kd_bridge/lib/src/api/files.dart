import 'models.dart';

/// File browsing and transfer for one session.
abstract class FileTransfer {
  Future<List<FileEntry>> listRemote(String path);
  Future<List<FileEntry>> listLocal(String path);
  Future<String> remoteHome();
  Future<String> localHome();

  /// Path separator used by the remote system (`/` or `\`).
  String get remoteSeparator;
  String get localSeparator;

  Stream<List<TransferJob>> get jobs;
  List<TransferJob> get currentJobs;

  Future<TransferJob> upload(
    List<String> localPaths,
    String remoteDir, {
    ConflictPolicy policy = ConflictPolicy.ask,
  });
  Future<TransferJob> download(
    List<String> remotePaths,
    String localDir, {
    ConflictPolicy policy = ConflictPolicy.ask,
  });
  Future<void> pause(String jobId);
  Future<void> resume(String jobId);
  Future<void> cancel(String jobId);

  /// Answers a job in [TransferState.conflict]. With [applyToAll] the same
  /// policy is used for the remaining conflicts of that job.
  Future<void> resolveConflict(String jobId, ConflictPolicy policy, {bool applyToAll = false});

  Future<void> mkdirRemote(String path);
  Future<void> removeRemote(String path);
  Future<void> renameRemote(String from, String to);
}
