import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/nearby/cast_view_page.dart';

import '../../support/harness.dart';

IncomingCast _incoming({bool control = false, String id = 'in-1'}) {
  final session = MockRemoteSession(
    options: const MockOptions.test(),
    sessionId: id,
    peerId: 'studio-laptop',
    peerName: 'Studio Laptop',
    viewOnly: !control,
  );
  addTearDown(session.close);
  return IncomingCast(
    sessionId: id,
    fromId: 'studio-laptop',
    fromName: 'Studio Laptop',
    sourceName: 'Main Display',
    controlAllowed: control,
    session: session,
  );
}

Future<void> _openViewer(
  WidgetTester tester,
  IncomingCast incoming, {
  Size size = kPhone,
}) async {
  await pumpMobileApp(
    tester,
    Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => CastViewer.show(Navigator.of(context), incoming),
            child: const Text('open viewer'),
          ),
        ),
      ),
    ),
    size: size,
  );
  await tester.tap(find.text('open viewer'));
  await tester.pumpAndSettle();
}

double _barOpacity(WidgetTester tester) => tester
    .widget<AnimatedOpacity>(
      find.ancestor(
        of: find.byKey(const ValueKey('cast-viewer-bar')),
        matching: find.byType(AnimatedOpacity),
      ),
    )
    .opacity;

void main() {
  testWidgets('the picture fills the page, with the bar up at first and no toolbar', (
    tester,
  ) async {
    await _openViewer(tester, _incoming());
    expect(find.byKey(const ValueKey('cast-view-page')), findsOneWidget);
    expect(_barOpacity(tester), 1);
    expect(find.text('Studio Laptop'), findsOneWidget);
    expect(find.text('Main Display'), findsOneWidget);
    expect(find.text('View only'), findsOneWidget);
    expect(find.text('Stop'), findsOneWidget);
    // The page of a remote session has a toolbar of its own, which this one must not.
    expect(find.byTooltip('Keyboard'), findsNothing);
  });

  testWidgets('the bar goes by itself and comes back with a touch', (tester) async {
    await _openViewer(tester, _incoming(control: true));
    expect(_barOpacity(tester), 1);
    await tester.pump(kCastBarStay + const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(_barOpacity(tester), 0);
    // The hidden bar is not in the way of the picture.
    final ignoring = tester.widget<IgnorePointer>(
      find
          .ancestor(
            of: find.byKey(const ValueKey('cast-viewer-bar')),
            matching: find.byType(IgnorePointer),
          )
          .first,
    );
    expect(ignoring.ignoring, isTrue);
    await tester.tapAt(const Offset(195, 400));
    await tester.pumpAndSettle();
    expect(_barOpacity(tester), 1);
    // Where the picture can be operated a tap does not put the bar away.
    await tester.tapAt(const Offset(195, 400));
    await tester.pumpAndSettle();
    expect(_barOpacity(tester), 1);
    await tester.pump(kCastBarStay + const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
  });

  testWidgets('where the picture cannot be operated, a tap puts the bar away and brings it back', (
    tester,
  ) async {
    await _openViewer(tester, _incoming());
    await tester.tapAt(const Offset(195, 400));
    await tester.pumpAndSettle();
    expect(_barOpacity(tester), 0);
    await tester.tapAt(const Offset(195, 400));
    await tester.pumpAndSettle();
    expect(_barOpacity(tester), 1);
    await tester.pump(kCastBarStay + const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
  });

  testWidgets('it says when the picture can be operated', (tester) async {
    await _openViewer(tester, _incoming(control: true));
    expect(find.text('Can operate'), findsOneWidget);
    expect(find.text('View only'), findsNothing);
    await tester.pump(kCastBarStay + const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
  });

  testWidgets('hiding the picture keeps the cast, stopping ends it', (tester) async {
    final incoming = _incoming();
    await _openViewer(tester, incoming);
    await tester.tap(find.byKey(const ValueKey('cast-viewer-hide')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cast-view-page')), findsNothing);
    expect(incoming.session.currentState.isClosed, isFalse);

    await tester.tap(find.text('open viewer'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cast-view-page')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cast-viewer-stop')));
    await tester.pumpAndSettle();
    expect(incoming.session.currentState.isClosed, isTrue);
    expect(find.byKey(const ValueKey('cast-view-page')), findsNothing);
  });

  testWidgets('showing the same cast twice puts up one page', (tester) async {
    final incoming = _incoming();
    await _openViewer(tester, incoming);
    CastViewer.show(
      Navigator.of(tester.element(find.byKey(const ValueKey('cast-view-page')))),
      incoming,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cast-view-page')), findsOneWidget);
    CastViewer.dismiss();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cast-view-page')), findsNothing);
  });

  testWidgets('a cast that ended says so', (tester) async {
    final incoming = _incoming();
    await _openViewer(tester, incoming);
    await incoming.session.close();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('The cast has ended'), findsOneWidget);
    await tester.pump(kCastBarStay + const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
  });

  for (final (name, size) in [
    ('portrait', kPhone),
    ('landscape', kPhoneLandscape),
    ('small', kSmallPhone),
  ]) {
    testWidgets('the bar fits a $name screen', (tester) async {
      await _openViewer(tester, _incoming(control: true), size: size);
      expect(tester.takeException(), isNull);
      final bar = tester.getRect(find.byKey(const ValueKey('cast-viewer-bar')));
      expect(bar.left, greaterThanOrEqualTo(0));
      expect(bar.right, lessThanOrEqualTo(size.width));
      await tester.pump(kCastBarStay + const Duration(milliseconds: 50));
      await tester.pumpAndSettle();
    });
  }
}
