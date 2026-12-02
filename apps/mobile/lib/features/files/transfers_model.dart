import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// Live view of the transfer jobs of one session.
///
/// Finished jobs can be hidden with [clearFinished]; the hiding is local, the
/// jobs stay in the core.
class TransfersModel extends ChangeNotifier {
  TransfersModel(this._files) : _jobs = List.of(_files.currentJobs) {
    for (final j in _jobs) {
      _lastStates[j.id] = j.state;
    }
    _sub = _files.jobs.listen(_onJobs);
  }

  final FileTransfer _files;
  late final StreamSubscription<List<TransferJob>> _sub;
  List<TransferJob> _jobs;
  final Set<String> _hidden = {};
  final Map<String, TransferState> _lastStates = {};
  final Set<String> _prompted = {};

  /// Called when a job turns `done`: the side it wrote to needs a refresh.
  void Function(TransferJob job)? onJobDone;

  /// Called once per conflicting file when a job stops for a decision.
  void Function(TransferJob job)? onConflict;

  /// Jobs that are not hidden, in the order the core reports them.
  List<TransferJob> get visible => [
    for (final j in _jobs)
      if (!_hidden.contains(j.id)) j,
  ];

  int get activeCount => visible.where((j) => j.isActive).length;

  bool get hasFinished => visible.any(_isFinished);

  bool get hasConflict => visible.any((j) => j.state == TransferState.conflict);

  int get failedCount => visible.where((j) => j.state == TransferState.failed).length;

  /// True when every visible active job is paused.
  bool get allPaused {
    final active = visible.where((j) => j.isActive).toList();
    return active.isNotEmpty && active.every((j) => j.state == TransferState.paused);
  }

  /// Progress of the active jobs together, or null when there are none or
  /// their size is unknown.
  double? get overallProgress {
    var done = 0;
    var total = 0;
    for (final j in visible.where((j) => j.isActive)) {
      done += j.doneBytes;
      total += j.totalBytes;
    }
    return total <= 0 ? null : (done / total).clamp(0.0, 1.0);
  }

  TransferJob? jobById(String id) {
    for (final j in _jobs) {
      if (j.id == id) return j;
    }
    return null;
  }

  static bool _isFinished(TransferJob j) =>
      j.state == TransferState.done || j.state == TransferState.failed;

  void clearFinished() {
    for (final j in _jobs) {
      if (_isFinished(j)) _hidden.add(j.id);
    }
    notifyListeners();
  }

  /// Asks again for a decision on [job] (used by the "Resolve" button).
  void reopenConflict(TransferJob job) => onConflict?.call(job);

  void _onJobs(List<TransferJob> jobs) {
    final finished = <TransferJob>[];
    final conflicts = <TransferJob>[];
    for (final j in jobs) {
      final before = _lastStates[j.id];
      if (j.state == TransferState.done && before != null && before != TransferState.done) {
        finished.add(j);
      }
      _lastStates[j.id] = j.state;
      final c = j.conflict;
      if (j.state == TransferState.conflict && c != null) {
        if (_prompted.add('${j.id}|${c.fileName}')) conflicts.add(j);
      }
    }
    _jobs = jobs;
    notifyListeners();
    // After the state is in place, so the callbacks can look jobs up.
    finished.forEach(onJobDone ?? (_) {});
    conflicts.forEach(onConflict ?? (_) {});
  }

  Future<void> pause(TransferJob job) => _files.pause(job.id);
  Future<void> resume(TransferJob job) => _files.resume(job.id);
  Future<void> cancel(TransferJob job) => _files.cancel(job.id);

  @override
  void dispose() {
    unawaited(_sub.cancel());
    super.dispose();
  }
}
