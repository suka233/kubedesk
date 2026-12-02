import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:kd_bridge/kd_bridge.dart';

/// The video codec the user picked for each remote device, so that the next
/// connection to the same device asks for it again.
///
/// Auto is the absence of a choice: picking it forgets the device. Kept in a
/// small file next to the desktop preferences. A choice that cannot be saved is
/// lost on restart and nothing else.
class CodecMemory {
  CodecMemory({Map<String, VideoCodec> initial = const {}, this._file}) : _choices = {...initial};

  /// Process-wide instance, created at start-up. Where there is none (a widget
  /// under test, a preview) nothing is remembered between sessions.
  static CodecMemory? instance;

  static const fileName = 'codec.json';

  /// Reads the choices saved in [directory]; none where there is no readable file.
  static Future<CodecMemory> open(String directory) async {
    final file = File('$directory/$fileName');
    final choices = <String, VideoCodec>{};
    try {
      final json = jsonDecode(await file.readAsString());
      if (json is Map<String, dynamic>) {
        for (final MapEntry(:key, :value) in json.entries) {
          final codec = VideoCodec.values.asNameMap()[value];
          if (codec != null && codec != VideoCodec.auto) choices[key] = codec;
        }
      }
    } on Object {
      // No file yet, or one that is not ours: start without choices.
    }
    return CodecMemory(initial: choices, file: file);
  }

  final Map<String, VideoCodec> _choices;
  final File? _file;
  Future<void> _writes = Future.value();

  static String _key(String peerId) => peerId.trim().toLowerCase();

  /// The codec the user picked for [peerId]; null where they left it on auto.
  VideoCodec? of(String peerId) => _choices[_key(peerId)];

  /// Remembers that [codec] was picked for [peerId], and saves it. Auto forgets
  /// the device.
  void remember(String peerId, VideoCodec codec) {
    final key = _key(peerId);
    if (codec == VideoCodec.auto) {
      if (_choices.remove(key) == null) return;
    } else {
      if (_choices[key] == codec) return;
      _choices[key] = codec;
    }
    _save();
  }

  void _save() {
    final file = _file;
    if (file == null) return;
    final text = jsonEncode({
      for (final MapEntry(:key, :value) in _choices.entries) key: value.name,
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
