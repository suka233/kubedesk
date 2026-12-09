import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../shell/settings_controller.dart';

/// The conditions for reaching this computer when nobody is sitting at it.
enum UnattendedKind { fixedPassword, background, permissions, approval }

/// Why a condition cannot be met from this window.
enum UnattendedBlock {
  /// Nothing blocks it: the action next to it can be run.
  none,

  /// Windows without the installed service (portable mode).
  afterInstall,

  /// The Windows service is installed but not running; it is managed by the system.
  serviceStopped,

  /// An administrator fixed the accept mode.
  managed,
}

class UnattendedItem {
  const UnattendedItem(this.kind, {required this.met, this.block = UnattendedBlock.none});

  final UnattendedKind kind;
  final bool met;
  final UnattendedBlock block;

  /// Whether a button can fix this item.
  bool get actionable => !met && block == UnattendedBlock.none;
}

/// [UnattendedStatus] turned into the list of conditions this platform has.
///
/// Unattended access needs a fixed password (or a mode that accepts passwords
/// directly), something that keeps running with the window closed, on macOS the
/// screen and input permissions, and an accept mode that does not wait for a
/// click: everything except "always ask me".
class UnattendedReadiness {
  UnattendedReadiness(this.items, {required this.backgroundEnabled, required this.platform});

  factory UnattendedReadiness.from(
    UnattendedStatus status, {
    required DevicePlatform platform,
    required bool approvalManaged,
  }) {
    final items = <UnattendedItem>[
      UnattendedItem(UnattendedKind.fixedPassword, met: status.hasFixedPassword),
      if (platform == DevicePlatform.macos)
        UnattendedItem(UnattendedKind.background, met: status.backgroundEnabled)
      else if (platform == DevicePlatform.windows)
        UnattendedItem(
          UnattendedKind.background,
          met: status.backgroundAvailable && status.backgroundEnabled,
          block: !status.backgroundAvailable
              ? UnattendedBlock.afterInstall
              : status.backgroundEnabled
              ? UnattendedBlock.none
              : UnattendedBlock.serviceStopped,
        ),
      if (platform == DevicePlatform.macos)
        UnattendedItem(UnattendedKind.permissions, met: status.permissionsGranted),
      UnattendedItem(
        UnattendedKind.approval,
        met: status.approvalMode != ApprovalMode.alwaysConfirm,
        block: approvalManaged && status.approvalMode == ApprovalMode.alwaysConfirm
            ? UnattendedBlock.managed
            : UnattendedBlock.none,
      ),
    ];
    return UnattendedReadiness(
      items,
      backgroundEnabled: status.backgroundEnabled,
      platform: platform,
    );
  }

  /// Whether [platform] has unattended access at all. A Linux desktop is
  /// reachable only while its app is open, so it has no such thing to set up.
  static bool appliesTo(DevicePlatform platform) => platform != DevicePlatform.linux;

  final List<UnattendedItem> items;

  /// Whether the background process runs now (selects whose permissions to show).
  final bool backgroundEnabled;
  final DevicePlatform platform;

  int get missing => items.where((i) => !i.met).length;
  bool get ready => missing == 0;
}

/// Reads the status now. Null when the client cannot report it.
Future<UnattendedReadiness?> loadUnattendedReadiness() async {
  final client = KubeDeskClient.instance;
  try {
    final status = await client.connectTargets.unattendedStatus();
    final managed =
        client.hostSecurityAccess?.hostSecurity.managed.contains('approvalMode') ?? false;
    return UnattendedReadiness.from(
      status,
      platform: client.localDevice.platform,
      approvalManaged: managed,
    );
  } on Exception {
    return null;
  }
}

/// Builds with the current readiness and reloads it whenever one of its inputs
/// (settings, the fixed password, permissions, who hosts) changes. The value is
/// null until the first answer and when the client cannot report it.
class UnattendedReadinessBuilder extends StatefulWidget {
  const UnattendedReadinessBuilder({super.key, required this.builder});

  final Widget Function(BuildContext context, UnattendedReadiness? readiness) builder;

  @override
  State<UnattendedReadinessBuilder> createState() => UnattendedReadinessBuilderState();
}

class UnattendedReadinessBuilderState extends State<UnattendedReadinessBuilder> {
  UnattendedReadiness? _value;
  final List<StreamSubscription<Object?>> _subs = [];
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    final client = KubeDeskClient.instance;
    SettingsController.instance.addListener(_reload);
    _subs
      ..add(client.fixedPasswordChanges.listen((_) => _reload()))
      ..add(client.systemPermissions.listen((_) => _reload()));
    final panel = client.hostPanel;
    if (panel != null) _subs.add(panel.hostBackendChanges.listen((_) => _reload()));
    final security = client.hostSecurityAccess;
    if (security != null) _subs.add(security.hostSecurityChanges.listen((_) => _reload()));
    unawaited(reload());
  }

  @override
  void dispose() {
    SettingsController.instance.removeListener(_reload);
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    super.dispose();
  }

  void _reload() => unawaited(reload());

  /// Asks again now, for example after an action the streams do not report.
  Future<void> reload() async {
    final generation = ++_generation;
    final value = await loadUnattendedReadiness();
    if (mounted && generation == _generation) setState(() => _value = value);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _value);
}
