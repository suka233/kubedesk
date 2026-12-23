import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart' show VideoCodec;
import 'package:shared_preferences/shared_preferences.dart';

/// How a finger on the remote picture maps to the remote mouse.
enum TouchMode {
  /// The default. The finger moves a cursor relatively, like a laptop
  /// touchpad, and a tap clicks at the cursor. The cursor is drawn on the
  /// phone, so it follows the finger at once. Scrolling is done with the bar at
  /// the right edge.
  touchpad,

  /// The cursor goes where the finger touches.
  direct,
}

/// Preferences that only exist on the phone: touch behaviour, haptics, the
/// devices the user switched clipboard sync off for, the video codec picked for
/// each device and the applications last used on it.
/// They are kept on the device and are not part of the shared settings.
class MobilePrefs extends ChangeNotifier {
  MobilePrefs([this._store]);

  /// Process-wide instance, created at start-up (or by tests).
  static late MobilePrefs instance;

  /// Reads the stored values; the instance writes back on every change.
  static Future<MobilePrefs> load() async {
    final prefs = MobilePrefs(await SharedPreferences.getInstance());
    prefs._read();
    return prefs;
  }

  static const _kMode = 'kd.touchMode';
  static const _kSpeed = 'kd.pointerSpeed';
  static const _kNatural = 'kd.naturalScroll';
  static const _kHaptics = 'kd.haptics';
  static const _kNotice = 'kd.gestureNoticeSeen';
  static const _kCoachSeen = 'kd.coachSeen';
  static const _kKeptNote = 'kd.keptNoteSeen';
  static const _kClipboardOff = 'kd.clipboardOff';
  static const _kVideoCodecs = 'kd.videoCodecs';
  static const _kRecentApps = 'kd.recentApps';

  /// Smallest and largest pointer speed multiplier.
  static const double minSpeed = 0.5;
  static const double maxSpeed = 2.5;

  final SharedPreferences? _store;

  TouchMode _touchMode = TouchMode.touchpad;
  double _pointerSpeed = 1.0;
  bool _naturalScroll = true;
  bool _haptics = true;
  bool _noticeSeen = false;
  bool _keptNoteSeen = false;
  final Set<TouchMode> _coachSeen = {};
  final Set<String> _clipboardOff = {};
  final Map<String, VideoCodec> _videoCodecs = {};
  final Map<String, List<String>> _recentApps = {};

  /// Mode used when a session opens. A choice saved earlier is kept; without
  /// one the touchpad mode is used.
  TouchMode get touchMode => _touchMode;

  /// Multiplier on the cursor travel in touchpad mode (1.0 = default).
  double get pointerSpeed => _pointerSpeed;

  /// Two-finger scrolling in direct mode moves the content with the fingers
  /// (like a phone). Off gives the classic wheel direction.
  bool get naturalScroll => _naturalScroll;

  /// Short vibrations for long-press and right click.
  bool get haptics => _haptics;

  /// The one-time hint that says how the touch gestures changed was shown.
  bool get gestureNoticeSeen => _noticeSeen;

  /// The one-time note that a session stays connected when its page is left was shown.
  bool get keptNoteSeen => _keptNoteSeen;

  /// The hint on how [mode] works was shown in a session: it comes up once for
  /// each mode, and the gesture guide has it whenever it is wanted again.
  bool coachSeen(TouchMode mode) => _coachSeen.contains(mode);

  static String _deviceKey(String peerId) => peerId.trim().toLowerCase();

  /// The user switched clipboard sync off for this device, so a session with it
  /// does not switch it on by itself. A device the user made no choice for (or
  /// switched it on again) is not in the list.
  bool clipboardOffFor(String peerId) => _clipboardOff.contains(_deviceKey(peerId));

  /// Remembers that the user switched clipboard sync off ([off]) for [peerId], or
  /// back on, which forgets the device.
  Future<void> setClipboardOff(String peerId, bool off) async {
    final changed = off
        ? _clipboardOff.add(_deviceKey(peerId))
        : _clipboardOff.remove(_deviceKey(peerId));
    if (!changed) return;
    await _store?.setStringList(_kClipboardOff, _clipboardOff.toList()..sort());
  }

  /// The video codec the user picked for this device, so that the next
  /// connection to it asks for the same one; null where they left it on auto.
  VideoCodec? videoCodecFor(String peerId) => _videoCodecs[_deviceKey(peerId)];

  /// Remembers that [codec] was picked for [peerId]. Auto forgets the device.
  Future<void> setVideoCodec(String peerId, VideoCodec codec) async {
    final key = _deviceKey(peerId);
    if (codec == VideoCodec.auto) {
      if (_videoCodecs.remove(key) == null) return;
    } else {
      if (_videoCodecs[key] == codec) return;
      _videoCodecs[key] = codec;
    }
    final store = _store;
    if (store == null) return;
    if (_videoCodecs.isEmpty) {
      await store.remove(_kVideoCodecs);
    } else {
      await store.setString(
        _kVideoCodecs,
        jsonEncode({for (final MapEntry(:key, :value) in _videoCodecs.entries) key: value.name}),
      );
    }
  }

  /// The applications last used on [peerId] on their own, the latest first.
  List<String> recentAppsOf(String peerId) => _recentApps[_deviceKey(peerId)] ?? const [];

  Future<void> rememberApp(String peerId, String app) async {
    final key = _deviceKey(peerId);
    _recentApps[key] = [
      app,
      ...recentAppsOf(peerId).where((other) => other != app),
    ].take(6).toList();
    await _store?.setString(_kRecentApps, jsonEncode(_recentApps));
  }

  void _read() {
    final s = _store;
    if (s == null) return;
    // The workspace and touchpad modes of earlier versions are one mode now;
    // whatever is stored other than the direct mode is the touchpad mode.
    final mode = s.getString(_kMode);
    _touchMode = mode == TouchMode.direct.name ? TouchMode.direct : TouchMode.touchpad;
    if (mode != null && mode != _touchMode.name) {
      unawaited(s.setString(_kMode, _touchMode.name));
    }
    _noticeSeen = s.getBool(_kNotice) ?? _noticeSeen;
    _keptNoteSeen = s.getBool(_kKeptNote) ?? _keptNoteSeen;
    final seen = s.getStringList(_kCoachSeen);
    if (seen != null) {
      _coachSeen.addAll(TouchMode.values.where((m) => seen.contains(m.name)));
    } else if (_noticeSeen) {
      // The hint of the touchpad mode was shown before it was remembered: the
      // notice of the changed gestures came up with it.
      _coachSeen.add(TouchMode.touchpad);
    }
    _pointerSpeed = (s.getDouble(_kSpeed) ?? _pointerSpeed).clamp(minSpeed, maxSpeed);
    _naturalScroll = s.getBool(_kNatural) ?? _naturalScroll;
    _haptics = s.getBool(_kHaptics) ?? _haptics;
    _clipboardOff.addAll(s.getStringList(_kClipboardOff) ?? const []);
    _readVideoCodecs(s.getString(_kVideoCodecs));
    _readRecentApps(s.getString(_kRecentApps));
  }

  void _readRecentApps(String? text) {
    if (text == null) return;
    try {
      final json = jsonDecode(text);
      if (json is! Map<String, dynamic>) return;
      for (final MapEntry(:key, :value) in json.entries) {
        if (value is List) _recentApps[key] = [...value.whereType<String>()];
      }
    } on FormatException {
      // Not what this app wrote: start without them.
    }
  }

  void _readVideoCodecs(String? text) {
    if (text == null) return;
    try {
      final json = jsonDecode(text);
      if (json is! Map<String, dynamic>) return;
      final codecs = VideoCodec.values.asNameMap();
      for (final MapEntry(:key, :value) in json.entries) {
        final codec = codecs[value];
        if (codec != null && codec != VideoCodec.auto) _videoCodecs[key] = codec;
      }
    } on FormatException {
      // Not what this app wrote: start without picks.
    }
  }

  Future<void> setTouchMode(TouchMode mode) async {
    if (mode == _touchMode) return;
    _touchMode = mode;
    notifyListeners();
    await _store?.setString(_kMode, mode.name);
  }

  Future<void> setPointerSpeed(double speed) async {
    final v = speed.clamp(minSpeed, maxSpeed);
    if (v == _pointerSpeed) return;
    _pointerSpeed = v;
    notifyListeners();
    await _store?.setDouble(_kSpeed, v);
  }

  Future<void> setNaturalScroll(bool on) async {
    if (on == _naturalScroll) return;
    _naturalScroll = on;
    notifyListeners();
    await _store?.setBool(_kNatural, on);
  }

  /// Remembers that the hint on how [mode] works was shown. The answer of
  /// [coachSeen] changes at once; the write follows.
  Future<void> markCoachSeen(TouchMode mode) async {
    if (!_coachSeen.add(mode)) return;
    await _store?.setStringList(_kCoachSeen, [for (final m in _coachSeen) m.name]..sort());
  }

  /// Remembers that the hint about the changed gestures was shown.
  Future<void> markGestureNoticeSeen() async {
    if (_noticeSeen) return;
    _noticeSeen = true;
    await _store?.setBool(_kNotice, true);
  }

  /// Remembers that the note about the session staying connected was shown.
  Future<void> markKeptNoteSeen() async {
    if (_keptNoteSeen) return;
    _keptNoteSeen = true;
    await _store?.setBool(_kKeptNote, true);
  }

  Future<void> setHaptics(bool on) async {
    if (on == _haptics) return;
    _haptics = on;
    notifyListeners();
    await _store?.setBool(_kHaptics, on);
  }
}
