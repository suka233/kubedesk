import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// What the user chose for the keys of one remote app of one device: whether
/// Ctrl is sent as Command, so that the next time the same app is opened on the
/// same device it starts the way it ended. And whether the floating toolbar of a
/// remote app has been shown to the person yet: its window hides it, so the first
/// one lets it out for a moment, and no other does.
///
/// Kept in a small file next to the desktop preferences. A choice that cannot be
/// saved is lost on restart and nothing else.
class AppViewMemory extends ChangeNotifier {
  AppViewMemory({
    Map<String, bool> initial = const {},
    this._file,
    this._toolbarIntroduced = false,
  }) : _mapping = {...initial};

  /// Process-wide instance, created at start-up. Where there is none (a widget
  /// under test, a preview) a session only remembers for itself.
  static AppViewMemory? instance;

  static const fileName = 'app-view.json';

  /// The entry of the file that is not an app of a device.
  static const _windowKey = '@window';

  /// Reads the choices saved in [directory]; none where there is no readable file.
  static Future<AppViewMemory> open(String directory) async {
    final file = File('$directory/$fileName');
    final mapping = <String, bool>{};
    var introduced = false;
    try {
      final json = jsonDecode(await file.readAsString());
      if (json is Map<String, dynamic>) {
        for (final MapEntry(:key, :value) in json.entries) {
          if (value is! Map<String, dynamic>) continue;
          if (key == _windowKey) {
            introduced = value['toolbarIntroduced'] == true;
          } else if (value['keyMapping'] case final bool on) {
            mapping[key] = on;
          }
        }
      }
    } on Object {
      // No file yet, or one that is not ours: start without choices.
    }
    return AppViewMemory(initial: mapping, file: file, toolbarIntroduced: introduced);
  }

  final Map<String, bool> _mapping;
  final File? _file;
  bool _toolbarIntroduced;
  Future<void> _writes = Future.value();

  /// The app is told by its identifier where the other computer gave one (the
  /// same app is called differently in each language), by its name otherwise.
  static String _key(String peerId, String appKey) =>
      '${peerId.trim().toLowerCase()}|${appKey.trim().toLowerCase()}';

  /// Whether Ctrl was last sent as Command for [appKey] on [peerId]; null where
  /// the user chose nothing.
  bool? keyMapping(String peerId, String appKey) => _mapping[_key(peerId, appKey)];

  /// Remembers the choice and saves it.
  void rememberKeyMapping(String peerId, String appKey, bool enabled) {
    final key = _key(peerId, appKey);
    if (_mapping[key] == enabled) return;
    _mapping[key] = enabled;
    _save();
    notifyListeners();
  }

  /// The toolbar of a remote app window has been shown to the person once.
  bool get toolbarIntroduced => _toolbarIntroduced;

  void markToolbarIntroduced() {
    if (_toolbarIntroduced) return;
    _toolbarIntroduced = true;
    _save();
    notifyListeners();
  }

  void _save() {
    final file = _file;
    if (file == null) return;
    final text = jsonEncode({
      for (final MapEntry(:key, :value) in _mapping.entries) key: {'keyMapping': value},
      if (_toolbarIntroduced) _windowKey: {'toolbarIntroduced': true},
    });
    _writes = _writes
        .then((_) async {
          final temporary = File('${file.parent.path}/.$fileName.tmp');
          await temporary.writeAsString(text, flush: true);
          await temporary.rename(file.path);
        })
        .catchError((Object _) {});
  }

  /// Completes when everything remembered so far is saved.
  Future<void> get saved => _writes;
}
