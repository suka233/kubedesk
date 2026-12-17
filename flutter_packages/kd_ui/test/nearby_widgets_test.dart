import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_ui/kd_ui.dart';

Widget _host(Widget child, {ThemeData? theme}) => MaterialApp(
  theme: theme ?? KdTheme.light(),
  home: Scaffold(body: Center(child: SizedBox(width: 420, child: child))),
);

void main() {
  testWidgets('KdFeatureCard shows the badge, and the body only when it has one', (tester) async {
    await tester.pumpWidget(
      _host(
        const Column(
          children: [
            KdFeatureCard(
              icon: Icons.cast,
              title: 'Cast',
              description: 'Show a screen',
              child: Text('body'),
            ),
            KdFeatureCard(
              icon: Icons.monitor,
              title: 'Second screen',
              description: 'Extend',
              badge: KdSoonBadge('Coming soon'),
            ),
          ],
        ),
      ),
    );
    expect(find.text('body'), findsOneWidget);
    expect(find.text('Coming soon'), findsOneWidget);
    expect(find.text('Second screen'), findsOneWidget);
  });

  testWidgets('KdPairingCode groups the digits and follows a new code', (tester) async {
    Widget code(String value) => _host(KdPairingCode(code: value));
    await tester.pumpWidget(code('314159'));
    expect(find.textContaining('314'), findsOneWidget);
    expect(find.bySemanticsLabel('3 1 4 1 5 9'), findsOneWidget);
    await tester.pumpWidget(code('271828'));
    await tester.pumpAndSettle();
    expect(find.textContaining('271'), findsOneWidget);
    expect(find.textContaining('314'), findsNothing);
  });

  testWidgets('KdCodeInput takes digits only and reports completion', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    String? done;
    await tester.pumpWidget(
      _host(KdCodeInput(controller: controller, onCompleted: (v) => done = v)),
    );
    await tester.tap(find.byType(KdCodeInput));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '12a3');
    await tester.pump();
    expect(controller.text, '123');
    expect(done, isNull);
    await tester.enterText(find.byType(TextField), '1234567');
    await tester.pump();
    expect(controller.text, '123456');
    expect(done, '123456');
    // The digits are drawn in the boxes.
    expect(find.text('6'), findsOneWidget);
  });

  testWidgets('KdCodeInput keeps its field for screen readers although it is not drawn', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(_host(KdCodeInput(controller: controller, semanticsLabel: 'Code')));
    // Throws when the field has no node in the semantics tree.
    final node = tester.getSemantics(find.byType(TextField));
    expect(node.getSemanticsData().flagsCollection.isTextField, isTrue);
    handle.dispose();
  });

  testWidgets('KdScreenGlyph copes with a size it cannot shape', (tester) async {
    await tester.pumpWidget(
      _host(
        const Row(
          children: [
            KdScreenGlyph(width: 1920, height: 1080),
            KdScreenGlyph(width: 0, height: 0, window: true, selected: true),
            KdScreenGlyph(width: 800, height: 3000),
          ],
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('KdSidePicker marks the chosen side and reports a tap on another', (tester) async {
    KdSide? picked;
    await tester.pumpWidget(
      _host(
        KdSidePicker(
          value: KdSide.right,
          onChanged: (s) => picked = s,
          labels: const {
            KdSide.left: 'Left',
            KdSide.right: 'Right',
            KdSide.top: 'Top',
            KdSide.bottom: 'Bottom',
          },
          centerLabel: 'Main screen',
        ),
      ),
    );
    expect(find.text('Main screen'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('side-top')));
    expect(picked, KdSide.top);
  });
}
