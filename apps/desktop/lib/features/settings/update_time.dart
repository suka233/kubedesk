import 'package:intl/intl.dart';

import '../../l10n/l10n.dart';

/// When the last update check was, in the person's own words and local time:
/// "Last checked today at 2:32 PM", yesterday the same way, and an older day with its
/// date (and the year when it is not this one). [time] and [now] must both be local.
///
/// It never says "just now": the line is not redrawn every minute, and a wrong
/// "just now" is worse than the clock time.
String describeLastChecked(AppLocalizations l, DateTime time, DateTime now) {
  final locale = l.localeName;
  final clock = DateFormat.jm(locale).format(time);
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(time.year, time.month, time.day);
  // Calendar days, so that a daylight-saving change does not move a day.
  final days = DateTime.utc(
    today.year,
    today.month,
    today.day,
  ).difference(DateTime.utc(day.year, day.month, day.day)).inDays;
  if (days == 0) return l.updateCheckedToday(clock);
  if (days == 1) return l.updateCheckedYesterday(clock);
  final date = time.year == now.year
      ? DateFormat.MMMd(locale).format(time)
      : DateFormat.yMMMd(locale).format(time);
  return l.updateCheckedOn(date, clock);
}
