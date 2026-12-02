import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/home/relative_time.dart';
import 'package:kubedesk_desktop/l10n/gen/app_localizations_en.dart';

void main() {
  final l = AppLocalizationsEn();

  test('yesterday uses calendar days across month, year and daylight-saving boundaries', () {
    for (final date in [
      DateTime(2026, 1, 1),
      DateTime(2024, 3, 1),
      DateTime(2026, 3, 9),
      DateTime(2026, 11, 2),
    ]) {
      for (final hour in [0, 1, 2, 19, 20, 23]) {
        final now = DateTime(date.year, date.month, date.day, hour, 30);
        final previousDay = DateTime(date.year, date.month, date.day - 1, 12);
        expect(relativeTime(l, previousDay, now), 'Yesterday', reason: '$now');
      }
    }
  });
}
