import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// How the session toolbar is kept for one remote device.
@immutable
class ToolbarChoice {
  const ToolbarChoice({this.pinned = false, this.collapsed = false});

  /// The toolbar stays out instead of tucking away behind its handle.
  final bool pinned;

  /// The toolbar is put away: only its handle shows, until it is asked for.
  final bool collapsed;

  @override
  bool operator ==(Object other) =>
      other is ToolbarChoice && other.pinned == pinned && other.collapsed == collapsed;

  @override
  int get hashCode => Object.hash(pinned, collapsed);
}

/// What the user chose for the session toolbar of each remote device, so that
/// the next session with the same device starts the way the last one ended.
///
/// Kept in a small file next to the desktop preferences. A choice that cannot
/// be saved is lost on restart and nothing else.
class ToolbarMemory extends ChangeNotifier {
  ToolbarMemory({Map<String, ToolbarChoice> initial = const {}, this._file})
    : _choices = {...initial};

  /// Process-wide instance, created at start-up. Where there is none (a widget
  /// under test, a preview) a session only remembers for itself.
  static ToolbarMemory? instance;

  static const fileName = 'toolbar.json';

  /// Reads the choices saved in [directory]; none where there is no readable file.
  static Future<ToolbarMemory> open(String directory) async {
    final file = File('$directory/$fileName');
    final choices = <String, ToolbarChoice>{};
    try {
      final json = jsonDecode(await file.readAsString());
      if (json is Map<String, dynamic>) {
        for (final MapEntry(:key, :value) in json.entries) {
          if (value is! Map<String, dynamic>) continue;
          choices[key] = ToolbarChoice(
            pinned: value['pinned'] == true,
            collapsed: value['collapsed'] == true,
          );
        }
      }
    } on Object {
      // No file yet, or one that is not ours: start without choices.
    }
    return ToolbarMemory(initial: choices, file: file);
  }

  final Map<String, ToolbarChoice> _choices;
  final File? _file;
  Future<void> _writes = Future.value();

  static String _key(String peerId) => peerId.trim().toLowerCase();

  /// The choice made for [peerId], or null where the user made none.
  ToolbarChoice? of(String peerId) => _choices[_key(peerId)];

  /// Remembers [choice] for [peerId] and saves it.
  void remember(String peerId, ToolbarChoice choice) {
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
        key: {'pinned': value.pinned, 'collapsed': value.collapsed},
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
