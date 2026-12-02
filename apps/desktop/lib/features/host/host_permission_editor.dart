import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// Applies per-session permission changes on the host side and remembers which
/// sessions have a change in flight (their switches wait for the answer).
/// Shared by the sessions card on the home page and the floating panel.
class HostPermissionEditor extends ChangeNotifier {
  HostPermissionEditor(this._client);

  final KubeDeskClient _client;
  final Set<String> _busy = {};
  bool _disposed = false;

  /// Whether the core lets the host change grants at all.
  bool get canEdit => _client is ClientAssistance;

  bool isBusy(String sessionId) => _busy.contains(sessionId);

  /// Switches [permission] of [session] on or off. Returns false when the
  /// core refused or failed; the grants then stay as the core reports them.
  Future<bool> toggle(HostSessionInfo session, SessionPermission permission, bool on) async {
    final client = _client;
    if (client is! ClientAssistance || _busy.contains(session.sessionId)) return true;
    final next = {...session.sessionPermissions};
    if (on) {
      next.add(permission);
    } else {
      next.remove(permission);
    }
    _busy.add(session.sessionId);
    _notify();
    try {
      await (client as ClientAssistance).setHostPermissions(session.sessionId, next);
      return true;
    } on KdError {
      return false;
    } finally {
      _busy.remove(session.sessionId);
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
