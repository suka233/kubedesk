import 'client.dart';
import 'models.dart';

/// State of the authenticated update workflow.
enum UpdatePhase {
  disabled,
  idle,
  checking,
  available,
  downloading,
  ready,
  waitingForSessions,
  installing,
  failed,
}

/// Stable reason for an update failure. The original diagnostic is in [UpdateStatus.error].
enum UpdateErrorKind { network, verification, disk, denied, serviceUnavailable, other }

/// Immutable UI snapshot; release text comes only from verified channel bytes.
class UpdateStatus {
  const UpdateStatus({
    required this.phase,
    this.version = '',
    this.notes = '',
    this.error = '',
    this.errorKind,
    this.lastCheckedAt,
    this.progress,
    this.activeSessions = 0,
  });
  final UpdatePhase phase;
  final String version;
  final String notes;
  final String error;
  final UpdateErrorKind? errorKind;

  /// Time of the last successful verification of the signed channel, in UTC.
  final DateTime? lastCheckedAt;

  /// Verified size fraction received in the current download attempt.
  final double? progress;

  /// Incoming and outgoing sessions when an update is ready or waiting.
  final int activeSessions;

  bool get busy =>
      const {UpdatePhase.checking, UpdatePhase.downloading, UpdatePhase.installing}.contains(phase);
}

/// Release notes for the installed version, offered until dismissed.
class WhatsNew {
  const WhatsNew({required this.version, required this.notes});

  final String version;
  final String notes;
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

/// Outcome of a request to enable or disable the desktop host service.
enum HostServiceChangeStatus { enabled, disabled, requiresApproval, requiresTrustedServer, failed }

/// The result and any information needed to continue the host service change.
class HostServiceChangeResult {
  const HostServiceChangeResult.enabled() : this._(HostServiceChangeStatus.enabled);
  const HostServiceChangeResult.disabled() : this._(HostServiceChangeStatus.disabled);
  const HostServiceChangeResult.requiresApproval(Future<void> Function() openLoginSettings)
    : this._(HostServiceChangeStatus.requiresApproval, openLoginSettings: openLoginSettings);
  const HostServiceChangeResult.requiresTrustedServer()
    : this._(HostServiceChangeStatus.requiresTrustedServer);
  const HostServiceChangeResult.failed(Object error)
    : this._(HostServiceChangeStatus.failed, error: error);

  const HostServiceChangeResult._(this.status, {this.openLoginSettings, this.error});

  final HostServiceChangeStatus status;

  /// Opens the Login Items pane when macOS needs approval. Retry after approval.
  final Future<void> Function()? openLoginSettings;

  /// The original error, with system diagnostics in the platform exception when available.
  final Object? error;

  bool get applied =>
      status == HostServiceChangeStatus.enabled || status == HostServiceChangeStatus.disabled;
}

/// Carries a pending or failed host service change through an AppSettings write.
class HostServiceChangeException implements Exception {
  const HostServiceChangeException(this.result);

  final HostServiceChangeResult result;

  @override
  String toString() => result.error?.toString() ?? result.status.name;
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

  /// Incoming and outgoing sessions, including remote apps and connections in progress.
  int get activeSessionCount;

  /// Broadcasts changes to [activeSessionCount]. Read the getter for the initial count.
  Stream<int> get activeSessionCountChanges;

  /// Notes for the current version. Re-read after startup update status changes.
  WhatsNew? get whatsNew;

  /// Marks these notes as seen for this version across future launches.
  Future<void> dismissWhatsNew();

  /// Installs and restarts, waiting for sessions to finish unless [force] closes them.
  Future<void> restartToUpdate({bool force = false});

  /// Cancels a requested restart that is waiting for sessions.
  Future<void> cancelPendingUpdate();

  Future<HostServiceStatus> hostServiceStatus();
  Future<void> setHostServicePassword(String password);

  /// Changes background hosting and reports whether more action is needed.
  Future<HostServiceChangeResult> setHostServiceEnabled(bool enabled);

  Future<void> uninstallHostService();
  Future<void> openLoginSettings();
  Future<SystemPermissionStatus> helperPermissions();
  Future<void> openHelperSettings(SystemPermission permission);
}

/// Local preferences for desktop updates.
abstract interface class AutomaticUpdateSettings {
  /// Defaults to true. Read after the client has started.
  bool get autoCheckForUpdates;

  /// Applies the preference immediately and completes when it is saved.
  Future<void> setAutoCheckForUpdates(bool enabled);

  /// Broadcasts changes. Read [autoCheckForUpdates] for the initial value.
  Stream<bool> get autoCheckForUpdatesChanges;

  /// Defaults to true. Controls installation while the desktop is idle in the tray.
  bool get autoInstallWhenIdle;

  Future<void> setAutoInstallWhenIdle(bool enabled);
  Stream<bool> get autoInstallWhenIdleChanges;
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
/// (Linux packages). [UpdatePhase.available] provides the URL for the browser.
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
