import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_ui/kd_ui.dart';

Widget _app(Widget home, {ThemeData? theme}) =>
    MaterialApp(theme: theme ?? KdTheme.light(), home: home);

void main() {
  testWidgets('KdPage shows the title, a back button and keeps the bottom bar', (tester) async {
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const KdPage(
                      title: 'Settings',
                      body: Text('content'),
                      bottom: Text('pinned'),
                    ),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('content'), findsOneWidget);
    expect(find.text('pinned'), findsOneWidget);
    expect(find.byType(BackButton), findsOneWidget);
  });

  testWidgets('KdNavRow is a touch target of at least 44 and reports taps', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: KdListGroup(
            children: [
              KdNavRow(title: 'One', icon: Icons.dns_outlined, onTap: () => taps++),
              const KdNavRow(title: 'Two', subtitle: 'second'),
            ],
          ),
        ),
      ),
    );
    final size = tester.getSize(find.widgetWithText(InkWell, 'One'));
    expect(size.height, greaterThanOrEqualTo(kdMinTouchTarget));
    await tester.tap(find.text('One'));
    expect(taps, 1);
    expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);
    expect(find.text('second'), findsOneWidget);
  });

  testWidgets('showKdSheet shows content and can be dismissed', (tester) async {
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showKdSheet<void>(
                  context,
                  title: 'Pick',
                  builder: (_) => const Padding(padding: EdgeInsets.all(16), child: Text('body')),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Pick'), findsOneWidget);
    expect(find.text('body'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('body'), findsNothing);
  });
}
