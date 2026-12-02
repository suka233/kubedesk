import 'dart:io';

import 'package:flutter/foundation.dart';

/// Whether this platform has a file manager that [revealInFolder] can open.
bool get canRevealInFolder =>
    defaultTargetPlatform == TargetPlatform.macOS ||
    defaultTargetPlatform == TargetPlatform.windows;

/// What [revealInFolder] does; tests replace it.
@visibleForTesting
Future<bool> Function(String path) folderRevealer = _revealWithSystem;

/// Shows [path] in the system file manager with the file selected, or, while
/// the file is not there yet, the folder it will be in. Returns false when the
/// file manager could not be started.
Future<bool> revealInFolder(String path) => folderRevealer(path);

Future<bool> _revealWithSystem(String path) async {
  try {
    final exists = File(path).existsSync();
    final folder = File(path).parent.path;
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      final result = await Process.run('open', exists ? ['-R', path] : [folder]);
      return result.exitCode == 0;
    }
    if (defaultTargetPlatform == TargetPlatform.windows) {
      // Explorer reports 1 even when it worked, so only a failure to start counts.
      await Process.run('explorer.exe', exists ? ['/select,', path] : [folder]);
      return true;
    }
  } on Object {
    return false;
  }
  return false;
}
