import 'errors.dart';
import 'maintenance.dart';

/// How an opened installer compares with the running app.
enum InstallerOfferKind { newer, same, older }

/// An installer of this product that the user opened while the product is
/// installed. The file is already copied into private storage, so the
/// original may be moved or deleted.
class InstallerOffer {
  const InstallerOffer({
    required this.kind,
    required this.version,
    required this.installedVersion,
    required this.fileName,
  });

  final InstallerOfferKind kind;

  /// Version read from the installer file.
  final String version;

  /// Version of the running app.
  final String installedVersion;

  /// Name of the file the user opened. For display only.
  final String fileName;
}

/// Result of the previous installer handoff, reported once after the app
/// opens again.
class InstallOutcome {
  const InstallOutcome({
    required this.succeeded,
    required this.version,
    this.cancelled = false,
    this.error = '',
  });

  /// The target version is now installed.
  final bool succeeded;

  /// Version the handoff tried to install.
  final String version;

  /// The user declined the Windows administrator prompt.
  final bool cancelled;

  /// Technical detail of any other failure, such as the installer exit code.
  final String error;
}

/// Installers opened while the product is installed. Windows only.
abstract interface class InstallerOffers {
  /// The offer waiting for an answer. A later offer replaces it.
  InstallerOffer? get currentInstallerOffer;

  /// Emits the new [currentInstallerOffer] whenever it changes, including null.
  Stream<InstallerOffer?> get installerOfferChanges;

  /// Opened files that are not a readable installer of this product.
  Stream<KdError> get installerOfferFailures;

  /// Installs the current offer through the same handoff as updates and exits
  /// the app. Throws a [KdError] with code `busy` while sessions are active.
  Future<void> installOffer();

  /// Forgets the current offer and deletes its private copy.
  Future<void> dismissOffer();

  /// Returns the outcome of the previous handoff once, then null.
  InstallOutcome? takeInstallOutcome();
}

/// Exposes installer offers on maintenance implementations that support them.
extension DesktopMaintenanceInstallerOffers on DesktopMaintenance {
  InstallerOffers? get installerOffers {
    final maintenance = this;
    return maintenance is InstallerOffers ? maintenance as InstallerOffers : null;
  }
}
