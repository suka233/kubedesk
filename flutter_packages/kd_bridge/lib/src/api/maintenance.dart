import 'client.dart';
import 'models.dart';

/// State of the authenticated update workflow.
enum UpdatePhase { disabled, idle, checking, available, downloading, ready, installing, failed }

/// Immutable UI snapshot; release text comes only from verified channel bytes.
class UpdateStatus {
  const UpdateStatus({required this.phase, this.version = '', this.notes = '', this.error = ''});
  final UpdatePhase phase;
  final String version;
  final String notes;
  final String error;
  bool get busy =>
      const {UpdatePhase.checking, UpdatePhase.downloading, UpdatePhase.installing}.contains(phase);
}

/// The login item's actual registration state and local host identity.
class HostServiceStatus {
  const HostServiceStatus({
    this.registration = 'notRegistered',
    this.enabled = false,
    this.hasPassword = false,
    this.deviceId = '',
    this.sessions = 0,
    this.error = '',
    this.readOnly = false,
  });
  final String registration;
  final bool enabled;
  final bool hasPassword;
  final String deviceId;
  final int sessions;
  final String error;

  /// Whether this sign-in may only look at the service: its settings can be
  /// changed by an administrator only (Linux).
  final bool readOnly;
}

/// Optional desktop-only API, independent of viewer and file-channel contracts.
abstract interface class DesktopMaintenance {
  String get productName;
  String get applicationId;
  String get version;
  bool get hostServiceSupported;
  UpdateStatus get currentUpdate;
  Stream<UpdateStatus> get updates;
  Future<void> checkForUpdates();
  Future<void> downloadUpdate();

  /// Refuses active sessions, hands off to the installer and exits the desktop app.
  Future<void> installUpdate();
  Future<HostServiceStatus> hostServiceStatus();
  Future<void> setHostServicePassword(String password);
  Future<void> setHostServiceEnabled(bool enabled);
  Future<void> uninstallHostService();
  Future<void> openLoginSettings();
  Future<SystemPermissionStatus> helperPermissions();
  Future<void> openHelperSettings(SystemPermission permission);
}

/// Local preference for automatic update checks on desktop.
abstract interface class AutomaticUpdateSettings {
  /// Defaults to true. Read after the client has started.
  bool get autoCheckForUpdates;

  /// Applies the preference immediately and completes when it is saved.
  Future<void> setAutoCheckForUpdates(bool enabled);

  /// Broadcasts changes. Read [autoCheckForUpdates] for the initial value.
  Stream<bool> get autoCheckForUpdatesChanges;
}

/// Exposes automatic update preferences on maintenance implementations that support them.
extension DesktopMaintenanceSettings on DesktopMaintenance {
  /// Available on native desktop builds even when the build has no update channel.
  AutomaticUpdateSettings? get automaticUpdateSettings {
    final maintenance = this;
    return maintenance is AutomaticUpdateSettings ? maintenance as AutomaticUpdateSettings : null;
  }
}

/// Desktop builds that announce updates but cannot install them in place
/// (Linux packages). For these, [UpdatePhase.available] is the last phase:
/// [DesktopMaintenance.downloadUpdate] and [DesktopMaintenance.installUpdate]
/// do nothing, and the user downloads the new package in the browser.
abstract interface class ManualUpdateDownload {
  /// Address of the package for [UpdateStatus.version], taken from the
  /// verified channel. Empty unless the phase is [UpdatePhase.available].
  String get updateDownloadUrl;

  /// Opens [updateDownloadUrl] in the default browser.
  Future<void> openUpdateDownload();
}

/// Exposes manual update downloads on maintenance implementations that use them.
extension DesktopMaintenanceManualDownload on DesktopMaintenance {
  ManualUpdateDownload? get manualUpdateDownload {
    final maintenance = this;
    return maintenance is ManualUpdateDownload ? maintenance as ManualUpdateDownload : null;
  }
}

/// Implemented by clients that provide desktop maintenance.
abstract interface class DesktopMaintenanceClient {
  DesktopMaintenance? get maintenance;
}

extension ClientMaintenance on KubeDeskClient {
  DesktopMaintenance? get desktopMaintenance {
    final client = this;
    return client is DesktopMaintenanceClient
        ? (client as DesktopMaintenanceClient).maintenance
        : null;
  }
}
