import 'dart:io';

import 'package:flutter/foundation.dart';

/// What [openCameraSettings] does; tests replace it.
@visibleForTesting
Future<bool> Function() cameraSettingsOpener = _openWithSystem;

/// Opens the page of the system settings where an app is allowed to use the
/// camera. Returns false when this system has no such page to open or the
/// settings could not be started.
Future<bool> openCameraSettings() => cameraSettingsOpener();

Future<bool> _openWithSystem() async {
  try {
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      final result = await Process.run('open', [
        'x-apple.systempreferences:com.apple.preference.security?Privacy_Camera',
      ]);
      return result.exitCode == 0;
    }
    if (defaultTargetPlatform == TargetPlatform.windows) {
      final result = await Process.run('cmd', [
        '/c',
        'start',
        '',
        'ms-settings:privacy-webcam',
      ]);
      return result.exitCode == 0;
    }
  } on Object {
    return false;
  }
  return false;
}
