import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Whether the user left clipboard sync on or off for each remote device.
///
/// A session turns sync on by itself; a device the user switched it off for
/// stays off, until the user switches it on there again. Kept in a small file
/// next to the desktop preferences. A choice that cannot be saved is lost on
/// restart and nothing else.
class ClipboardMemory {
  ClipboardMemory({Map<String, bool> initial = const {}, this._file}) : _choices = {...initial};

  /// Process-wide instance, created at start-up. Where there is none (a widget
  /// under test, a preview) nothing is remembered between sessions.
  static ClipboardMemory? instance;

  static const fileName = 'clipboard.json';

  /// Reads the choices saved in [directory]; none where there is no readable file.
  static Future<ClipboardMemory> open(String directory) async {
    final file = File('$directory/$fileName');
    final choices = <String, bool>{};
    try {
      final json = jsonDecode(await file.readAsString());
      if (json is Map<String, dynamic>) {
        for (final MapEntry(:key, :value) in json.entries) {
          if (value is bool) choices[key] = value;
        }
      }
    } on Object {
      // No file yet, or one that is not ours: start without choices.
    }
    return ClipboardMemory(initial: choices, file: file);
  }

  final Map<String, bool> _choices;
  final File? _file;
  Future<void> _writes = Future.value();

  static String _key(String peerId) => peerId.trim().toLowerCase();

  /// What the user chose for [peerId]; null where they made no choice.
  bool? of(String peerId) => _choices[_key(peerId)];

  /// Remembers that sync was left [enabled] (or not) for [peerId], and saves it.
  void remember(String peerId, bool enabled) {
    final key = _key(peerId);
    if (_choices[key] == enabled) return;
    _choices[key] = enabled;
    _save();
  }

  void _save() {
    final file = _file;
    if (file == null) return;
    final text = jsonEncode(_choices);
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
