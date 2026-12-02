import 'dart:convert';

import 'generated/api.dart' as rust;
import 'native_session.dart';

/// SDK updater. Networking and hashing run on a native worker.
class NativeUpdater {
  rust.DesktopUpdater? _handle;

  Future<Map<String, dynamic>> initialize() async {
    _handle = await nativeCall(rust.createDesktopUpdater);
    return request(0);
  }

  Future<Map<String, dynamic>> request(
    int operation, {
    int activeSessions = 0,
    String? proxy,
  }) async {
    final response = await nativeCall(
      () => _handle!.request(
        operation: operation,
        activeSessions: activeSessions,
        proxy: proxy,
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
