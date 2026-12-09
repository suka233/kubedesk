import 'dart:async';

import '../api/errors.dart';
import '../api/installer_offers.dart';
import '../api/maintenance.dart';
import '../api/models.dart';
import '../update_check_schedule.dart';

/// In-memory desktop maintenance that simulates checks without fetching updates.
class MockDesktopMaintenance
    implements DesktopMaintenance, AutomaticUpdateSettings, InstallerOffers {
  MockDesktopMaintenance({this.updatesEnabled = true, this._autoCheckForUpdates = true});

  /// Whether the simulated build has an update channel.
  final bool updatesEnabled;
  final _updates = StreamController<UpdateStatus>.broadcast();
  final _autoCheckChanges = StreamController<bool>.broadcast();
  final _installerOfferChanges = StreamController<InstallerOffer?>.broadcast();
  late final _autoChecks = UpdateCheckSchedule(checkForUpdates);
  bool _started = false;
  bool _autoCheckForUpdates;
  UpdateStatus _current = const UpdateStatus(phase: UpdatePhase.disabled);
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
  bool get autoCheckForUpdates => _autoCheckForUpdates;
  @override
  Stream<bool> get autoCheckForUpdatesChanges => _autoCheckChanges.stream;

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

  void _refreshAutoChecks() {
    if (_started && updatesEnabled && _autoCheckForUpdates) {
      _autoChecks.start();
    } else {
      _autoChecks.stop();
    }
  }

  void _publish(UpdatePhase phase) {
    _current = UpdateStatus(phase: phase);
    _updates.add(_current);
  }

  @override
  Future<void> checkForUpdates() async {
    if (!_started || !updatesEnabled) return;
    _publish(UpdatePhase.checking);
    _publish(UpdatePhase.idle);
  }

  @override
  Future<void> downloadUpdate() async {}
  @override
  Future<void> installUpdate() async {}
  @override
  Future<HostServiceStatus> hostServiceStatus() async => const HostServiceStatus();
  @override
  Future<void> setHostServicePassword(String password) async {}
  @override
  Future<void> setHostServiceEnabled(bool enabled) async {}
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
      _autoCheckChanges.close(),
      _installerOfferChanges.close(),
    ]);
  }
}
