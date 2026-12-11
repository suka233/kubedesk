import 'dart:async';

import '../api/errors.dart';
import '../api/installer_offers.dart';
import '../api/maintenance.dart';
import '../api/models.dart';
import '../update_check_schedule.dart';

/// In-memory desktop maintenance that simulates checks without fetching updates.
class MockDesktopMaintenance
    implements DesktopMaintenance, AutomaticUpdateSettings, InstallerOffers {
  MockDesktopMaintenance({
    this.updatesEnabled = true,
    this._autoCheckForUpdates = true,
    this._autoInstallWhenIdle = true,
  });

  /// Whether the simulated build has an update channel.
  final bool updatesEnabled;
  final _updates = StreamController<UpdateStatus>.broadcast();
  final _activeSessionCountChanges = StreamController<int>.broadcast();
  final _autoCheckChanges = StreamController<bool>.broadcast();
  final _autoInstallChanges = StreamController<bool>.broadcast();
  final _installerOfferChanges = StreamController<InstallerOffer?>.broadcast();
  late final _autoChecks = UpdateCheckSchedule(checkForUpdates);
  bool _started = false;
  bool _autoCheckForUpdates;
  bool _autoInstallWhenIdle;
  int _activeSessionCount = 0;
  UpdateStatus _current = const UpdateStatus(phase: UpdatePhase.disabled);
  final _dismissedNotes = <String>{};
  WhatsNew? _whatsNew;
  InstallerOffer? _currentInstallerOffer;
  InstallOutcome? _installOutcome;

  /// Starts the update simulation. Called by the mock client on startup.
  void start() {
    _started = true;
    if (updatesEnabled) _publish(UpdatePhase.idle);
    _refreshAutoChecks();
  }

  @override
  String get productName => 'KubeDesk';
  @override
  String get applicationId => 'com.usekube.kubedesk';
  @override
  String get version => '0.1.0';
  @override
  bool get hostServiceSupported => false;
  @override
  UpdateStatus get currentUpdate => _current;
  @override
  Stream<UpdateStatus> get updates => _updates.stream;
  @override
  int get activeSessionCount => _activeSessionCount;
  @override
  Stream<int> get activeSessionCountChanges => _activeSessionCountChanges.stream;
  @override
  bool get autoCheckForUpdates => _autoCheckForUpdates;
  @override
  Stream<bool> get autoCheckForUpdatesChanges => _autoCheckChanges.stream;
  @override
  bool get autoInstallWhenIdle => _autoInstallWhenIdle;
  @override
  Stream<bool> get autoInstallWhenIdleChanges => _autoInstallChanges.stream;

  /// Displays any update phase, with the supplied progress, sessions or error.
  void simulateUpdate(UpdateStatus status) {
    _current = status;
    _updates.add(status);
  }

  /// Sets the current session count independently of the update phase.
  void simulateActiveSessions(int count) {
    if (count == _activeSessionCount) return;
    _activeSessionCount = count;
    _activeSessionCountChanges.add(count);
  }

  /// Offers release notes for a simulated installed version.
  void simulateWhatsNew(WhatsNew? offer) {
    _whatsNew = _dismissedNotes.contains(offer?.version) ? null : offer;
    _updates.add(_current);
  }

  @override
  WhatsNew? get whatsNew => _whatsNew;

  @override
  Future<void> dismissWhatsNew() async {
    if (_whatsNew case final offer?) {
      _dismissedNotes.add(offer.version);
      simulateWhatsNew(null);
    }
  }

  /// Simulates opening an installer. A later offer replaces the current one.
  void simulateInstallerOffer(InstallerOffer offer) => _publishInstallerOffer(offer);

  /// Provides a one-time result for the next [takeInstallOutcome] call.
  void simulateInstallOutcome(InstallOutcome outcome) => _installOutcome = outcome;

  @override
  InstallerOffer? get currentInstallerOffer => _currentInstallerOffer;

  @override
  Stream<InstallerOffer?> get installerOfferChanges => _installerOfferChanges.stream;

  @override
  Stream<KdError> get installerOfferFailures => const Stream.empty();

  @override
  Future<void> installOffer() => dismissOffer();

  @override
  Future<void> dismissOffer() async {
    if (_currentInstallerOffer != null) _publishInstallerOffer(null);
  }

  @override
  InstallOutcome? takeInstallOutcome() {
    final outcome = _installOutcome;
    _installOutcome = null;
    return outcome;
  }

  void _publishInstallerOffer(InstallerOffer? offer) {
    _currentInstallerOffer = offer;
    _installerOfferChanges.add(offer);
  }

  @override
  Future<void> setAutoCheckForUpdates(bool enabled) async {
    if (_autoCheckChanges.isClosed) throw StateError('Desktop maintenance is disposed');
    if (enabled == _autoCheckForUpdates) return;
    _autoCheckForUpdates = enabled;
    _refreshAutoChecks();
    _autoCheckChanges.add(enabled);
  }

  @override
  Future<void> setAutoInstallWhenIdle(bool enabled) async {
    if (_autoInstallChanges.isClosed) throw StateError('Desktop maintenance is disposed');
    if (enabled == _autoInstallWhenIdle) return;
    _autoInstallWhenIdle = enabled;
    _autoInstallChanges.add(enabled);
  }

  void _refreshAutoChecks() {
    if (_started && updatesEnabled && _autoCheckForUpdates) {
      _autoChecks.start();
    } else {
      _autoChecks.stop();
    }
  }

  void _publish(UpdatePhase phase) =>
      simulateUpdate(UpdateStatus(phase: phase, lastCheckedAt: _current.lastCheckedAt));

  @override
  Future<void> checkForUpdates() async {
    if (!_started || !updatesEnabled) return;
    _publish(UpdatePhase.checking);
    simulateUpdate(UpdateStatus(phase: UpdatePhase.idle, lastCheckedAt: DateTime.now().toUtc()));
  }

  @override
  Future<void> restartToUpdate({bool force = false}) async {
    if (_current.phase != UpdatePhase.ready &&
        !(_current.phase == UpdatePhase.waitingForSessions && force)) {
      return;
    }
    simulateUpdate(
      UpdateStatus(
        phase: !force && _current.activeSessions > 0
            ? UpdatePhase.waitingForSessions
            : UpdatePhase.installing,
        version: _current.version,
        notes: _current.notes,
        lastCheckedAt: _current.lastCheckedAt,
        activeSessions: _current.activeSessions,
      ),
    );
  }

  @override
  Future<void> cancelPendingUpdate() async {
    if (_current.phase != UpdatePhase.waitingForSessions) return;
    simulateUpdate(
      UpdateStatus(
        phase: UpdatePhase.ready,
        version: _current.version,
        notes: _current.notes,
        lastCheckedAt: _current.lastCheckedAt,
        activeSessions: _current.activeSessions,
      ),
    );
  }

  @override
  Future<HostServiceStatus> hostServiceStatus() async => const HostServiceStatus();
  @override
  Future<void> setHostServicePassword(String password) async {}
  @override
  Future<HostServiceChangeResult> setHostServiceEnabled(bool enabled) async =>
      enabled ? const HostServiceChangeResult.enabled() : const HostServiceChangeResult.disabled();
  @override
  Future<void> uninstallHostService() async {}
  @override
  Future<void> openLoginSettings() async {}
  @override
  Future<SystemPermissionStatus> helperPermissions() async =>
      const SystemPermissionStatus(applicable: false);
  @override
  Future<void> openHelperSettings(SystemPermission permission) async {}

  /// Stops scheduled checks and closes the mock's streams.
  Future<void> dispose() async {
    _started = false;
    _autoChecks.stop();
    await Future.wait([
      _updates.close(),
      _activeSessionCountChanges.close(),
      _autoCheckChanges.close(),
      _autoInstallChanges.close(),
      _installerOfferChanges.close(),
    ]);
  }
}

/// Maintenance of a build that only announces updates (Linux packages).
/// Checks report [availableVersion] when it is not empty.
class MockManualUpdateMaintenance extends MockDesktopMaintenance implements ManualUpdateDownload {
  MockManualUpdateMaintenance({
    this.availableVersion = '0.1.5',
    this.downloadUrl = 'https://example.com/download/KubeDesk-0.1.5-linux-x86_64.deb',
    super.updatesEnabled,
    super.autoCheckForUpdates,
  });

  final String availableVersion;
  final String downloadUrl;

  /// Number of [openUpdateDownload] calls, for tests.
  int opened = 0;

  @override
  String get updateDownloadUrl => currentUpdate.phase == UpdatePhase.available ? downloadUrl : '';

  @override
  Future<void> checkForUpdates() async {
    await super.checkForUpdates();
    if (availableVersion.isEmpty || currentUpdate.phase != UpdatePhase.idle) return;
    simulateUpdate(
      UpdateStatus(
        phase: UpdatePhase.available,
        version: availableVersion,
        lastCheckedAt: currentUpdate.lastCheckedAt,
      ),
    );
  }

  @override
  Future<void> openUpdateDownload() async => opened++;
}

/// Maintenance of a Linux desktop whose deb package installed the background
/// service. Starting, stopping and removing the service belong to systemd and
/// the package manager, so those calls are refused as the real ones are.
class MockLinuxServiceMaintenance extends MockManualUpdateMaintenance {
  MockLinuxServiceMaintenance({
    this.running = true,
    this.readOnly = false,
    super.availableVersion,
    super.downloadUrl,
    super.updatesEnabled,
    super.autoCheckForUpdates,
  });

  /// Whether the service runs now. When it does not, the service is only installed.
  final bool running;

  /// Whether this sign-in is not an administrator, so it can only look.
  final bool readOnly;

  @override
  bool get hostServiceSupported => true;

  @override
  Future<HostServiceStatus> hostServiceStatus() async => HostServiceStatus(
    registration: 'registered',
    enabled: running,
    deviceId: 'desk-482907',
    readOnly: readOnly,
  );

  Future<T> _refused<T>() async =>
      throw const KdError('unsupported', 'Manage the installed service with systemd');

  @override
  Future<HostServiceChangeResult> setHostServiceEnabled(bool enabled) => _refused();
  @override
  Future<void> uninstallHostService() => _refused();
  @override
  Future<void> openLoginSettings() => _refused();
  @override
  Future<void> openHelperSettings(SystemPermission permission) => _refused();
}
