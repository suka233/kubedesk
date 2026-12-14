import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_opening_cover.dart';

import '../_harness.dart';

const _cover = ValueKey('app-window-opening');
const _bar = ValueKey('app-window-opening-bar');
const _slow = ValueKey('app-window-opening-slow');
const _failed = ValueKey('app-window-opening-failed');
const _retry = ValueKey('app-window-opening-retry');
const _picture = ValueKey('picture');

const _slowText = 'The other computer is slow to respond. Waiting for the picture…';

/// The cover over a picture, in the place the window view gives it. [state] changes what it is
/// told, as the window view does.
class _Host extends StatefulWidget {
  const _Host({
    super.key,
    this.pictureShown = false,
    this.failure,
    this.onRetry,
    this.windowTitle,
    this.size = const Size(500, 360),
    this.noAnimations = false,
  });

  final bool pictureShown;
  final String? failure;
  final VoidCallback? onRetry;
  final String? windowTitle;
  final Size size;
  final bool noAnimations;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late bool pictureShown = widget.pictureShown;
  late String? failure = widget.failure;
  int taps = 0;

  /// What the window view tells the cover next.
  void tell({required bool shown, String? failure}) => setState(() {
    pictureShown = shown;
    this.failure = failure;
  });

  @override
  Widget build(BuildContext context) {
    Widget child = Align(
      alignment: Alignment.topLeft,
      child: SizedBox.fromSize(
        size: widget.size,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // The picture, under the cover: a thing that takes a tap.
            GestureDetector(
              key: _picture,
              onTap: () => taps++,
              child: const ColoredBox(color: Color(0xFF3355AA)),
            ),
            AppWindowOpeningCover(
              appName: 'Notes',
              windowTitle: widget.windowTitle,
              pictureShown: pictureShown,
              failure: failure,
              onRetry: widget.onRetry,
            ),
          ],
        ),
      ),
    );
    if (widget.noAnimations) {
      child = MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child,
      );
    }
    return child;
  }
}

Future<GlobalKey<_HostState>> _pump(
  WidgetTester tester,
  _Host Function(Key key) host, {
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
}) async {
  tester.view
    ..physicalSize = const Size(600, 460)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final key = GlobalKey<_HostState>();
  await tester.pumpWidget(
    SessionHarness(locale: locale, brightness: brightness, child: host(key)),
  );
  return key;
}

/// The opacity of the cover as a whole (what is inside it fades on its own as well).
double _opacity(WidgetTester tester) => tester
    .widget<FadeTransition>(
      find
          .descendant(
            of: find.byType(AppWindowOpeningCover),
            matching: find.byType(FadeTransition),
          )
          .first,
    )
    .opacity
    .value;

/// Lets what the cover was told take effect, and its switch from one thing to another end
/// (an animation begins with the frame after the one that builds it).
Future<void> _transition(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  group('waiting', () {
    testWidgets('the app, and a thin bar; nothing about being slow at first', (tester) async {
      await _pump(tester, (key) => _Host(key: key, windowTitle: 'Meeting notes'));
      expect(find.byKey(_cover), findsOneWidget);
      expect(find.text('Notes'), findsOneWidget);
      expect(find.text('Meeting notes'), findsOneWidget);
      expect(find.byKey(_bar), findsOneWidget);
      expect(tester.getSize(find.byKey(_bar)).height, lessThanOrEqualTo(4));
      expect(find.byKey(_slow), findsNothing);
      expect(find.byKey(_failed), findsNothing);
      expect(find.byKey(const ValueKey('app-icon-fallback')), findsOneWidget);
      expect(
        find.bySemanticsLabel('Opening a window of Notes'),
        findsOneWidget,
        reason: 'what a screen reader says',
      );
      // The cover is the whole of the window's place.
      expect(tester.getSize(find.byKey(_cover)), const Size(500, 360));
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('after 3 s it says that the other computer is slow, and keeps the bar', (
      tester,
    ) async {
      await _pump(tester, (key) => _Host(key: key));
      final nameAt = tester.getTopLeft(find.byKey(const ValueKey('app-window-opening-name')));
      await tester.pump(const Duration(milliseconds: 2990));
      expect(find.text(_slowText), findsNothing, reason: 'not before 3 s');
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(_slowText), findsOneWidget);
      expect(find.byKey(_bar), findsOneWidget);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('app-window-opening-name'))),
        nameAt,
        reason: 'the icon and the name do not move when the line comes',
      );
    });

    testWidgets('in Chinese', (tester) async {
      await _pump(tester, (key) => _Host(key: key), locale: const Locale('zh'));
      expect(find.bySemanticsLabel('正在打开 Notes 的窗口'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      expect(find.text('对方电脑响应较慢，正在等待画面…'), findsOneWidget);
    });
  });

  group('failed', () {
    testWidgets('the reason and a button that tries again', (tester) async {
      var retries = 0;
      await _pump(
        tester,
        (key) => _Host(
          key: key,
          failure: 'The app did not open a window in time.',
          onRetry: () => retries++,
        ),
      );
      expect(find.byKey(_failed), findsOneWidget);
      expect(find.text('This window could not be opened'), findsOneWidget);
      expect(find.text('The app did not open a window in time.'), findsOneWidget);
      expect(find.byKey(_bar), findsNothing);
      await tester.tap(find.byKey(_retry));
      await tester.pump();
      expect(retries, 1);
      // A failure is not slow, however long it stays.
      await tester.pump(const Duration(seconds: 10));
      expect(find.byKey(_slow), findsNothing);
    });

    testWidgets('no button where there is nothing to call, no reason line where there is none', (
      tester,
    ) async {
      await _pump(tester, (key) => _Host(key: key, failure: ''));
      expect(find.byKey(_failed), findsOneWidget);
      expect(find.byKey(_retry), findsNothing);
      expect(find.byKey(const ValueKey('app-window-opening-reason')), findsNothing);
    });

    testWidgets('trying again begins the wait anew, and the slow line goes', (tester) async {
      final key = await _pump(tester, (key) => _Host(key: key, onRetry: () {}));
      await tester.pump(const Duration(seconds: 4));
      expect(find.byKey(_slow), findsOneWidget);

      key.currentState!.tell(shown: false, failure: 'No luck.');
      await _transition(tester);
      expect(find.byKey(_failed), findsOneWidget);
      expect(find.byKey(_slow), findsNothing);

      key.currentState!.tell(shown: false);
      await _transition(tester);
      expect(find.byKey(_bar), findsOneWidget);
      expect(find.byKey(_slow), findsNothing, reason: 'the wait begins anew');
      await tester.pump(const Duration(milliseconds: 2400));
      expect(find.byKey(_slow), findsNothing, reason: '2.8 s after it was tried again');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(_slow), findsOneWidget);
    });

    testWidgets('a long reason in a small window does not overflow; it scrolls', (tester) async {
      await _pump(
        tester,
        (key) => _Host(
          key: key,
          size: const Size(220, 180),
          failure: 'A reason that goes on and on about what could not be done and why. ' * 6,
          onRetry: () {},
          windowTitle: 'A window title that is longer than the room there is for it here',
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.byKey(_retry), findsOneWidget);
    });
  });

  group('the first picture', () {
    testWidgets('the cover fades out, lets the pointer through, and is gone', (tester) async {
      final key = await _pump(tester, (key) => _Host(key: key));
      await tester.pump(const Duration(seconds: 1));
      expect(_opacity(tester), 1);

      key.currentState!.tell(shown: true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(_opacity(tester), allOf(greaterThan(0), lessThan(1)));
      expect(find.byKey(_cover), findsOneWidget, reason: 'still there while it fades');
      // The pointer goes through to the picture while the cover fades.
      await tester.tapAt(const Offset(250, 180));
      expect(key.currentState!.taps, 1);

      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(_cover), findsNothing);
      expect(find.byType(AppWindowOpeningCover), findsOneWidget);
      // Nothing is left running: no slow timer after the picture has come.
      await tester.pump(const Duration(seconds: 5));
      expect(find.byKey(_slow), findsNothing);
    });

    testWidgets('with the picture there from the start, nothing is drawn', (tester) async {
      await _pump(tester, (key) => _Host(key: key, pictureShown: true));
      expect(find.byKey(_cover), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      expect(find.byKey(_slow), findsNothing);
    });

    testWidgets('where animations are off it goes at once', (tester) async {
      final key = await _pump(tester, (key) => _Host(key: key, noAnimations: true));
      key.currentState!.tell(shown: true);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(_cover), findsNothing);
    });

    testWidgets('a window whose picture is awaited again gets the cover again', (tester) async {
      final key = await _pump(tester, (key) => _Host(key: key, pictureShown: true));
      key.currentState!.tell(shown: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(_cover), findsOneWidget);
      expect(_opacity(tester), 1);
      await tester.pump(const Duration(seconds: 4));
      expect(find.byKey(_slow), findsOneWidget);
    });

    testWidgets('a failure that is followed by a picture goes away too', (tester) async {
      final key = await _pump(tester, (key) => _Host(key: key, failure: 'No luck.'));
      key.currentState!.tell(shown: true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(_cover), findsNothing);
      await tester.pump(const Duration(seconds: 5));
    });
  });

  testWidgets('dark, and in a very small window, nothing overflows', (tester) async {
    await _pump(
      tester,
      (key) => _Host(key: key, size: const Size(150, 110), windowTitle: 'Title'),
      brightness: Brightness.dark,
    );
    await tester.pump(const Duration(seconds: 4));
    expect(tester.takeException(), isNull);
    expect(find.byKey(_slow), findsOneWidget);
  });
}
