/// The current state of the local Windows virtual display driver.
enum VirtualDisplayDriverState { unavailable, notInstalled, installed, busy }

/// Machine-wide driver controls for an installed Windows app.
abstract interface class VirtualDisplayDriverApi {
  /// Current driver state. Portable copies and other platforms report unavailable.
  VirtualDisplayDriverState get state;

  /// Emits the current state followed by changes.
  Stream<VirtualDisplayDriverState> get stateChanges;

  /// Requests administrator approval and waits for driver setup to finish.
  ///
  /// Failures include `cancelled`, `virtualDisplayCertificateDenied`, and
  /// `virtualDisplayInstallFailed`. The failure diagnostic includes the log path
  /// when the installer could run.
  Future<void> install();

  /// Requests administrator approval and removes the driver and its local certificate.
  Future<void> remove();
}

/// Optional driver management for clients supporting Windows desktop installation.
abstract interface class VirtualDisplayDriverAccess {
  VirtualDisplayDriverApi get virtualDisplayDriver;
}
