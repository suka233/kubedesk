import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// How HiDPI is chosen for the screen that matches the window.
enum MatchHiDpi {
  /// On when this screen's scaling is 175% or more.
  auto,
  on,
  off,
}

/// What the user chose for matching the window of one remote device.
@immutable
class MatchWindowChoice {
  const MatchWindowChoice({this.on = false, this.hiDpi = MatchHiDpi.auto});

  /// Matching is switched on: the next session with the device starts with it.
  final bool on;
  final MatchHiDpi hiDpi;

  @override
  bool operator ==(Object other) =>
      other is MatchWindowChoice && other.on == on && other.hiDpi == hiDpi;

  @override
  int get hashCode => Object.hash(on, hiDpi);
}

/// What the user chose for matching the window of each remote device, so that
/// the next session with the same device starts the way the last one ended.
///
/// Kept in a small file next to the desktop preferences. A choice that cannot
/// be saved is lost on restart and nothing else.
class MatchWindowMemory extends ChangeNotifier {
  MatchWindowMemory({Map<String, MatchWindowChoice> initial = const {}, this._file})
    : _choices = {...initial};

  /// Process-wide instance, created at start-up. Where there is none (a widget
  /// under test, a preview) a session only remembers for itself.
  static MatchWindowMemory? instance;

  static const fileName = 'match-window.json';

  /// Reads the choices saved in [directory]; none where there is no readable file.
  static Future<MatchWindowMemory> open(String directory) async {
    final file = File('$directory/$fileName');
    final choices = <String, MatchWindowChoice>{};
    try {
      final json = jsonDecode(await file.readAsString());
      if (json is Map<String, dynamic>) {
        for (final MapEntry(:key, :value) in json.entries) {
          if (value is! Map<String, dynamic>) continue;
          choices[key] = MatchWindowChoice(
            on: value['on'] == true,
            hiDpi: MatchHiDpi.values.asNameMap()[value['hiDpi']] ?? MatchHiDpi.auto,
          );
        }
      }
    } on Object {
      // No file yet, or one that is not ours: start without choices.
    }
    return MatchWindowMemory(initial: choices, file: file);
  }

  final Map<String, MatchWindowChoice> _choices;
  final File? _file;
  Future<void> _writes = Future.value();

  static String _key(String peerId) => peerId.trim().toLowerCase();

  /// The choice made for [peerId], or null where the user made none.
  MatchWindowChoice? of(String peerId) => _choices[_key(peerId)];

  /// Remembers [choice] for [peerId] and saves it.
  void remember(String peerId, MatchWindowChoice choice) {
    final key = _key(peerId);
    if (_choices[key] == choice) return;
    _choices[key] = choice;
    _save();
    notifyListeners();
  }

  void _save() {
    final file = _file;
    if (file == null) return;
    final text = jsonEncode({
      for (final MapEntry(:key, :value) in _choices.entries)
        key: {'on': value.on, 'hiDpi': value.hiDpi.name},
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
