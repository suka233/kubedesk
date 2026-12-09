import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'desktop_process.dart';

/// Whether this platform has a file manager that [revealInFolder] can open.
bool get canRevealInFolder =>
    defaultTargetPlatform == TargetPlatform.macOS ||
    defaultTargetPlatform == TargetPlatform.windows ||
    defaultTargetPlatform == TargetPlatform.linux;

/// What [revealInFolder] does; tests replace it.
@visibleForTesting
Future<bool> Function(String path) folderRevealer = _revealWithSystem;

/// Shows [path] in the system file manager with the file selected, or, while
/// the file is not there yet, the folder it will be in. Returns false when the
/// file manager could not be started.
Future<bool> revealInFolder(String path) => folderRevealer(path);

Future<bool> _revealWithSystem(String path) async {
  try {
    final file = File(path);
    final exists = file.existsSync();
    final folder = file.parent.path;
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      final result = await desktopProcess('open', exists ? ['-R', path] : [folder]);
      return result.exitCode == 0;
    }
    if (defaultTargetPlatform == TargetPlatform.windows) {
      // Explorer reports 1 even when it worked, so only a failure to start counts.
      await desktopProcess('explorer.exe', exists ? ['/select,', path] : [folder]);
      return true;
    }
    if (defaultTargetPlatform == TargetPlatform.linux) {
      if (exists && await _selectOnLinux(file.absolute.uri)) return true;
      final result = await desktopProcess('xdg-open', [file.absolute.parent.path]);
      return result.exitCode == 0;
    }
  } on Object {
    return false;
  }
  return false;
}

Future<bool> _selectOnLinux(Uri uri) async {
  try {
    final result = await desktopProcess('gdbus', [
      'call',
      '--session',
      '--timeout',
      '2',
      '--dest',
      'org.freedesktop.FileManager1',
      '--object-path',
      '/org/freedesktop/FileManager1',
      '--method',
      'org.freedesktop.FileManager1.ShowItems',
      '[${jsonEncode(uri.toString())}]',
      "''",
    ]);
    return result.exitCode == 0;
  } on ProcessException {
    return false;
  }
}
