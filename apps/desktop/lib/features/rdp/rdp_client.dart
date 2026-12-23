import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../util/desktop_process.dart';

/// Microsoft's client for the Mac, which was called Remote Desktop before.
const String _windowsApp = 'com.microsoft.rdc.macos';

/// Where the Mac gets [_windowsApp].
final Uri windowsAppPage = Uri.parse('https://apps.apple.com/app/windows-app/id1295203466');

/// Whether this system has a Remote Desktop client that KubeDesk can open.
bool get rdpClientSupported =>
    defaultTargetPlatform == TargetPlatform.windows ||
    defaultTargetPlatform == TargetPlatform.macOS;

/// Whether the client is there. Windows comes with it.
Future<bool> rdpClientInstalled() async {
  if (defaultTargetPlatform != TargetPlatform.macOS) return true;
  // This looks the app up without starting it.
  final result = await desktopProcess('osascript', [
    '-e',
    'id of application id "$_windowsApp"',
  ]);
  return result.exitCode == 0;
}

/// The Remote Desktop client of this system, for one address of this computer.
class RdpClient {
  RdpClient({required this.address, required this.name});

  final String address;

  /// How the other computer is called; the Mac's client shows it as the title.
  final String name;
  Directory? _files;

  /// Starts the client. Completes with true once the client was closed again,
  /// or with false right after the start where it runs on its own (macOS).
  Future<bool> open() async {
    if (defaultTargetPlatform == TargetPlatform.windows) {
      // No .rdp file: Windows warns about an unsigned one every time.
      await desktopProcess('mstsc.exe', ['/v:$address']);
      return true;
    }
    final files = _files ??= await Directory.systemTemp.createTemp('kubedesk-rdp-');
    final file = File('${files.path}/${_fileName(name)}.rdp');
    await file.writeAsString('full address:s:$address\r\n');
    final result = await desktopProcess('open', ['-b', _windowsApp, file.path]);
    if (result.exitCode != 0) throw ProcessException('open', const [], '${result.stderr}');
    return false;
  }

  /// Removes what [open] wrote.
  Future<void> dispose() async {
    final files = _files;
    _files = null;
    try {
      await files?.delete(recursive: true);
    } on FileSystemException {
      // The system clears its temporary folder.
    }
  }
}

String _fileName(String name) {
  final clean = name.replaceAll(RegExp(r'[\\/:\x00-\x1f]'), ' ').trim();
  final short = String.fromCharCodes(clean.runes.take(60));
  return short.isEmpty || short.startsWith('.') ? 'Remote Desktop' : short;
}
