import 'package:intl/intl.dart';

import '../../l10n/l10n.dart';

/// Describes how long ago [time] was: "Just now", "5 minutes ago", "Yesterday",
/// "3 days ago", or the date for older entries.
String relativeTime(AppLocalizations l, DateTime time, DateTime now) {
  final diff = now.difference(time);
  if (diff.inSeconds < 60) return l.homeTimeNow;
  if (diff.inMinutes < 60) return l.homeTimeMinutes(diff.inMinutes);
  final today = DateTime.utc(now.year, now.month, now.day);
  final day = DateTime.utc(time.year, time.month, time.day);
  final days = today.difference(day).inDays;
  if (days == 0) return l.homeTimeHours(diff.inHours);
  if (days == 1) return l.homeTimeYesterday;
  if (days < 7) return l.homeTimeDays(days);
  return DateFormat.yMMMd(l.localeName).format(time);
}
