import 'dart:async';

import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

/// A client whose settings write stands in for turning the background item on: it can keep the
/// write waiting, or answer with an error such as "allow it in System Settings first".
class BackgroundClient extends MockKubeDeskClient {
  BackgroundClient(MockOptions options, MockDesktopMaintenance maintenance)
    : super(options: options, maintenance: maintenance);

  /// What the write throws, if anything.
  Object? failWith;

  /// Keeps the write waiting until it completes.
  Completer<void>? hold;

  @override
  Future<void> saveSettings(AppSettings settings) async {
    if (settings.launchAtLogin) {
      await hold?.future;
      if (failWith case final error?) throw error;
    }
    await super.saveSettings(settings);
  }
}

/// Reports what the system says about the login item, and counts the visits to its pane.
class LoginItem extends MockDesktopMaintenance {
  LoginItem() : super(autoCheckForUpdates: false, updatesEnabled: false);

  String registration = 'requiresApproval';
  int opened = 0;

  @override
  Future<HostServiceStatus> hostServiceStatus() async =>
      HostServiceStatus(registration: registration);

  @override
  Future<void> openLoginSettings() async => opened++;
}

/// The error that turning the item on ends in while macOS waits for the person to allow it.
HostServiceChangeException needsApproval(LoginItem item) =>
    HostServiceChangeException(HostServiceChangeResult.requiresApproval(() async => item.opened++));
