import 'dart:io';

import 'package:flutter/foundation.dart';

/// What [openMicrophoneSettings] does; tests replace it.
@visibleForTesting
Future<bool> Function() microphoneSettingsOpener = _openWithSystem;

/// Opens the page of the system settings where an app is allowed to use the
/// microphone. Returns false when this system has no such page to open or the
/// settings could not be started.
Future<bool> openMicrophoneSettings() => microphoneSettingsOpener();

Future<bool> _openWithSystem() async {
  try {
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      final result = await Process.run('open', [
        'x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone',
      ]);
      return result.exitCode == 0;
    }
    if (defaultTargetPlatform == TargetPlatform.windows) {
      final result = await Process.run('cmd', [
        '/c',
        'start',
        '',
        'ms-settings:privacy-microphone',
      ]);
      return result.exitCode == 0;
    }
  } on Object {
    return false;
  }
  return false;
}
