import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';

import 'harness.dart';

void main() {
  testWidgets('the harness shows a page inside the real app shell', (tester) async {
    await pumpMobileApp(
      tester,
      Builder(builder: (context) => Scaffold(body: Text(context.l10n.actionCancel))),
    );
    expect(find.text('Cancel'), findsOneWidget);
  });
}
