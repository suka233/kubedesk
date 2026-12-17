import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/nearby/cast_view_page.dart';
import 'package:kubedesk_mobile/shell/screen_awake.dart';

import '../../support/harness.dart';
import '../../support/presentation_calls.dart';

/// A session whose first picture is shown when the test says so.
class _SilentSession extends MockRemoteSession {
  _SilentSession()
    : super(
        options: const MockOptions.test(),
        sessionId: 'in-silent',
        peerId: 'studio-laptop',
        peerName: 'Studio Laptop',
        viewOnly: true,
      );

  final _pictures = StreamController<ui.Image>.broadcast();
  ui.Image? _shown;

  @override
  ui.Image? get latestFrame => _shown;

  @override
  Stream<ui.Image>? get frames => _pictures.stream;

  void show(ui.Image image) {
    _shown = image;
    _pictures.add(image);
  }

  @override
  Future<void> close() async {
    // Not waited for: the listeners hear it on a microtask of the test's own zone.
    unawaited(_pictures.close());
    await super.close();
  }
}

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

  group('before the first picture', () {
    Future<(_SilentSession, IncomingCast)> open(WidgetTester tester) async {
      final session = _SilentSession();
      addTearDown(session.close);
      final incoming = IncomingCast(
        sessionId: 'in-silent',
        fromId: 'studio-laptop',
        fromName: 'Studio Laptop',
        sourceName: 'Main Display',
        controlAllowed: false,
        session: session,
      );
      await pumpMobileApp(
        tester,
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => CastViewer.show(Navigator.of(context), incoming),
              child: const Text('open viewer'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open viewer'));
      // The page waits with a spinner, which never lets the screen settle.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      return (session, incoming);
    }

    testWidgets('it says it waits, until the first frame is there', (tester) async {
      final (session, incoming) = await open(tester);
      expect(find.text('Waiting for the picture…'), findsOneWidget);

      session.show(await tester.runAsync(() => createTestImage(width: 4, height: 4)) as ui.Image);
      expect(await tester.runAsync(() => incoming.firstFrame), isTrue);
      await tester.pump();
      expect(find.text('Waiting for the picture…'), findsNothing);
      await incoming.stop();
      await tester.pumpAndSettle();
    });

    testWidgets('a cast that ends first says so, and does not go on waiting', (tester) async {
      final (session, incoming) = await open(tester);
      expect(find.text('Waiting for the picture…'), findsOneWidget);
      await tester.runAsync(session.close);
      await tester.pump();
      await tester.pump();
      expect(find.text('Waiting for the picture…'), findsNothing);
      expect(find.text('The cast has ended'), findsOneWidget);
      expect(await tester.runAsync(() => incoming.firstFrame), isFalse);
      await tester.pumpAndSettle();
    });
  });

  testWidgets('it says when the picture can be operated', (tester) async {
    await _openViewer(tester, _incoming(control: true));
    expect(find.text('Can operate'), findsOneWidget);
    expect(find.text('View only'), findsNothing);
    await tester.pump(kCastBarStay + const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
  });

  group('going back', () {
    testWidgets('asks whether to stop receiving, and keep watching stays', (tester) async {
      final incoming = _incoming();
      await _openViewer(tester, incoming);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Stop receiving this cast?'), findsOneWidget);
      expect(
        find.text("The cast ends and the sender's screen is no longer shown here."),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('cast-viewer-keep')));
      await tester.pumpAndSettle();
      expect(find.text('Stop receiving this cast?'), findsNothing);
      expect(find.byKey(const ValueKey('cast-view-page')), findsOneWidget);
      expect(incoming.session.currentState.isClosed, isFalse);
    });

    testWidgets('Stop ends the cast and leaves the page', (tester) async {
      final incoming = _incoming();
      await _openViewer(tester, incoming);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('cast-viewer-stop-confirm')));
      await tester.pumpAndSettle();
      expect(incoming.session.currentState.isClosed, isTrue);
      expect(find.byKey(const ValueKey('cast-view-page')), findsNothing);
      // Back on the page it came from.
      expect(find.text('open viewer'), findsOneWidget);
    });

    testWidgets('the bar has no way to hide the picture, and its Stop ends the cast at once', (
      tester,
    ) async {
      final incoming = _incoming();
      await _openViewer(tester, incoming);
      expect(find.byKey(const ValueKey('cast-viewer-hide')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('cast-viewer-stop')));
      await tester.pumpAndSettle();
      expect(find.text('Stop receiving this cast?'), findsNothing);
      expect(incoming.session.currentState.isClosed, isTrue);
      expect(find.byKey(const ValueKey('cast-view-page')), findsNothing);
    });

    testWidgets('a cast that is over is left without a question', (tester) async {
      final incoming = _incoming();
      await _openViewer(tester, incoming);
      await incoming.session.close();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Stop receiving this cast?'), findsNothing);
      expect(find.byKey(const ValueKey('cast-view-page')), findsNothing);
    });

    testWidgets('the question reads in Chinese too', (tester) async {
      final incoming = _incoming();
      await pumpMobileApp(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => CastViewer.show(Navigator.of(context), incoming),
            child: const Text('open viewer'),
          ),
        ),
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      await tester.tap(find.text('open viewer'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('停止接收这次投屏？'), findsOneWidget);
      expect(find.text('停止'), findsWidgets);
      expect(find.text('继续观看'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('cast-viewer-keep')));
      await tester.pumpAndSettle();
      await incoming.stop();
      await tester.pumpAndSettle();
    });
  });

  group('the screen', () {
    late PresentationCalls presentation;
    List<bool> calls() => presentation.awake;

    setUp(() => presentation = recordPresentation());

    testWidgets('stays on while the cast is shown and may turn off when it is over', (
      tester,
    ) async {
      final incoming = _incoming();
      await _openViewer(tester, incoming);
      expect(ScreenAwake.holders, 1);
      expect(calls(), [true]);
      await incoming.stop();
      await tester.pumpAndSettle();
      CastViewer.dismiss();
      await tester.pumpAndSettle();
      expect(ScreenAwake.holders, 0);
      expect(calls(), [true, false]);
    });

    testWidgets('holds are counted, so that one page letting go does not turn it off', (
      tester,
    ) async {
      await ScreenAwake.hold();
      await ScreenAwake.hold();
      expect(calls(), [true]);
      await ScreenAwake.release();
      expect(calls(), [true]);
      await ScreenAwake.release();
      expect(calls(), [true, false]);
      // A release too many changes nothing.
      await ScreenAwake.release();
      expect(ScreenAwake.holders, 0);
      expect(calls(), [true, false]);
    });

    testWidgets('where the platform has no such channel nothing goes wrong', (tester) async {
      presentation.missing = true;
      await ScreenAwake.hold();
      await ScreenAwake.release();
      expect(ScreenAwake.holders, 0);
    });

    testWidgets(
      'a hold and the low-latency presentation are one request, so none undoes the other',
      (
        tester,
      ) async {
        // The page of a cast holds the screen awake, while the gate turns the presentation on.
        await ScreenAwake.hold();
        final rate = await ScreenAwake.setLowLatency(true);
        expect(rate, 60);
        expect(presentation.calls.last, (lowLatency: true, keepAwake: true));

        // Letting go of the page leaves the screen awake for as long as the presentation is.
        await ScreenAwake.release();
        expect(presentation.calls.last, (lowLatency: true, keepAwake: true));

        // Only when both are done is the window put back.
        await ScreenAwake.setLowLatency(false);
        expect(presentation.calls.last, (lowLatency: false, keepAwake: false));
        final count = presentation.calls.length;
        // And nothing is told again about what was put back.
        await ScreenAwake.setLowLatency(false);
        expect(presentation.calls.length, count);
      },
    );

    testWidgets('the presentation turned off while a page still holds keeps the screen on', (
      tester,
    ) async {
      await ScreenAwake.setLowLatency(true);
      await ScreenAwake.hold();
      await ScreenAwake.setLowLatency(false);
      expect(presentation.calls.last, (lowLatency: false, keepAwake: true));
      await ScreenAwake.release();
      expect(presentation.calls.last, (lowLatency: false, keepAwake: false));
    });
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
