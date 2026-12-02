import 'package:flutter_test/flutter_test.dart';

/// Lets routes, sheets and microtask chains finish without waiting for the
/// frame queue to go idle: pages shown on top may run endless animations.
Future<void> settle(WidgetTester tester, {int steps = 8}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
