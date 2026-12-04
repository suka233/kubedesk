import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// The remote devices whose tab the user pinned, so that the next connection to
/// the same device opens as a pinned tab again.
///
/// Kept in a small file next to the desktop preferences. A choice that cannot be
/// saved is lost on restart and nothing else.
class TabPinMemory {
  TabPinMemory({Set<String> initial = const {}, this._file})
    : _pinned = {for (final id in initial) _key(id)};

  /// Process-wide instance, created at start-up. Where there is none (a widget
  /// under test, a preview) pinned tabs are only kept while the app runs.
  static TabPinMemory? instance;

  static const fileName = 'tabs.json';

  /// Reads the devices saved in [directory]; none where there is no readable file.
  static Future<TabPinMemory> open(String directory) async {
    final file = File('$directory/$fileName');
    final pinned = <String>{};
    try {
      final json = jsonDecode(await file.readAsString());
      if (json is Map<String, dynamic> && json['pinned'] is List) {
        for (final id in json['pinned'] as List) {
          if (id is String && id.trim().isNotEmpty) pinned.add(id);
        }
      }
    } on Object {
      // No file yet, or one that is not ours: start with nothing pinned.
    }
    return TabPinMemory(initial: pinned, file: file);
  }

  final Set<String> _pinned;
  final File? _file;
  Future<void> _writes = Future.value();

  static String _key(String peerId) => peerId.trim().toLowerCase();

  /// Whether the tab of [peerId] was pinned the last time the user chose.
  bool isPinned(String peerId) => _pinned.contains(_key(peerId));

  /// Remembers that the tab of [peerId] is pinned, or no longer is, and saves it.
  void remember(String peerId, {required bool pinned}) {
    final changed = pinned ? _pinned.add(_key(peerId)) : _pinned.remove(_key(peerId));
    if (changed) _save();
  }

  void _save() {
    final file = _file;
    if (file == null) return;
    final text = jsonEncode({'pinned': (_pinned.toList()..sort())});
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
