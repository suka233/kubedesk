import 'package:flutter/foundation.dart';

import 'session.dart';

/// A notification the application of the other computer showed there. It is
/// best-effort: the other computer reads what its system lets it read, so a
/// notification can be missing, but one that is here is not made up.
@immutable
class AppViewNotification {
  const AppViewNotification({
    required this.appName,
    required this.title,
    required this.body,
    required this.timestampMs,
    required this.sequence,
    this.appViewId = 0,
  });

  factory AppViewNotification.fromJson(Map<String, dynamic> json) => AppViewNotification(
    appViewId: json['app_view_id'] as int? ?? 0,
    appName: json['app_name'] as String? ?? '',
    title: json['title'] as String? ?? '',
    body: json['body'] as String? ?? '',
    timestampMs: (json['timestamp_ms'] as num?)?.toInt() ?? 0,
    sequence: (json['sequence'] as num?)?.toInt() ?? 0,
  );

  /// The application's name as the other computer calls it.
  final String appName;

  /// Stable application view ID, or zero if the connection has only one view.
  final int appViewId;

  /// Either of the two can be empty, not both.
  final String title;
  final String body;

  /// When the notification was seen there, in milliseconds since the epoch.
  final int timestampMs;

  /// Counts up from 1 within one connection; a new connection starts again.
  final int sequence;

  /// There is something to show.
  bool get hasText => title.trim().isNotEmpty || body.trim().isNotEmpty;

  @override
  bool operator ==(Object other) =>
      other is AppViewNotification &&
      other.appViewId == appViewId &&
      other.appName == appName &&
      other.title == title &&
      other.body == body &&
      other.timestampMs == timestampMs &&
      other.sequence == sequence;

  @override
  int get hashCode => Object.hash(appName, title, body, timestampMs, sequence, appViewId);

  @override
  String toString() => 'AppViewNotification($sequence, $title)';
}

/// What the other computer tells about the application while it is shown: its
/// notifications, and the number on its icon.
abstract interface class AppViewActivityAccess {
  /// Each notification of the application, once.
  Stream<AppViewNotification> get appViewNotifications;

  /// The text on the application's icon (a count, mostly); null where there is
  /// none.
  String? get appViewBadge;

  /// Each change of [appViewBadge].
  Stream<String?> get appViewBadgeChanges;

  /// Badge text for each view that currently has a badge.
  Map<int, String> get appViewBadges;
  Stream<Map<int, String>> get appViewBadgesChanges;
}

extension RemoteSessionAppViewActivity on RemoteSession {
  AppViewActivityAccess? get appViewActivityAccess => switch (this) {
    final AppViewActivityAccess access => access,
    _ => null,
  };
}
