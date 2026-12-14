import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'session.dart';

/// Physical pixels relative to an application display or an uncropped window stream.
typedef AppViewCaret = ({int displayId, int windowId, Rect rect});

/// A file drag presently held in a remote application.
typedef AppViewFileOffer = ({int id, int displayId, int? windowId});

/// One root represented by a native drag promise.
typedef AppViewPromisedFile = ({String name, bool directory});

abstract interface class AppViewInputDetails {
  ValueListenable<AppViewCaret?> get caret;

  /// The current caret geometry indexed by application view ID.
  ValueListenable<Map<int, AppViewCaret>> get carets;
  ValueListenable<AppViewFileOffer?> get files;
  Future<({bool upload, bool download})> filePermissions();
  Future<void> dropFiles(
    int displayId,
    (int, int) position,
    List<String> localPaths, {
    int? windowId,
  });
  Future<({int token, List<AppViewPromisedFile> files})> takeFileDrag(int id);
  Future<String> promisedFile(int id, String name);
  Future<void> finishFileDrag(int id);
}

abstract interface class AppViewInputAccess {
  AppViewInputDetails get appViewInput;
}

extension RemoteSessionAppViewInput on RemoteSession {
  AppViewInputDetails? get appViewInputDetails => switch (this) {
    final AppViewInputAccess access => access.appViewInput,
    _ => null,
  };
}
