/// Type of interactive Windows session.
enum WindowsSessionKind { console, rdp }

/// Whether a Windows session currently has a desktop to share.
enum WindowsSessionConnection { active, disconnected }

/// One login in the authenticated Windows session inventory.
class WindowsSessionCandidate {
  const WindowsSessionCandidate({
    required this.id,
    required this.key,
    required this.kind,
    required this.connection,
    this.username,
    this.logonTime,
  });

  final int id;

  /// Opaque login key. Keep this with the ID because Windows can reuse session IDs.
  final String key;
  final WindowsSessionKind kind;
  final WindowsSessionConnection connection;

  /// Null for the console login screen.
  final String? username;

  /// Login time in UTC, or null for the login screen.
  final DateTime? logonTime;

  bool get selectable => connection == WindowsSessionConnection.active;
  String? get unavailableReason => selectable ? null : 'disconnected';
}

/// Desktop availability within the current authenticated connection.
enum WindowsSessionPhase {
  unsupported,
  choosing,
  active,
  disconnected,
  unavailable,
}

class WindowsSessionsState {
  const WindowsSessionsState(
    this.phase, {
    this.candidates = const [],
    this.current,
  });

  final WindowsSessionPhase phase;

  /// The complete inventory. An automatically selected singleton also appears here.
  final List<WindowsSessionCandidate> candidates;

  /// The selected desktop, including while disconnected.
  final WindowsSessionCandidate? current;

  bool get supported => phase != WindowsSessionPhase.unsupported;
}

/// Optional Windows desktop controls on a remote session.
abstract interface class SessionWindowsAccess {
  WindowsSessionsState get windowsSessions;
  Stream<WindowsSessionsState> get windowsSessionChanges;

  /// Selects or switches to the exact login represented by [candidate].
  Future<void> selectWindowsSession(WindowsSessionCandidate candidate);
}
