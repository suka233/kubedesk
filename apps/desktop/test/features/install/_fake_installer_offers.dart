import 'dart:async';

import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

/// Installer offers the test controls: it says which installer was opened, what
/// the last install came to, and how the hand-off answers.
class FakeInstallerOffers extends MockDesktopMaintenance implements InstallerOffers {
  FakeInstallerOffers({InstallerOffer? offer, this.outcome})
    // No scheduled update checks: they would leave a timer behind.
    : _current = offer,
      super(autoCheckForUpdates: false);

  InstallerOffer? _current;
  final _changes = StreamController<InstallerOffer?>.broadcast();
  final _failures = StreamController<KdError>.broadcast();

  /// What [takeInstallOutcome] hands out once.
  InstallOutcome? outcome;

  /// Number of presses that reached the hand-off, and of answers "no".
  int installCalls = 0;
  int dismissCalls = 0;

  /// The next [installOffer] throws this.
  Object? installError;

  /// While set, [installOffer] does not answer until it completes.
  Completer<void>? installGate;

  @override
  InstallerOffer? get currentInstallerOffer => _current;

  @override
  Stream<InstallerOffer?> get installerOfferChanges => _changes.stream;

  @override
  Stream<KdError> get installerOfferFailures => _failures.stream;

  /// An installer is opened (or, with null, the offer goes away).
  void open(InstallerOffer? offer) {
    _current = offer;
    _changes.add(offer);
  }

  /// A file that is not an installer is opened.
  void openUnreadable() => _failures.add(const KdError('invalid_installer'));

  @override
  Future<void> installOffer() async {
    installCalls++;
    await installGate?.future;
    final error = installError;
    if (error != null) throw error;
  }

  @override
  Future<void> dismissOffer() async {
    dismissCalls++;
    open(null);
  }

  @override
  InstallOutcome? takeInstallOutcome() {
    final taken = outcome;
    outcome = null;
    return taken;
  }

  @override
  Future<void> dispose() async {
    await Future.wait([_changes.close(), _failures.close()]);
    await super.dispose();
  }
}

/// The installer of [version], opened while [installed] is installed.
InstallerOffer offerOf(
  InstallerOfferKind kind, {
  String version = '0.1.6',
  String installed = '0.1.5',
  String fileName = 'KubeDesk-setup.exe',
}) => InstallerOffer(
  kind: kind,
  version: version,
  installedVersion: installed,
  fileName: fileName,
);
