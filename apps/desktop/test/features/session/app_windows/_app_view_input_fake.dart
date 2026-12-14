import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

class FakeAppViewInput implements AppViewInputDetails {
  @override
  final ValueNotifier<AppViewCaret?> caret = ValueNotifier(null);
  @override
  final ValueNotifier<Map<int, AppViewCaret>> carets = ValueNotifier(const {});
  @override
  final ValueNotifier<AppViewFileOffer?> files = ValueNotifier(null);

  var permissions = (upload: true, download: true);
  final drops = <(int, (int, int), List<String>)>[];
  final taken = <int>[];
  final finished = <int>[];
  Completer<void>? checkingPermissions;
  Completer<void>? taking;
  Completer<void>? uploaded;
  Future<String> Function(String name)? promise;

  @override
  Future<({bool upload, bool download})> filePermissions() async {
    await checkingPermissions?.future;
    return permissions;
  }

  @override
  Future<void> dropFiles(
    int displayId,
    (int, int) position,
    List<String> localPaths, {
    int? windowId,
  }) async {
    drops.add((displayId, position, localPaths));
    await uploaded?.future;
  }

  @override
  Future<({int token, List<AppViewPromisedFile> files})> takeFileDrag(int id) async {
    taken.add(id);
    await taking?.future;
    return (token: 71, files: [(name: 'note.txt', directory: false)]);
  }

  @override
  Future<String> promisedFile(int id, String name) => promise!(name);

  @override
  Future<void> finishFileDrag(int id) async {
    finished.add(id);
    if (files.value?.id == id) files.value = null;
  }

  void dispose() {
    caret.dispose();
    carets.dispose();
    files.dispose();
  }
}
