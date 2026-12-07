import 'dart:io';

import 'package:flutter/foundation.dart';

/// What [openLink] does; tests replace it.
@visibleForTesting
Future<bool> Function(Uri url) linkOpener = _openWithSystem;

/// Opens a web address in the default browser. Returns false when [url] is not
/// an http(s) address, this system has no browser to start, or it could not be
/// started.
Future<bool> openLink(Uri url) => linkOpener(url);

Future<bool> _openWithSystem(Uri url) async {
  if (url.scheme != 'https' && url.scheme != 'http') return false;
  try {
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      final result = await Process.run('open', [url.toString()]);
      return result.exitCode == 0;
    }
    if (defaultTargetPlatform == TargetPlatform.windows) {
      final result = await Process.run('cmd', ['/c', 'start', '', url.toString()]);
      return result.exitCode == 0;
    }
  } on Object {
    return false;
  }
  return false;
}
