import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';

/// The Windows install and uninstall controls of one client, and whether they
/// apply here.
///
/// They apply when the client offers [WindowsInstallAccess] on a Windows
/// computer. Whether this copy can install itself is known from the start
/// ([canInstall]: a development build, which was not started from the launcher,
/// cannot), so no entry is shown that would only be refused. An installed copy
/// can be removed either way ([state]).
///
/// The state follows the client's change stream while anything listens to this
/// object (the stream is only subscribed then, so a quiet window costs no
/// polling of the installation).
class WindowsInstall extends ChangeNotifier {
  WindowsInstall._(this.access);

  static final Expando<WindowsInstall> _cache = Expando('WindowsInstall');

  /// The install controls of [client], or null where they never apply: another
  /// platform, or a client without the interface.
  static WindowsInstall? of(KubeDeskClient client) {
    final access = client;
    if (access is! WindowsInstallAccess) return null;
    if (client.localDevice.platform != DevicePlatform.windows) return null;
    return _cache[client] ??= WindowsInstall._(access as WindowsInstallAccess);
  }

  final WindowsInstallAccess access;
  StreamSubscription<WindowsInstallState>? _changes;

  /// Whether this copy has the launcher that installs it.
  bool get canInstall => access.installAvailable;

  WindowsInstallState get state => access.installState;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    _changes ??= access.installStateChanges.listen((_) => notifyListeners());
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (hasListeners) return;
    unawaited(_changes?.cancel());
    _changes = null;
  }
}

/// Builds with the install controls of the running client when this copy can
/// install itself, or null, and rebuilds when the install state changes.
class WindowsInstallBuilder extends StatelessWidget {
  const WindowsInstallBuilder({super.key, required this.builder});

  final Widget Function(BuildContext context, WindowsInstall? install) builder;

  @override
  Widget build(BuildContext context) {
    final install = WindowsInstall.of(KubeDeskClient.instance);
    if (install == null) return builder(context, null);
    return ListenableBuilder(
      listenable: install,
      builder: (context, _) => builder(context, install.canInstall ? install : null),
    );
  }
}

/// How an install, uninstall or relaunch call failed.
enum InstallFailureKind {
  /// Sessions or another setup operation are running.
  busy,

  /// The app was not started from the single-file launcher.
  launcherMissing,

  /// The Windows prompt, or setup itself, did not answer in time.
  timeout,

  /// Anything else; [InstallFailure.reasonCode] says which step failed.
  failed,
}

class InstallFailure {
  const InstallFailure(
    this.kind, {
    this.reasonCode = InstallFailureReason.unknown,
    this.detail,
    this.whileElevating = false,
  });

  /// Classifies [error]. A cancelled prompt is not a failure and must be
  /// handled before this is called. [whileElevating] says that the Windows
  /// prompt was still being waited for, which tells the two timeouts apart.
  factory InstallFailure.from(Object error, {bool whileElevating = false}) {
    if (error is! KdError) return const InstallFailure(InstallFailureKind.failed);
    final text = error.message.trim();
    final detail = text.isEmpty ? null : text;
    return switch (error.code) {
      'busy' => const InstallFailure(InstallFailureKind.busy),
      'launcher_missing' => const InstallFailure(InstallFailureKind.launcherMissing),
      KdErrorCode.timeout => InstallFailure(
        InstallFailureKind.timeout,
        detail: detail,
        whileElevating: whileElevating,
      ),
      _ => InstallFailure(
        InstallFailureKind.failed,
        reasonCode: knownReason(error.reasonCode),
        detail: detail,
      ),
    };
  }

  final InstallFailureKind kind;

  /// Which step failed, one of [InstallFailureReason.values]. A code this
  /// version does not know, and a failure without one, are `unknown`.
  final String reasonCode;

  /// The installer's own English diagnostic, shown only under "Details".
  final String? detail;

  /// For [InstallFailureKind.timeout]: the prompt was never answered, so nothing
  /// was changed (otherwise setup was under way and may still be).
  final bool whileElevating;

  /// [code] when this version has a text for it, else `unknown`.
  static String knownReason(String? code) =>
      code != null && InstallFailureReason.values.contains(code)
      ? code
      : InstallFailureReason.unknown;
}

/// Plain-language words for a failed step of the installer.
String installReasonText(AppLocalizations l, String code) => switch (code) {
  InstallFailureReason.unsupportedWindows => l.installReasonUnsupportedWindows,
  InstallFailureReason.invalidDirectory => l.installReasonInvalidDirectory,
  InstallFailureReason.runtimeMissing => l.installReasonRuntimeMissing,
  InstallFailureReason.registry => l.installReasonRegistry,
  InstallFailureReason.filesInUse => l.installReasonFilesInUse,
  InstallFailureReason.serviceStop => l.installReasonServiceStop,
  InstallFailureReason.serviceInstall => l.installReasonServiceInstall,
  InstallFailureReason.serviceStart => l.installReasonServiceStart,
  InstallFailureReason.serviceRemove => l.installReasonServiceRemove,
  InstallFailureReason.firewall => l.installReasonFirewall,
  InstallFailureReason.shortcuts => l.installReasonShortcuts,
  InstallFailureReason.busy => l.installReasonBusy,
  InstallFailureReason.appExit => l.installReasonAppExit,
  _ => l.installReasonUnknown,
};

/// Whether [error] is the user dismissing the Windows administrator prompt, or
/// the app withdrawing the request.
bool isInstallCancelled(Object error) => error is KdError && error.code == KdErrorCode.cancelled;
