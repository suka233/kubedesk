import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../../util/desktop_process.dart';

/// The two privacy pages of the macOS settings that keyboard and mouse sharing needs.
enum KvmSettingsPage {
  accessibility('Privacy_Accessibility'),
  inputMonitoring('Privacy_ListenEvent');

  const KvmSettingsPage(this.anchor);

  /// The anchor of the page in the privacy and security settings.
  final String anchor;
}

/// What [openKvmSettings] does; tests replace it.
@visibleForTesting
Future<bool> Function(KvmSettingsPage page) kvmSettingsOpener = _openWithSystem;

/// Opens the page of the system settings where KubeDesk is allowed to control the keyboard and
/// mouse ([KvmSettingsPage.accessibility]) or to watch them ([KvmSettingsPage.inputMonitoring]).
/// Returns false where there is no such page or the settings could not be started.
Future<bool> openKvmSettings(KvmSettingsPage page) => kvmSettingsOpener(page);

Future<bool> _openWithSystem(KvmSettingsPage page) async {
  if (defaultTargetPlatform != TargetPlatform.macOS) return false;
  try {
    final ProcessResult result = await desktopProcess('open', [
      'x-apple.systempreferences:com.apple.preference.security?${page.anchor}',
    ]);
    return result.exitCode == 0;
  } on Object {
    return false;
  }
}
