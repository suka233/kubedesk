import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/util/format.dart';

void main() {
  group('formatBytes', () {
    test('counts plain bytes below one KB', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(1), '1 B');
      expect(formatBytes(1023), '1023 B');
    });

    test('steps up by 1024 and keeps three significant digits', () {
      expect(formatBytes(1024), '1.00 KB');
      expect(formatBytes(1536), '1.50 KB');
      expect(formatBytes(10 * 1024), '10.0 KB');
      expect(formatBytes(100 * 1024), '100 KB');
      expect(formatBytes(1024 * 1024), '1.00 MB');
      expect(formatBytes(12897484), '12.3 MB');
      expect(formatBytes(1331439862), '1.24 GB');
      expect(formatBytes(1024 * 1024 * 1024), '1.00 GB');
    });

    test('a value that rounds up to the next unit is shown in that unit', () {
      expect(formatBytes(1024 * 1024 - 1), '1.00 MB');
      expect(formatBytes(1024 * 1024 * 1024 - 1), '1.00 GB');
      expect(formatBytes(1023 * 1024 + 900), '1.00 MB');
    });

    test('a value that rounds up to the next band keeps three digits', () {
      expect(formatBytes(10239), '10.0 KB');
      expect(formatBytes(102399), '100 KB');
    });

    test('goes on to TB for very large totals', () {
      expect(formatBytes(1024 * 1024 * 1024 * 1024), '1.00 TB');
    });
  });
}
