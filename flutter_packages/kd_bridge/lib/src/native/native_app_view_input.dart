import 'dart:convert';
import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../api/app_view_input.dart';

class NativeAppViewInput implements AppViewInputDetails {
  NativeAppViewInput(this._call);

  final Future<dynamic> Function(Map<String, Object?>) _call;
  @override
  final ValueNotifier<AppViewCaret?> caret = ValueNotifier(null);
  @override
  final ValueNotifier<AppViewFileOffer?> files = ValueNotifier(null);

  void receiveCaret(String payload) {
    final json = jsonDecode(payload) as Map<String, dynamic>;
    final rect = json['rect'] as List<dynamic>?;
    caret.value = rect == null
        ? null
        : (
            displayId: json['display'] as int,
            windowId: json['window'] as int,
            rect: Rect.fromLTWH(
              (rect[0] as num).toDouble(),
              (rect[1] as num).toDouble(),
              (rect[2] as num).toDouble(),
              (rect[3] as num).toDouble(),
            ),
          );
  }

  void receiveFiles(String payload) {
    final json = jsonDecode(payload) as Map<String, dynamic>;
    final id = json['id'] as int;
    if (json['offered'] == true) {
      files.value = (id: id, displayId: json['display'] as int);
    } else if (files.value?.id == id) {
      files.value = null;
    }
  }

  @override
  Future<({bool upload, bool download})> filePermissions() async {
    final value = await _call({'kind': 'app_files_permissions'}) as Map<String, dynamic>;
    return (upload: value['upload'] == true, download: value['download'] == true);
  }

  @override
  Future<void> dropFiles(int displayId, (int, int) position, List<String> localPaths) async {
    await _call({
      'kind': 'app_files_upload',
      'display': displayId,
      'paths': localPaths,
      'x': position.$1,
      'y': position.$2,
    });
  }

  @override
  Future<({int token, List<AppViewPromisedFile> files})> takeFileDrag(int id) async {
    final value = await _call({'kind': 'app_files_take', 'id': id}) as Map<String, dynamic>;
    final roots = (value['files'] as List<dynamic>).cast<Map<String, dynamic>>();
    return (
      token: value['token'] as int,
      files: [
        for (final root in roots)
          (name: root['name'] as String, directory: root['directory'] == true),
      ],
    );
  }

  @override
  Future<String> promisedFile(int id, String name) async =>
      await _call({'kind': 'app_files_promise', 'id': id, 'name': name}) as String;

  @override
  Future<void> finishFileDrag(int id) async {
    await _call({'kind': 'app_files_finish', 'id': id});
  }

  void reset() {
    caret.value = null;
    files.value = null;
  }

  void dispose() {
    caret.dispose();
    files.dispose();
  }
}
