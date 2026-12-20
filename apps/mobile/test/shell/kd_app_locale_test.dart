import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/harness.dart';

void main() {
  Future<Locale> pump(WidgetTester tester, List<Locale> system) async {
    tester.platformDispatcher.localesTestValue = system;
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    late BuildContext inside;
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpMobileApp(
      tester,
      Builder(
        builder: (context) {
          inside = context;
          return const SizedBox.shrink();
        },
      ),
    );
    return Localizations.localeOf(inside);
  }

  testWidgets('follows a Chinese or English system', (tester) async {
    expect(await pump(tester, const [Locale('zh', 'CN')]), const Locale('zh'));
    expect(await pump(tester, const [Locale('en', 'US')]), const Locale('en'));
  });

  testWidgets('falls back to English for any other language', (tester) async {
    expect(await pump(tester, const [Locale('de', 'DE')]), const Locale('en'));
    expect(await pump(tester, const [Locale('fr')]), const Locale('en'));
  });
}
