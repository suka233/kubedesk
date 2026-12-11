import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:kubedesk_desktop/features/settings/update_time.dart';
import 'package:kubedesk_desktop/l10n/gen/app_localizations_en.dart';
import 'package:kubedesk_desktop/l10n/gen/app_localizations_zh.dart';

void main() {
  setUpAll(() async {
    await initializeDateFormatting('en');
    await initializeDateFormatting('zh');
  });

  final now = DateTime(2026, 12, 11, 14, 36);
  final en = AppLocalizationsEn();
  final zh = AppLocalizationsZh();

  // The English clock has a narrow no-break space before AM and PM.
  String plain(String text) => text.replaceAll(' ', ' ');

  test('today is told with the clock time', () {
    expect(
      plain(describeLastChecked(en, DateTime(2026, 12, 11, 14, 32), now)),
      'Last checked today at 2:32 PM',
    );
    expect(describeLastChecked(zh, DateTime(2026, 12, 11, 14, 32), now), '上次检查：今天 14:32');
    expect(describeLastChecked(zh, DateTime(2026, 12, 11, 0, 5), now), '上次检查：今天 00:05');
  });

  test('yesterday is told as yesterday, also across midnight', () {
    expect(
      plain(describeLastChecked(en, DateTime(2026, 12, 10, 9, 5), now)),
      'Last checked yesterday at 9:05 AM',
    );
    expect(describeLastChecked(zh, DateTime(2026, 12, 10, 23, 59), now), '上次检查：昨天 23:59');
    // A check a few minutes ago that is on the other side of midnight.
    expect(
      describeLastChecked(zh, DateTime(2026, 12, 10, 23, 58), DateTime(2026, 12, 11, 0, 3)),
      '上次检查：昨天 23:58',
    );
  });

  test('an older day is told by its date, and the year only when it is not this one', () {
    expect(
      plain(describeLastChecked(en, DateTime(2026, 12, 8, 9, 5), now)),
      'Last checked Dec 8 at 9:05 AM',
    );
    expect(describeLastChecked(zh, DateTime(2026, 12, 8, 9, 5), now), '上次检查：12月8日 09:05');
    expect(
      plain(describeLastChecked(en, DateTime(2025, 12, 31, 18, 0), now)),
      'Last checked Dec 31, 2025 at 6:00 PM',
    );
    expect(describeLastChecked(zh, DateTime(2025, 12, 31, 18, 0), now), '上次检查：2025年12月31日 18:00');
  });

  test('a day boundary is a calendar one, not twenty-four hours', () {
    // Twenty-six hours ago, but the day before yesterday.
    expect(
      describeLastChecked(zh, DateTime(2026, 12, 9, 23, 0), DateTime(2026, 12, 11, 1, 0)),
      '上次检查：12月9日 23:00',
    );
    // Barely an hour ago, but yesterday.
    expect(
      describeLastChecked(zh, DateTime(2026, 12, 10, 23, 30), DateTime(2026, 12, 11, 0, 20)),
      '上次检查：昨天 23:30',
    );
  });

  test('a time in the future (the clock was changed) is still just a date', () {
    expect(describeLastChecked(zh, DateTime(2026, 12, 13, 8, 0), now), '上次检查：12月13日 08:00');
  });
}
