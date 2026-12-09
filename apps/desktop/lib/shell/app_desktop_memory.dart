import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Where the shortcut of a remote app was put on this computer.
enum ShortcutPlacement {
  /// Nowhere.
  none,

  /// In the Start menu (on a Mac: in Applications).
  menu,

  /// In the Start menu, and as a copy on the desktop.
  menuAndDesktop;

  bool get exists => this != none;

  static ShortcutPlacement fromName(Object? name) => values.firstWhere(
    (value) => value.name == name,
    orElse: () => none,
  );
}

/// What the person has done with one app of one other computer: a remote app is
/// told by the computer's ID and the app's identifier (its name where it has none),
/// the same two that make its link.
@immutable
class RemoteAppRecord {
  const RemoteAppRecord({
    required this.peerId,
    required this.appKey,
    required this.appName,
    required this.deviceName,
    this.iconPng,
    this.notifications = true,
    this.shortcut = ShortcutPlacement.none,
    this.shortcutName,
    this.usedAt,
  });

  final String peerId;
  final String appKey;

  /// How the app and the computer were called when they were last seen.
  final String appName;
  final String deviceName;
  final Uint8List? iconPng;

  /// Notifications of the app are shown here too. On unless the person said no.
  final bool notifications;
  final ShortcutPlacement shortcut;

  /// The name the shortcut was made with, which is how it is found again to be removed.
  final String? shortcutName;
  final DateTime? usedAt;

  RemoteAppRecord copyWith({
    String? appName,
    String? deviceName,
    Uint8List? iconPng,
    bool? notifications,
    ShortcutPlacement? shortcut,
    String? shortcutName,
    bool clearShortcutName = false,
    DateTime? usedAt,
  }) => RemoteAppRecord(
    peerId: peerId,
    appKey: appKey,
    appName: appName ?? this.appName,
    deviceName: deviceName ?? this.deviceName,
    iconPng: iconPng ?? this.iconPng,
    notifications: notifications ?? this.notifications,
    shortcut: shortcut ?? this.shortcut,
    shortcutName: clearShortcutName ? null : (shortcutName ?? this.shortcutName),
    usedAt: usedAt ?? this.usedAt,
  );

  Map<String, Object?> _toJson() => {
    'peerId': peerId,
    'appKey': appKey,
    'appName': appName,
    'deviceName': deviceName,
    if (iconPng != null) 'icon': base64Encode(iconPng!),
    'notifications': notifications,
    if (shortcut.exists) 'shortcut': shortcut.name,
    if (shortcutName != null) 'shortcutName': shortcutName,
    if (usedAt != null) 'usedAt': usedAt!.millisecondsSinceEpoch,
  };

  static RemoteAppRecord? _fromJson(Object? value) {
    if (value is! Map<String, dynamic>) return null;
    final peerId = value['peerId'];
    final appKey = value['appKey'];
    if (peerId is! String || appKey is! String || peerId.isEmpty || appKey.isEmpty) return null;
    Uint8List? icon;
    if (value['icon'] case final String text when text.isNotEmpty) {
      try {
        icon = base64Decode(text);
      } on FormatException {
        icon = null;
      }
    }
    return RemoteAppRecord(
      peerId: peerId,
      appKey: appKey,
      appName: value['appName'] as String? ?? appKey,
      deviceName: value['deviceName'] as String? ?? peerId,
      iconPng: icon,
      notifications: value['notifications'] as bool? ?? true,
      shortcut: ShortcutPlacement.fromName(value['shortcut']),
      shortcutName: value['shortcutName'] as String?,
      usedAt: value['usedAt'] is int
          ? DateTime.fromMillisecondsSinceEpoch(value['usedAt'] as int)
          : null,
    );
  }
}

/// What the person chose about remote apps as parts of this computer: whether the
/// app stays in the tray when the main window is closed, which apps may show their
/// notifications here, and which have a shortcut on this computer.
///
/// Kept in a small file next to the desktop preferences. A choice that cannot be
/// saved is lost on restart and nothing else.
class AppDesktopMemory extends ChangeNotifier {
  AppDesktopMemory({
    Iterable<RemoteAppRecord> initial = const [],
    this._keepInTray = true,
    this._file,
  }) {
    for (final record in initial) {
      _records[_key(record.peerId, record.appKey)] = record;
    }
  }

  /// Process-wide instance, created at start-up. Where there is none (a widget
  /// under test, a preview) nothing is remembered.
  static AppDesktopMemory? instance;

  static const fileName = 'app-desktop.json';

  /// Icons bigger than this are not kept: the list shows a letter instead.
  static const maxIconBytes = 48 * 1024;

  /// Reads what was saved in [directory]; the defaults where there is no readable file.
  static Future<AppDesktopMemory> open(String directory) async {
    final file = File('$directory/$fileName');
    final records = <RemoteAppRecord>[];
    var keepInTray = true;
    try {
      final json = jsonDecode(await file.readAsString());
      if (json is Map<String, dynamic>) {
        keepInTray = json['keepInTray'] as bool? ?? true;
        for (final entry in (json['apps'] as List<dynamic>? ?? const [])) {
          final record = RemoteAppRecord._fromJson(entry);
          if (record != null) records.add(record);
        }
      }
    } on Object {
      // No file yet, or one that is not ours: start with the defaults.
    }
    return AppDesktopMemory(initial: records, keepInTray: keepInTray, file: file);
  }

  final Map<String, RemoteAppRecord> _records = {};
  final File? _file;
  bool _keepInTray;
  Future<void> _writes = Future.value();

  static String _key(String peerId, String appKey) =>
      '${peerId.trim().toLowerCase()}|${appKey.trim().toLowerCase()}';

  /// Closing the main window while remote apps are open keeps KubeDesk in the tray.
  bool get keepInTray => _keepInTray;

  void setKeepInTray(bool value) {
    if (_keepInTray == value) return;
    _keepInTray = value;
    _save();
    notifyListeners();
  }

  /// The apps seen so far, the one used last first.
  List<RemoteAppRecord> get records {
    final list = _records.values.toList();
    list.sort((a, b) {
      final byTime = (b.usedAt?.millisecondsSinceEpoch ?? 0).compareTo(
        a.usedAt?.millisecondsSinceEpoch ?? 0,
      );
      return byTime != 0 ? byTime : a.appName.toLowerCase().compareTo(b.appName.toLowerCase());
    });
    return list;
  }

  RemoteAppRecord? record(String peerId, String appKey) => _records[_key(peerId, appKey)];

  /// Notifications of the app are shown here. They are, unless the person said no.
  bool notificationsOn(String peerId, String appKey) =>
      record(peerId, appKey)?.notifications ?? true;

  ShortcutPlacement shortcutOf(String peerId, String appKey) =>
      record(peerId, appKey)?.shortcut ?? ShortcutPlacement.none;

  /// Remembers that the app was seen, with the names and the icon it has now.
  void noteUsed(
    String peerId,
    String appKey, {
    required String appName,
    required String deviceName,
    Uint8List? iconPng,
    DateTime? at,
  }) {
    final known = record(peerId, appKey);
    final icon = iconPng != null && iconPng.length <= maxIconBytes ? iconPng : known?.iconPng;
    _put(
      (known ??
              RemoteAppRecord(
                peerId: peerId,
                appKey: appKey,
                appName: appName,
                deviceName: deviceName,
              ))
          .copyWith(
            appName: appName,
            deviceName: deviceName,
            iconPng: icon,
            usedAt: at ?? DateTime.now(),
          ),
    );
  }

  /// Notifications of the app are shown here, or not. The names are for the list in the
  /// settings, where the app is not there yet.
  void setNotifications(
    String peerId,
    String appKey,
    bool on, {
    String? appName,
    String? deviceName,
  }) {
    final known = record(peerId, appKey);
    if (known == null && on) return;
    final base =
        known ??
        RemoteAppRecord(
          peerId: peerId,
          appKey: appKey,
          appName: appName ?? appKey,
          deviceName: deviceName ?? peerId,
        );
    if (base.notifications == on && known != null) return;
    _put(base.copyWith(notifications: on));
  }

  /// A shortcut was made under [name].
  void rememberShortcut(
    String peerId,
    String appKey, {
    required ShortcutPlacement placement,
    required String name,
    required String appName,
    required String deviceName,
    Uint8List? iconPng,
  }) {
    final known = record(peerId, appKey);
    final icon = iconPng != null && iconPng.length <= maxIconBytes ? iconPng : known?.iconPng;
    _put(
      (known ??
              RemoteAppRecord(
                peerId: peerId,
                appKey: appKey,
                appName: appName,
                deviceName: deviceName,
              ))
          .copyWith(
            appName: appName,
            deviceName: deviceName,
            iconPng: icon,
            shortcut: placement,
            shortcutName: name,
          ),
    );
  }

  /// The shortcut is gone.
  void forgetShortcut(String peerId, String appKey) {
    final known = record(peerId, appKey);
    if (known == null || !known.shortcut.exists) return;
    _put(known.copyWith(shortcut: ShortcutPlacement.none, clearShortcutName: true));
  }

  void _put(RemoteAppRecord next) {
    _records[_key(next.peerId, next.appKey)] = next;
    _save();
    notifyListeners();
  }

  void _save() {
    final file = _file;
    if (file == null) return;
    final text = jsonEncode({
      'keepInTray': _keepInTray,
      'apps': [for (final record in records) record._toJson()],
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
