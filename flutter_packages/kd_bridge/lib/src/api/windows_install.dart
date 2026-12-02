/// Whether the desktop app has been installed on this Windows PC.
enum WindowsInstallState { portable, installed, installing }

/// Milestones reached by the current installation.
enum InstallProgress { elevating, copying, service, done }

/// Detail codes on `install_failed` and `uninstall_failed` errors.
abstract final class InstallFailureReason {
  static const unsupportedWindows = 'unsupported_windows';
  static const invalidDirectory = 'invalid_directory';
  static const runtimeMissing = 'runtime_missing';
  static const registry = 'registry';
  static const filesInUse = 'files_in_use';
  static const serviceStop = 'service_stop';
  static const serviceInstall = 'service_install';
  static const serviceStart = 'service_start';
  static const serviceRemove = 'service_remove';
  static const firewall = 'firewall';
  static const shortcuts = 'shortcuts';
  static const appExit = 'app_exit';
  static const busy = 'busy';
  static const unknown = 'unknown';

  static const values = {
    unsupportedWindows,
    invalidDirectory,
    runtimeMissing,
    registry,
    filesInUse,
    serviceStop,
    serviceInstall,
    serviceStart,
    serviceRemove,
    firewall,
    shortcuts,
    appExit,
    busy,
    unknown,
  };
}

/// Optional machine installation controls for the Windows desktop client.
abstract interface class WindowsInstallAccess {
  /// Whether this copy has an installation launcher. Read after client start.
  bool get installAvailable;

  WindowsInstallState get installState;

  /// Emits changes to [installState]. Read the getter for the current value.
  Stream<WindowsInstallState> get installStateChanges;

  /// Requests elevation. A dismissed UAC prompt throws `KdError('cancelled')`.
  /// Both elevation and setup have deadlines and may throw `KdError('timeout')`.
  /// Setup continues to be tracked if it was already applying changes.
  Future<void> install({required bool desktopShortcut, required bool service});

  /// Cancels a pending install before the installer can apply changes.
  /// Returns true if accepted. The install future then throws `cancelled`
  /// after cleanup. Windows owns and dismisses the UAC prompt.
  Future<bool> cancelInstall();

  /// Milestones for the active install. The service phase is optional.
  Stream<InstallProgress> get installProgress;

  /// Removes the installed app and service, preserving device data. The
  /// installed app exits after the uninstaller is ready to remove its files.
  Future<void> uninstall();

  /// Starts the installed copy and exits the current process.
  Future<void> relaunchInstalled();
}
