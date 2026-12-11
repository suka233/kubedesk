import 'dart:convert';

import 'generated/api.dart' as rust;
import 'native_session.dart';

/// SDK updater. Networking and hashing run on a native worker.
class NativeUpdater {
  static const checkOperation = 1;
  static const downloadOperation = 2;
  static const installUpdateOperation = 3;
  static const receiveInstallerOfferOperation = 4;
  static const installInstallerOfferOperation = 5;
  static const dismissInstallerOfferOperation = 6;
  static const takeInstallOutcomeOperation = 7;
  static const restartInTrayOperation = 8;
  static const installOnExitOperation = 9;
  static const downloadProgressOperation = 10;
  static const cancelDownloadOperation = 11;
  static const sessionActivityOperation = 12;
  static const lockForForcedUpdateOperation = 13;
  static const forceRestartOperation = 14;
  static const forceRestartInTrayOperation = 15;
  static const serviceActivityOperation = 16;
  static const restartAfterSessionsOperation = 17;
  static const restartInTrayAfterSessionsOperation = 18;
  static const lockAfterSessionsOperation = 19;

  rust.DesktopUpdater? _handle;
  final _requests = <Future<String>>{};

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
    final request = nativeCall(
      () => _handle!.request(
        operation: operation,
        activeSessions: activeSessions,
        proxy: proxy,
        installerPath: installerPath,
      ),
    );
    _requests.add(request);
    try {
      return jsonDecode(await request) as Map<String, dynamic>;
    } finally {
      _requests.remove(request);
    }
  }

  Future<bool> lockSessions(bool lock) async => rust.lockUpdateSessions(lock: lock);

  Future<void> dispose() async {
    await Future.wait(
      _requests.map((request) => request.then<void>((_) {}, onError: (Object _) {})),
    );
    _handle?.dispose();
    _handle = null;
  }
}
