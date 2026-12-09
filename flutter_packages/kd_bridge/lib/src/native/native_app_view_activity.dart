import 'dart:async';
import 'dart:convert';

import '../../kd_bridge.dart';

/// The notifications and the badge of the remote application, from the
/// `app_view_notification` and `app_view_badge` events.
class NativeAppViewActivity {
  final _notifications = StreamController<AppViewNotification>.broadcast();
  final _badges = StreamController<String?>.broadcast();
  final _badgeChanges = StreamController<Map<int, String>>.broadcast();
  Map<int, String> _values = const {};

  Stream<AppViewNotification> get notifications => _notifications.stream;
  String? get badge => _values.values.firstOrNull;
  Map<int, String> get badges => _values;
  Stream<Map<int, String>> get badgesChanges => _badgeChanges.stream;
  Stream<String?> get badgeChanges => _badges.stream;

  /// Takes the `app_view_notification` event. One that cannot be read, or has
  /// nothing to show, is dropped.
  void receiveNotification(String text) {
    final value = _decode(text);
    if (value == null || _notifications.isClosed) return;
    final notification = AppViewNotification.fromJson(value);
    if (notification.hasText) _notifications.add(notification);
  }

  /// Takes the `app_view_badge` event: the text, empty where the badge is gone.
  void receiveBadge(String text) {
    final value = _decode(text);
    if (value == null) return;
    final label = (value['text'] as String?)?.trim();
    final id = value['app_view_id'] as int? ?? 0;
    final next = Map<int, String>.of(_values);
    if (label == null || label.isEmpty) {
      if (next.remove(id) == null) return;
    } else {
      if (next[id] == label) return;
      next[id] = label;
    }
    _set(next);
  }

  /// No application any more (it ended, or the session reconnected): no badge.
  void reset() {
    if (_values.isNotEmpty) _set({});
  }

  void removeEnded(Iterable<int> ids) {
    final next = Map<int, String>.of(_values);
    for (final id in ids) {
      next.remove(id);
    }
    if (next.length != _values.length) _set(next);
  }

  void _set(Map<int, String> next) {
    final before = badge;
    _values = Map.unmodifiable(next);
    if (!_badgeChanges.isClosed) _badgeChanges.add(_values);
    if (before != badge && !_badges.isClosed) _badges.add(badge);
  }

  static Map<String, dynamic>? _decode(String text) {
    try {
      final value = jsonDecode(text);
      return value is Map<String, dynamic> ? value : null;
    } on FormatException {
      return null;
    }
  }

  Future<void> dispose() async {
    await _notifications.close();
    await _badges.close();
    await _badgeChanges.close();
  }
}
