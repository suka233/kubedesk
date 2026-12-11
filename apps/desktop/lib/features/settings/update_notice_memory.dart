import 'package:flutter/foundation.dart';

/// The versions whose update notice the person closed. It is shared by every
/// window, so one close hides the notice everywhere, and it holds for the
/// version, not for a state of it: a notice that was closed while the update was
/// ready does not come back when the restart waits for sessions.
///
/// Kept for the run of the app only. After a restart the notice shows once more
/// for an update that is still waiting, which is also when it matters again.
class UpdateNoticeMemory extends ChangeNotifier {
  UpdateNoticeMemory();

  static final UpdateNoticeMemory instance = UpdateNoticeMemory();

  final _closed = <String>{};

  /// Whether the notice for [version] was closed.
  bool isClosed(String version) => _closed.contains(version);

  /// Remembers that the notice for [version] was closed.
  void close(String version) {
    if (_closed.add(version)) notifyListeners();
  }

  /// Forgets every close. For tests.
  @visibleForTesting
  void reset() {
    if (_closed.isEmpty) return;
    _closed.clear();
    notifyListeners();
  }
}
