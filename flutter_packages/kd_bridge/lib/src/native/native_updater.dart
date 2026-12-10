import 'dart:convert';

import 'generated/api.dart' as rust;
import 'native_session.dart';

/// SDK updater. Networking and hashing run on a native worker.
class NativeUpdater {
  static const installUpdateOperation = 3;
  static const receiveInstallerOfferOperation = 4;
  static const installInstallerOfferOperation = 5;
  static const dismissInstallerOfferOperation = 6;
  static const takeInstallOutcomeOperation = 7;

  rust.DesktopUpdater? _handle;

  Future<Map<String, dynamic>> initialize() async {
    _handle = await nativeCall(rust.createDesktopUpdater);
    return request(0);
  }

  Future<Map<String, dynamic>> request(
    int operation, {
    int activeSessions = 0,
    String? proxy,
    String? installerPath,
  }) async {
    final response = await nativeCall(
      () => _handle!.request(
        operation: operation,
        activeSessions: activeSessions,
        proxy: proxy,
        installerPath: installerPath,
      ),
    );
    return jsonDecode(response) as Map<String, dynamic>;
  }

  Future<bool> lockSessions(bool lock) async => rust.lockUpdateSessions(lock: lock);

  Future<void> dispose() async {
    _handle?.dispose();
    _handle = null;
  }
}
