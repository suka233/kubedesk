import 'dart:async';
import 'dart:convert';

import '../../kd_bridge.dart';

/// The notifications and the badge of the remote application, from the
/// `app_view_notification` and `app_view_badge` events.
class NativeAppViewActivity {
  final _notifications = StreamController<AppViewNotification>.broadcast();
  final _badges = StreamController<String?>.broadcast();
  String? _badge;

  Stream<AppViewNotification> get notifications => _notifications.stream;
  String? get badge => _badge;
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
    _set(label == null || label.isEmpty ? null : label);
  }

  /// No application any more (it ended, or the session reconnected): no badge.
  void reset() => _set(null);

  void _set(String? next) {
    if (_badge == next) return;
    _badge = next;
    if (!_badges.isClosed) _badges.add(next);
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
  }
}
