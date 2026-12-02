import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/src/dart_error_deduplicator.dart';

void main() {
  test('counts repeats and starts a new minute after each summary', () {
    final deduplicator = DartErrorDeduplicator();

    expect(deduplicator.record('build error', Duration.zero), 0);
    expect(deduplicator.record('build error', const Duration(seconds: 1)), isNull);
    expect(deduplicator.record('build error', const Duration(milliseconds: 59999)), isNull);
    expect(deduplicator.record('build error', const Duration(minutes: 1)), 3);
    expect(deduplicator.record('build error', const Duration(seconds: 119)), isNull);
    expect(deduplicator.record('build error', const Duration(minutes: 2)), 2);
  });

  test('keeps a separate count and interval for different messages', () {
    final deduplicator = DartErrorDeduplicator();

    expect(deduplicator.record('build error', Duration.zero), 0);
    expect(deduplicator.record('callback error', const Duration(seconds: 30)), 0);
    expect(deduplicator.record('callback error', const Duration(seconds: 45)), isNull);
    expect(deduplicator.record('build error', const Duration(seconds: 60)), 1);
    expect(deduplicator.record('callback error', const Duration(seconds: 60)), isNull);
    expect(deduplicator.record('callback error', const Duration(seconds: 90)), 3);
  });

  test('summarizes a late repeat without logging the full message again', () {
    final deduplicator = DartErrorDeduplicator();

    expect(deduplicator.record('build error', Duration.zero), 0);
    expect(deduplicator.record('build error', const Duration(hours: 1)), 1);
  });
}
