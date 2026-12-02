import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_ui/kd_ui.dart';

void main() {
  testWidgets('KdQrCode draws dark modules on a white tile in both themes', (tester) async {
    for (final theme in [KdTheme.light(), KdTheme.dark()]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: const Scaffold(
            body: Center(
              child: KdQrCode(
                data: 'kubedesk://guest?id=example',
                size: 160,
                semanticsLabel: 'Link',
              ),
            ),
          ),
        ),
      );
      expect(tester.getSize(find.byType(KdQrCode)), const Size(160, 160));
      final tile = tester.widget<DecoratedBox>(
        find.descendant(of: find.byType(KdQrCode), matching: find.byType(DecoratedBox)).first,
      );
      expect((tile.decoration as BoxDecoration).color, Colors.white);
      expect(find.bySemanticsLabel('Link'), findsOneWidget);
    }
  });

  test('KdQrCode.encode is deterministic and sized by the payload', () {
    final short = KdQrCode.encode('a');
    final long = KdQrCode.encode(
      'kubedesk://guest?server=https%3A%2F%2Fexample.com&id=device&code=x' * 3,
    );
    expect(KdQrCode.encode('a').moduleCount, short.moduleCount);
    expect(long.moduleCount, greaterThan(short.moduleCount));
  });
}
