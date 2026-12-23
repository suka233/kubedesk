import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Where the island at the top of a remote app's window sits: against its left
/// edge, in the middle, or against its right edge.
enum AppIslandDock { left, center, right }

/// How the island looks while it is collapsed: a capsule that says the status in words, or
/// a thin bar that tells it by its colour and its shape.
enum AppIslandStyle { capsule, bar }

/// The app can be reopened without relying on window IDs from a previous session.
enum RememberedAppOpen { newWindow, frontmost }

/// What the user chose for the keys of one remote app of one device: whether
/// Ctrl is sent as Command, and on which side of its windows the island sits, so
/// that the next time the same app is opened on the same device it starts the way
/// it ended. And whether the controls of a remote app (the island at the top of its
/// window, or the floating toolbar where it is in the session's window) have been shown to
/// the person yet: they are tucked away, so the first one lets them out for a moment, and
/// no other does. How the island looks, and whether resting the pointer on it brings it out,
/// are kept here too, for all the windows of all the apps.
///
/// Kept in a small file next to the desktop preferences. A choice that cannot be
/// saved is lost on restart and nothing else.
class AppViewMemory extends ChangeNotifier {
  AppViewMemory({
    Map<String, bool> initial = const {},
    Map<String, AppIslandDock> docks = const {},
    Map<String, RememberedAppOpen> opening = const {},
    this._file,
    this._toolbarIntroduced = false,
    this._islandStyle = AppIslandStyle.capsule,
    this._islandHoverExpand = true,
  }) : _mapping = {...initial},
       _docks = {...docks},
       _opening = {...opening};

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
    final docks = <String, AppIslandDock>{};
    final opening = <String, RememberedAppOpen>{};
    var introduced = false;
    var style = AppIslandStyle.capsule;
    var hoverExpand = true;
    try {
      final json = jsonDecode(await file.readAsString());
      if (json is Map<String, dynamic>) {
        for (final MapEntry(:key, :value) in json.entries) {
          if (value is! Map<String, dynamic>) continue;
          if (key == _windowKey) {
            introduced = value['toolbarIntroduced'] == true;
            if (value['islandStyle'] == AppIslandStyle.bar.name) style = AppIslandStyle.bar;
            hoverExpand = value['islandHoverExpand'] != false;
          } else {
            if (value['keyMapping'] case final bool on) mapping[key] = on;
            if (value['islandDock'] case final String name) {
              for (final dock in AppIslandDock.values) {
                if (dock.name == name) docks[key] = dock;
              }
            }
            final choice = switch (value['openWindow']) {
              'newWindow' => RememberedAppOpen.newWindow,
              'frontmost' => RememberedAppOpen.frontmost,
              _ => null,
            };
            if (choice != null) opening[key] = choice;
          }
        }
      }
    } on Object {
      // No file yet, or one that is not ours: start without choices.
    }
    return AppViewMemory(
      initial: mapping,
      docks: docks,
      opening: opening,
      file: file,
      toolbarIntroduced: introduced,
      islandStyle: style,
      islandHoverExpand: hoverExpand,
    );
  }

  final Map<String, bool> _mapping;
  final Map<String, AppIslandDock> _docks;
  final Map<String, RememberedAppOpen> _opening;
  final File? _file;
  bool _toolbarIntroduced;
  AppIslandStyle _islandStyle;
  bool _islandHoverExpand;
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

  /// Where the island of [appKey]'s windows on [peerId] sits, as it was last put;
  /// null where the user chose nothing.
  AppIslandDock? islandDock(String peerId, String appKey) => _docks[_key(peerId, appKey)];

  /// Remembers where the island sits for [appKey] on [peerId] and saves it.
  void rememberIslandDock(String peerId, String appKey, AppIslandDock dock) {
    final key = _key(peerId, appKey);
    if (_docks[key] == dock) return;
    _docks[key] = dock;
    _save();
    notifyListeners();
  }

  /// The preferred way to open this app on this device, when remembered.
  RememberedAppOpen? openChoice(String peerId, String appKey) => _opening[_key(peerId, appKey)];

  /// Saves a reusable opening preference for this app on this device.
  void rememberOpenChoice(String peerId, String appKey, RememberedAppOpen choice) {
    final key = _key(peerId, appKey);
    if (_opening[key] == choice) return;
    _opening[key] = choice;
    _save();
    notifyListeners();
  }

  /// The controls of a remote app window have been shown to the person once.
  bool get toolbarIntroduced => _toolbarIntroduced;

  void markToolbarIntroduced() {
    if (_toolbarIntroduced) return;
    _toolbarIntroduced = true;
    _save();
    notifyListeners();
  }

  /// How the island looks while it is collapsed, in every window.
  AppIslandStyle get islandStyle => _islandStyle;

  void setIslandStyle(AppIslandStyle style) {
    if (_islandStyle == style) return;
    _islandStyle = style;
    _save();
    notifyListeners();
  }

  /// Resting the pointer on the island brings it out; without it only a click does.
  bool get islandHoverExpand => _islandHoverExpand;

  void setIslandHoverExpand(bool on) {
    if (_islandHoverExpand == on) return;
    _islandHoverExpand = on;
    _save();
    notifyListeners();
  }

  void _save() {
    final file = _file;
    if (file == null) return;
    final window = {
      if (_toolbarIntroduced) 'toolbarIntroduced': true,
      if (_islandStyle != AppIslandStyle.capsule) 'islandStyle': _islandStyle.name,
      if (!_islandHoverExpand) 'islandHoverExpand': false,
    };
    final text = jsonEncode({
      for (final key in {..._mapping.keys, ..._docks.keys, ..._opening.keys})
        key: {
          if (_mapping[key] case final bool on) 'keyMapping': on,
          if (_docks[key] case final AppIslandDock dock) 'islandDock': dock.name,
          if (_opening[key] case final RememberedAppOpen choice) 'openWindow': choice.name,
        },
      if (window.isNotEmpty) _windowKey: window,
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
