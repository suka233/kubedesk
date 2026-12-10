import 'package:flutter/foundation.dart';

import 'desktop_process.dart';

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
    final address = url.toString();
    final result = switch (defaultTargetPlatform) {
      TargetPlatform.macOS => await desktopProcess('open', [address]),
      TargetPlatform.windows => await desktopProcess('cmd', ['/c', 'start', '', address]),
      TargetPlatform.linux => await desktopProcess('xdg-open', [address]),
      _ => null,
    };
    return result?.exitCode == 0;
  } on Object {
    return false;
  }
}
