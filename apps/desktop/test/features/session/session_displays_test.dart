import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/display_layout.dart';
import 'package:kubedesk_desktop/features/session/display_picture.dart';
import 'package:kubedesk_desktop/features/session/session_displays.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '_harness.dart';

/// A mock Mac that can be told to fail, and that remembers where the pointer
/// was sent.
class _MacSession extends MockRemoteSession {
  _MacSession({super.options = const MockOptions.test(remoteVirtualDisplays: true)})
    : super(
        sessionId: 'mac-1',
        peerId: 'office-mac',
        peerName: 'Office Mac',
        peerPlatform: DevicePlatform.macos,
      );

  final moves = <(int, double, double)>[];
  final failures = StreamController<DisplayStreamFailure>.broadcast();
  final subscriptions = <List<int>>[];
  KdError? addError;
  KdError? removeError;

  @override
  Stream<DisplayStreamFailure> get displayFailures => failures.stream;

  @override
  Future<void> subscribeDisplays(List<int> displayIds) {
    subscriptions.add(List.of(displayIds));
    return super.subscribeDisplays(displayIds);
  }

  @override
  void sendMouseMoveToDisplay(int displayId, double x, double y) {
    moves.add((displayId, x, y));
    super.sendMouseMoveToDisplay(displayId, x, y);
  }

  @override
  Future<int> addVirtualDisplay({required int width, required int height}) async {
    final error = addError;
    if (error != null) throw error;
    return super.addVirtualDisplay(width: width, height: height);
  }

  @override
  Future<void> removeVirtualDisplay(int displayId) async {
    final error = removeError;
    if (error != null) throw error;
    return super.removeVirtualDisplay(displayId);
  }
}

/// A session with any number of displays that remembers what was subscribed.
class _FakeDisplays extends FakeRemoteSession implements SessionDisplayAccess {
  _FakeDisplays(int count)
    : super(
        displays: [
          for (var i = 0; i < count; i++)
            RemoteDisplay(
              id: i + 1,
              name: 'Display ${i + 1}',
              width: 800,
              height: 600,
              x: i * 800,
              primary: i == 0,
            ),
        ],
      );

  List<int> subscribed = [1];
  final subscriptions = <List<int>>[];
  final _changes = StreamController<List<int>>.broadcast();

  /// Tells that the subscription changed, as the session does on its own.
  void announce(List<int> ids) => _changes.add(ids);

  @override
  bool get supportsMultipleDisplays => true;
  @override
  bool get canAddVirtualDisplay => false;
  @override
  Stream<bool> get virtualDisplayAvailabilityChanges => const Stream.empty();
  @override
  List<int> get subscribedDisplayIds => subscribed;
  @override
  Stream<List<int>> get displaySubscriptionChanges => _changes.stream;
  @override
  Future<void> subscribeDisplays(List<int> displayIds) async {
    subscriptions.add(List.of(displayIds));
    subscribed = List.of(displayIds);
    _changes.add(subscribed);
    await selectDisplay(displayIds.first);
  }

  @override
  int? textureIdForDisplay(int displayId) => null;
  @override
  Stream<Map<int, int>> get displayTextureChanges => const Stream.empty();
  @override
  Stream<ui.Image>? framesForDisplay(int displayId) => null;
  @override
  ui.Image? latestFrameForDisplay(int displayId) => null;
  @override
  Stream<DisplayStreamFailure> get displayFailures => const Stream.empty();
  @override
  Stream<int> get displayRecoveries => const Stream.empty();
  @override
  Future<int> addVirtualDisplay({required int width, required int height}) =>
      throw UnimplementedError();
  @override
  Future<void> removeVirtualDisplay(int displayId) => throw UnimplementedError();
  @override
  void sendMouseMoveToDisplay(int displayId, double x, double y) =>
      log.add('move $displayId $x,$y');
}

class _MatchedDisplays extends _FakeDisplays implements MatchWindowAccess {
  _MatchedDisplays() : super(3);

  @override
  final matchWindowState = const MatchWindowState(
    supported: true,
    multiDisplay: true,
    display: MatchedDisplay(id: 3, width: 800, height: 600, hiDpi: false),
  );

  @override
  Stream<MatchWindowState> get matchWindowChanges => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PresentingDisplay extends _FakeDisplays implements SessionFramePresentation {
  _PresentingDisplay() : super(1);

  final _presentations = StreamController<void>.broadcast();
  bool _presented = false;

  @override
  int? textureIdForDisplay(int displayId) => 9;

  @override
  bool hasPresentedFrame({int? displayId}) => _presented;

  @override
  Stream<void> get framePresentationChanges => _presentations.stream;

  void present() {
    _presented = true;
    _presentations.add(null);
  }

  @override
  Future<void> close() async {
    await _presentations.close();
    await super.close();
  }
}

Future<(_MacSession, FakeWindowControls)> _pumpMac(
  WidgetTester tester, {
  _MacSession? session,
  Widget Function(RemoteSession)? page,
  Size size = const Size(1000, 600),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  final s = session ?? _MacSession();
  addTearDown(s.close);
  final controls = FakeWindowControls();
  await pumpSession(
    tester,
    page?.call(s) ?? SessionPage(session: s),
    controls: controls,
    size: size,
    brightness: brightness,
    locale: locale,
  );
  // The toolbar stays out for the length of the test.
  SessionViewState.of(s).toolbarPinned = true;
  await tester.pump();
  return (s, controls);
}

/// The buttons that open the "more" menu of a display in the display menu.
final moreButtons = find.byWidgetPredicate(
  (widget) =>
      widget.key is ValueKey<String> &&
      (widget.key! as ValueKey<String>).value.startsWith('display-more-'),
);

Future<void> openDisplayMenu(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.desktop_windows_outlined),
    ),
  );
  await tester.pumpAndSettle();
}

/// Opens the "more" menu of display [id] in the display menu.
Future<void> openMoreOf(WidgetTester tester, int id) async {
  await tester.tap(find.byKey(ValueKey('display-more-$id')));
  await tester.pumpAndSettle();
}

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

void main() {
  group('the tiled layout', () {
    test('puts the displays where the other computer has them', () {
      final tiles = TiledLayout.of(const [
        RemoteDisplay(id: 1, name: 'A', width: 1920, height: 1080, primary: true),
        RemoteDisplay(id: 2, name: 'B', width: 1440, height: 900, x: 1920, y: 180),
      ]);
      expect(tiles.size, const Size(3360, 1080));
      expect(tiles.tiles[0].rect, const Rect.fromLTWH(0, 0, 1920, 1080));
      expect(tiles.tiles[1].rect, const Rect.fromLTWH(1920, 180, 1440, 900));
    });

    test('a display to the left or above comes first, with negative positions', () {
      final tiles = TiledLayout.of(const [
        RemoteDisplay(id: 1, name: 'A', width: 1000, height: 800, primary: true),
        RemoteDisplay(id: 2, name: 'B', width: 600, height: 400, x: -600, y: -400),
      ]);
      expect(tiles.size, const Size(1600, 1200));
      expect(tiles.tiles[1].rect.topLeft, Offset.zero);
      expect(tiles.tiles[0].rect.topLeft, const Offset(600, 400));
    });

    test('with logical positions a Retina display keeps its real proportions', () {
      final tiles = TiledLayout.of(const [
        RemoteDisplay(
          id: 1,
          name: 'Built-in',
          width: 3024,
          height: 1964,
          scale: 2,
          primary: true,
          logicalX: 0,
          logicalY: 0,
        ),
        RemoteDisplay(
          id: 2,
          name: 'External',
          width: 1920,
          height: 1080,
          logicalX: 1512,
          logicalY: -100,
        ),
      ]);
      expect(tiles.tiles[0].rect.size, const Size(1512, 982));
      expect(tiles.tiles[1].rect.left, 1512);
      expect(tiles.size.width, 1512 + 1920);
      expect(tiles.tiles[0].pixelsPerUnit, 2);
      expect(tiles.tiles[1].pixelsPerUnit, 1);
    });

    test('a host that reports no arrangement gets its displays in a row', () {
      final tiles = TiledLayout.of(const [
        RemoteDisplay(id: 1, name: 'A', width: 1920, height: 1080, primary: true),
        RemoteDisplay(id: 2, name: 'B', width: 1280, height: 720),
      ]);
      expect(tiles.tiles[1].rect.left, 1920);
      expect(tiles.size, const Size(3200, 1080));
    });

    test('a point is routed to the display under it, in that display\'s pixels', () {
      final tiles = TiledLayout.of(const [
        RemoteDisplay(
          id: 1,
          name: 'Built-in',
          width: 3024,
          height: 1964,
          scale: 2,
          primary: true,
          logicalX: 0,
          logicalY: 0,
        ),
        RemoteDisplay(
          id: 2,
          name: 'External',
          width: 1920,
          height: 1080,
          logicalX: 1512,
          logicalY: 0,
        ),
      ]);
      final first = tiles.route(const Offset(100, 200))!;
      expect(first.display.id, 1);
      expect(first.position, const Offset(200, 400));
      final second = tiles.route(const Offset(1612, 50))!;
      expect(second.display.id, 2);
      expect(second.position, const Offset(100, 50));
      // Below the built-in display, where there is nothing: the nearest one, held to its edge.
      final below = tiles.route(const Offset(100, 1050))!;
      expect(below.display.id, 1);
      expect(below.position, const Offset(200, 1963));
    });
  });

  group('the display menu', () {
    testWidgets('lists the displays, marks the virtual one and offers the tiled view', (
      tester,
    ) async {
      final (s, _) = await _pumpMac(tester);
      await s.addVirtualDisplay(width: 1280, height: 720);
      await settle(tester);
      await openDisplayMenu(tester);
      Finder row(int id) => find.byKey(ValueKey('display-item-$id'));
      expect(find.descendant(of: row(1), matching: find.text('Display 1')), findsOneWidget);
      expect(find.descendant(of: row(1), matching: find.text('1920×1080')), findsOneWidget);
      expect(find.descendant(of: row(2), matching: find.text('Display 2')), findsOneWidget);
      expect(find.descendant(of: row(2), matching: find.text('1440×900')), findsOneWidget);
      final added = s.currentDisplays.last.id;
      // The ones this app asked for are named here, numbered.
      expect(
        find.descendant(of: row(added), matching: find.text('Virtual display 1')),
        findsOneWidget,
      );
      expect(find.descendant(of: row(added), matching: find.text('1280×720')), findsOneWidget);
      // The marker next to the virtual display, and only there; the main
      // display has its own.
      expect(find.text('Virtual'), findsOneWidget);
      expect(find.descendant(of: row(added), matching: find.text('Virtual')), findsOneWidget);
      expect(find.text('Primary'), findsOneWidget);
      expect(find.descendant(of: row(1), matching: find.text('Primary')), findsOneWidget);
      expect(find.text('All displays (tiled)'), findsOneWidget);
      expect(moreButtons, findsNWidgets(3));
    });

    testWidgets('choosing a display switches the tab to it, and keeps the other windows', (
      tester,
    ) async {
      final (s, controls) = await _pumpMac(tester);
      await openDisplayMenu(tester);
      await openMoreOf(tester, 2);
      await tester.tap(find.text('Open in new window'));
      await tester.pumpAndSettle();
      expect(s.subscribedDisplayIds, [1, 2]);
      expect(controls.displayWindows.single.$2, 2);
      // The tab goes to display 2 itself: the window's display stays subscribed.
      await openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-item-2')));
      await tester.pumpAndSettle();
      expect(s.activeDisplayId, 2);
      expect(s.subscribedDisplayIds, [2]);
      // Back to display 1: the window's display is still there.
      await openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-item-1')));
      await tester.pumpAndSettle();
      expect(s.subscribedDisplayIds, [1, 2]);
    });

    testWidgets('open in new window subscribes the display and opens a window titled with the '
        'computer and the display', (tester) async {
      final (s, controls) = await _pumpMac(tester);
      await openDisplayMenu(tester);
      await openMoreOf(tester, 2);
      await tester.tap(find.text('Open in new window'));
      await tester.pumpAndSettle();
      expect(s.subscribedDisplayIds, [1, 2]);
      final (session, display, title) = controls.displayWindows.single;
      expect(session, s);
      expect(display, 2);
      expect(title, 'Office Mac · Display 2');
    });

    testWidgets('a right click can open the display in a tab', (tester) async {
      final (s, controls) = await _pumpMac(tester);
      await openDisplayMenu(tester);
      final row = tester.getCenter(find.byKey(const ValueKey('display-item-2')));
      final mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await mouse.down(row);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(find.text('Open in new window'), findsOneWidget);
      await tester.tap(find.text('Open in tab'));
      await tester.pumpAndSettle();
      expect(controls.displayTabs, [(s, 2, 'Office Mac · Display 2')]);
      expect(controls.displayWindows, isEmpty);
      expect(s.subscribedDisplayIds, [1, 2]);
    });

    group('the menu of one display', () {
      final openWindow = find.text('Open in new window');

      /// Right-clicks the row of display [id] in the open display menu, the way
      /// a person does: the pointer rests on the row first.
      Future<TestGesture> rightClick(WidgetTester tester, int id) async {
        final row = tester.getCenter(find.byKey(ValueKey('display-item-$id')));
        final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await hover.addPointer(location: Offset.zero);
        await hover.moveTo(row);
        await tester.pump();
        await hover.removePointer();
        final click = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await click.down(row);
        await click.up();
        await click.removePointer();
        await tester.pumpAndSettle();
        final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await pointer.addPointer(location: row);
        addTearDown(pointer.removePointer);
        await tester.pump();
        return pointer;
      }

      testWidgets('does not follow the pointer: moving over the other rows leaves it open', (
        tester,
      ) async {
        await _pumpMac(tester);
        await openDisplayMenu(tester);
        final pointer = await rightClick(tester, 2);
        expect(openWindow, findsOneWidget);

        // Across the other row, the tiled entry, the toolbar, and back.
        for (final target in [
          tester.getCenter(find.byKey(const ValueKey('display-item-1'))),
          tester.getCenter(find.byKey(const ValueKey('display-menu-tiled'))),
          tester.getCenter(find.byKey(const ValueKey('display-item-2'))),
          tester.getCenter(find.byType(SessionToolbar)),
          tester.getCenter(openWindow),
        ]) {
          await pointer.moveTo(target);
          await tester.pumpAndSettle();
          expect(openWindow, findsOneWidget, reason: 'after moving to $target');
        }
        await tester.pump(const Duration(seconds: 3));
        expect(openWindow, findsOneWidget);
      });

      testWidgets('can be used after the pointer has been over the other rows', (tester) async {
        final (s, controls) = await _pumpMac(tester);
        await openDisplayMenu(tester);
        final pointer = await rightClick(tester, 2);
        await pointer.moveTo(tester.getCenter(find.byKey(const ValueKey('display-item-1'))));
        await tester.pumpAndSettle();
        await pointer.moveTo(tester.getCenter(openWindow));
        await tester.pumpAndSettle();
        await pointer.down(tester.getCenter(openWindow));
        await pointer.up();
        await tester.pumpAndSettle();
        expect(s.subscribedDisplayIds, [1, 2]);
        expect(controls.displayWindows.single.$2, 2);
        // It and the display menu are gone.
        expect(openWindow, findsNothing);
        expect(find.byKey(const ValueKey('display-item-2')), findsNothing);
      });

      testWidgets('closes on a click outside it, and leaves the display menu as it was', (
        tester,
      ) async {
        final (s, controls) = await _pumpMac(tester);
        await openDisplayMenu(tester);
        final pointer = await rightClick(tester, 2);
        expect(openWindow, findsOneWidget);
        await pointer.moveTo(const Offset(80, 520));
        await pointer.down(const Offset(80, 520));
        await pointer.up();
        await tester.pumpAndSettle();
        expect(openWindow, findsNothing);
        // Nothing was chosen.
        expect(controls.displayWindows, isEmpty);
        expect(s.subscribedDisplayIds, [1]);
        expect(find.byKey(const ValueKey('display-item-2')), findsOneWidget);
      });

      testWidgets('closes on Esc', (tester) async {
        final (_, controls) = await _pumpMac(tester);
        await openDisplayMenu(tester);
        await rightClick(tester, 2);
        expect(openWindow, findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(openWindow, findsNothing);
        expect(controls.displayWindows, isEmpty);
      });

      testWidgets('keeps the toolbar out while it is open, and lets it go after', (tester) async {
        final (s, _) = await _pumpMac(tester);
        SessionViewState.of(s).toolbarPinned = false;
        // The first seconds show the toolbar whatever happens; wait them out,
        // then bring it out by resting on its handle.
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
        final rest = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await rest.addPointer(location: const Offset(500, 7));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
        await openDisplayMenu(tester);
        await rest.removePointer();
        final pointer = await rightClick(tester, 2);
        double opacity() => tester
            .widget<AnimatedOpacity>(
              find
                  .ancestor(of: find.byType(SessionToolbar), matching: find.byType(AnimatedOpacity))
                  .first,
            )
            .opacity;

        // The pointer goes off to the picture, away from the toolbar ...
        await pointer.moveTo(tester.getCenter(openWindow));
        await tester.pump(const Duration(seconds: 5));
        expect(opacity(), 1);
        expect(openWindow, findsOneWidget);

        // ... and when the menu is done with, the toolbar goes as it always does.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        // Still there: it is the display menu that is open now, and the second
        // Esc is for that menu, not for the other computer.
        expect(opacity(), 1);
        expect(find.byKey(const ValueKey('display-item-2')), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('display-item-2')), findsNothing);
        await pointer.moveTo(const Offset(80, 520));
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        expect(opacity(), 0);
      });

      for (final size in const [Size(1000, 600), Size(480, 360), Size(1280, 300)]) {
        testWidgets('stays inside a window of $size', (tester) async {
          final (s, _) = await _pumpMac(tester, size: size);
          await s.addVirtualDisplay(width: 1280, height: 720);
          SessionViewState.of(s).toolbarPosition = 1;
          await tester.pump();
          await openDisplayMenu(tester);
          // The last row, and the button next to it.
          final id = s.currentDisplays.last.id;
          await rightClick(tester, id);
          final menus = find.byKey(ValueKey('display-remove-virtual-$id'));
          expect(menus, findsOneWidget);
          final rect = tester.getRect(menus);
          final window = Offset.zero & size;
          expect(window.deflate(8).contains(rect.topLeft), isTrue, reason: '$rect');
          expect(window.deflate(8).contains(rect.bottomRight), isTrue, reason: '$rect');
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          // From the button next to the row too, where the display menu has
          // the button inside the window.
          if (window.contains(tester.getCenter(find.byKey(ValueKey('display-more-$id'))))) {
            await openMoreOf(tester, id);
            final fromButton = tester.getRect(find.byKey(ValueKey('display-remove-virtual-$id')));
            expect(window.deflate(8).contains(fromButton.topLeft), isTrue, reason: '$fromButton');
            expect(
              window.deflate(8).contains(fromButton.bottomRight),
              isTrue,
              reason: '$fromButton',
            );
          }
        });
      }
    });

    testWidgets('closing the window lets go of its display', (tester) async {
      final (s, controls) = await _pumpMac(tester);
      await openDisplayMenu(tester);
      await openMoreOf(tester, 2);
      await tester.tap(find.text('Open in new window'));
      await tester.pumpAndSettle();
      expect(s.subscribedDisplayIds, [1, 2]);
      await controls.displayWindowClosers.single();
      await settle(tester);
      expect(s.subscribedDisplayIds, [1]);
      expect(SessionDisplayViews.of(s)!.windowDisplays, isEmpty);
    });

    test('at most four displays at once, then it says so', () async {
      final s = _FakeDisplays(5);
      final controls = FakeWindowControls();
      final views = SessionDisplayViews.of(s)!..attachMain();
      for (final id in [2, 3, 4]) {
        expect(await views.openWindow(id, controls: controls, title: 'w$id'), isTrue);
      }
      expect(views.windowDisplays, {2, 3, 4});
      await expectLater(
        views.openWindow(5, controls: controls, title: 'w5'),
        throwsA(isA<DisplayLimitReached>()),
      );
      expect(views.windowDisplays, {2, 3, 4});
      expect(s.subscribed, [1, 2, 3, 4]);
      expect(controls.displayWindows.map((w) => w.$2), [2, 3, 4]);
    });

    test('a session that was set back to one display gets the wanted ones again', () async {
      final s = _FakeDisplays(3);
      final views = SessionDisplayViews.of(s)!..attachMain();
      final controls = FakeWindowControls();
      await views.openWindow(2, controls: controls, title: 'w2');
      expect(s.subscribed, [1, 2]);
      // The connection came back: the host starts again with its main display.
      s.subscribed = [1];
      s.announce([1]);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(s.subscribed, [1, 2]);
    });

    test('a switch to another display from outside is followed, not undone', () async {
      final s = _FakeDisplays(3);
      final views = SessionDisplayViews.of(s)!..attachMain();
      final controls = FakeWindowControls();
      await views.openWindow(2, controls: controls, title: 'w2');
      s.subscribed = [3];
      s.announce([3]);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      // The tab is on display 3 now, and the window's display is still there.
      expect(s.subscribed, [3, 2]);
    });

    for (final kind in [RemoteDisplayKind.appView, RemoteDisplayKind.appViewWindow]) {
      test('desktop selection keeps $kind while its inventory is pending', () async {
        final s = _MatchedDisplays();
        s.subscribed = [3];
        await s.selectDisplay(3);
        final views = SessionDisplayViews.of(s)!..attachMain();
        await Future<void>.delayed(Duration.zero);

        s.subscribed = [3, 21];
        s.announce(s.subscribed);
        await Future<void>.delayed(Duration.zero);
        expect(s.subscriptions, isEmpty);
        await views.selectMain(2);
        expect(s.subscriptions, isEmpty);
        s.emitDisplays([
          ...s.currentDisplays,
          RemoteDisplay(id: 21, name: 'Application', width: 800, height: 600, kind: kind),
        ]);
        await Future<void>.delayed(Duration.zero);
        expect(s.subscriptions, [
          [2, 21],
        ]);
        expect(s.subscribed, [2, 21]);
      });
    }

    test('tiling shows the first four, and fits when the windows are among them', () async {
      final s = _FakeDisplays(5);
      final views = SessionDisplayViews.of(s)!..attachMain();
      final controls = FakeWindowControls();
      for (final id in [2, 3, 4]) {
        await views.openWindow(id, controls: controls, title: 'w$id');
      }
      await views.setTiled(true);
      expect(views.tiled, isTrue);
      expect(s.subscribed, [1, 2, 3, 4]);
    });

    test('tiling is refused when the windows would take it over the limit', () async {
      final s = _FakeDisplays(5);
      final views = SessionDisplayViews.of(s)!..attachMain();
      final controls = FakeWindowControls();
      await views.openWindow(5, controls: controls, title: 'w5');
      await expectLater(views.setTiled(true), throwsA(isA<DisplayLimitReached>()));
      expect(views.tiled, isFalse);
      expect(s.subscribed, [1, 5]);
    });

    testWidgets('an older host has no windows and no tiling: the menu only switches', (
      tester,
    ) async {
      final (s, _) = await _pumpMac(
        tester,
        session: _MacSession(options: const MockOptions.test(multiDisplay: false)),
      );
      await openDisplayMenu(tester);
      expect(find.text('All displays (tiled)'), findsNothing);
      expect(moreButtons, findsNothing);
      expect(find.text('Open in new window'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('display-item-2')));
      await tester.pumpAndSettle();
      expect(s.activeDisplayId, 2);
      expect(s.subscribedDisplayIds, [2]);
    });

    testWidgets('a session without the display interface keeps the old menu', (tester) async {
      final s = FakeRemoteSession(
        displays: const [
          RemoteDisplay(id: 1, name: 'Display 1', width: 1920, height: 1080, primary: true),
          RemoteDisplay(id: 2, name: 'Display 2', width: 1440, height: 900),
        ],
      );
      await giveFrame(tester, s);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      await openDisplayMenu(tester);
      expect(find.text('All displays (tiled)'), findsNothing);
      expect(moreButtons, findsNothing);
      await tester.tap(find.text('Display 2'));
      await tester.pumpAndSettle();
      expect(s.log, contains('select 2'));
    });
  });

  group('adding a virtual display', () {
    testWidgets('offers this screen\'s resolution first and the usual ones', (tester) async {
      tester.view.physicalSize = const Size(3024, 1964);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final s = _MacSession();
      addTearDown(s.close);
      await pumpSession(
        tester,
        SessionPage(session: s),
        controls: FakeWindowControls(),
        size: const Size(3024, 1964),
      );
      tester.view.devicePixelRatio = 2;
      await tester.pump();
      await openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-add-virtual')));
      await tester.pumpAndSettle();
      expect(find.textContaining('This screen\'s resolution'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('display-add-virtual-1920x1080')),
          matching: find.text('1920×1080'),
        ),
        findsOneWidget,
      );
      expect(find.text('2560×1440'), findsOneWidget);
    });

    testWidgets('success only adds it to the list: nothing opens and the tab stays', (
      tester,
    ) async {
      final (s, controls) = await _pumpMac(tester);
      await openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-add-virtual')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('display-add-virtual-1920x1080')));
      await tester.pumpAndSettle();
      final added = s.currentDisplays.last;
      expect(added.isVirtual, isTrue);
      expect((added.width, added.height), (1920, 1080));
      // No window, no switch: the subscription is what it was.
      expect(controls.displayWindows, isEmpty);
      expect(s.activeDisplayId, 1);
      expect(s.subscribedDisplayIds, [1]);
      expect(SessionDisplayViews.of(s)!.windowDisplays, isEmpty);
      // It says so, and says where to find it.
      expect(
        find.text('Virtual display added. Pick it in the display menu to see it.'),
        findsOneWidget,
      );
      // The new one is in the list, and the host takes one per session: the
      // entry is gone until it is removed.
      await openDisplayMenu(tester);
      expect(find.byKey(ValueKey('display-item-${added.id}')), findsOneWidget);
      expect(find.byKey(const ValueKey('display-add-virtual')), findsNothing);
      // Choosing it from the list shows it.
      await tester.tap(find.byKey(ValueKey('display-item-${added.id}')));
      await tester.pumpAndSettle();
      expect(s.activeDisplayId, added.id);
    });

    testWidgets('a window of its own and the tiled view are for the viewer to choose', (
      tester,
    ) async {
      final (s, controls) = await _pumpMac(tester);
      await s.addVirtualDisplay(width: 1280, height: 720);
      await settle(tester);
      final added = s.currentDisplays.last;
      await openDisplayMenu(tester);
      await openMoreOf(tester, added.id);
      await tester.tap(find.text('Open in new window'));
      await tester.pumpAndSettle();
      final (_, display, title) = controls.displayWindows.single;
      expect(display, added.id);
      // The window is titled with the name the list gives it.
      expect(title, 'Office Mac · Virtual display 1');
      expect(s.subscribedDisplayIds, [1, added.id]);
    });

    testWidgets('with the host setting off it says where to switch it on', (tester) async {
      final session = _MacSession()
        ..addError = const KdError('virtual_display_disabled', 'disabled');
      final (_, controls) = await _pumpMac(tester, session: session);
      await openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-add-virtual')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('display-add-virtual-1920x1080')));
      await tester.pumpAndSettle();
      expect(find.text('Could not add a virtual display'), findsOneWidget);
      expect(find.textContaining('Settings › Host security'), findsOneWidget);
      expect(
        find.textContaining('Allow controllers to use virtual displays (experimental)'),
        findsOneWidget,
      );
      expect(controls.displayWindows, isEmpty);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('Could not add a virtual display'), findsNothing);
    });

    testWidgets('in Chinese the same failure names the setting in Chinese', (tester) async {
      final session = _MacSession()
        ..addError = const KdError('virtual_display_disabled', 'disabled');
      await _pumpMac(tester, session: session, locale: const Locale('zh'));
      await openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-add-virtual')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('display-add-virtual-1920x1080')));
      await tester.pumpAndSettle();
      expect(find.textContaining('设置 › 被控端安全'), findsOneWidget);
      expect(find.textContaining('允许控制端使用虚拟显示器（实验性）'), findsOneWidget);
    });

    for (final (code, text) in const [
      ('virtual_display_unsupported', 'macOS 14 or later'),
      ('virtual_display_permission_denied', 'not allowed to control'),
      ('virtual_display_session_limit', 'already has a virtual display'),
      ('virtual_display_host_limit', 'allows (2)'),
      ('virtual_display_invalid_size', 'out of range'),
      ('virtual_display_creation_failed', 'could not create the virtual display'),
      ('something_else', 'could not be added or removed'),
    ]) {
      testWidgets('$code is explained', (tester) async {
        final session = _MacSession()..addError = KdError(code, 'x');
        await _pumpMac(tester, session: session);
        await openDisplayMenu(tester);
        await tester.tap(find.byKey(const ValueKey('display-add-virtual')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('display-add-virtual-1920x1080')));
        await tester.pumpAndSettle();
        expect(find.textContaining(text), findsOneWidget);
      });
    }

    testWidgets('the entry is not there when the host would not create one', (tester) async {
      await _pumpMac(
        tester,
        session: _MacSession(options: const MockOptions.test()),
      );
      await openDisplayMenu(tester);
      expect(find.byKey(const ValueKey('display-add-virtual')), findsNothing);
    });

    testWidgets('removing the virtual display takes it and its window away', (tester) async {
      final (s, controls) = await _pumpMac(tester);
      await openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-add-virtual')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('display-add-virtual-1920x1080')));
      await tester.pumpAndSettle();
      final id = s.currentDisplays.last.id;
      await openDisplayMenu(tester);
      await openMoreOf(tester, id);
      await tester.tap(find.text('Open in new window'));
      await tester.pumpAndSettle();
      expect(controls.displayWindows, hasLength(1));
      await openDisplayMenu(tester);
      await openMoreOf(tester, id);
      await tester.tap(find.text('Remove virtual display'));
      await tester.pumpAndSettle();
      expect(s.currentDisplays.any((d) => d.isVirtual), isFalse);
      expect(controls.closedTabs, [Workspace.displayTabId(s, id)]);
      expect(s.subscribedDisplayIds, [1]);
      // It can be added again.
      await openDisplayMenu(tester);
      expect(find.byKey(const ValueKey('display-add-virtual')), findsOneWidget);
    });

    testWidgets('a display that is not this connection\'s says so instead of failing silently', (
      tester,
    ) async {
      final session = _MacSession();
      await session.addVirtualDisplay(width: 640, height: 480);
      session.removeError = const KdError('virtual_display_not_found', 'x');
      await _pumpMac(tester, session: session);
      final id = session.currentDisplays.last.id;
      await openDisplayMenu(tester);
      await openMoreOf(tester, id);
      await tester.tap(find.text('Remove virtual display'));
      await tester.pumpAndSettle();
      expect(find.textContaining('not added by this connection'), findsOneWidget);
    });
  });

  group('the tiled view', () {
    Future<_MacSession> tile(WidgetTester tester) async {
      final (s, _) = await _pumpMac(tester);
      await openDisplayMenu(tester);
      await tester.tap(find.text('All displays (tiled)'));
      await tester.pumpAndSettle();
      return s;
    }

    testWidgets('subscribes every display and lays them out as the host has them', (
      tester,
    ) async {
      final s = await tile(tester);
      expect(s.subscribedDisplayIds, [1, 2]);
      expect(SessionDisplayViews.of(s)!.tiled, isTrue);
      final first = tester.getRect(find.byKey(const ValueKey('tile-1')));
      final second = tester.getRect(find.byKey(const ValueKey('tile-2')));
      // Side by side, in the proportions of 1920×1080 and 1440×900, with a seam.
      expect(first.right, lessThan(second.left));
      expect(second.left - first.right, closeTo(2, 0.01));
      expect(first.height / first.width, closeTo(1080 / 1920, 0.002));
      expect(second.height / second.width, closeTo(900 / 1440, 0.002));
      expect(first.width / second.width, closeTo(1920 / 1440, 0.002));
      expect(first.top, closeTo(second.top, 0.5));
      expect(find.byType(DisplayPicture), findsNWidgets(2));
    });

    testWidgets('the pointer goes to the display it is over', (tester) async {
      final s = await tile(tester);
      final first = tester.getRect(find.byKey(const ValueKey('tile-1')));
      final second = tester.getRect(find.byKey(const ValueKey('tile-2')));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: first.center);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(first.center);
      await settle(tester);
      expect(s.moves.last.$1, 1);
      expect(s.moves.last.$2, closeTo(960, 6));
      expect(s.moves.last.$3, closeTo(540, 6));

      // The middle of the second display, in its own pixels.
      await mouse.moveTo(second.center);
      await settle(tester);
      final (display, x, y) = s.moves.last;
      expect(display, 2);
      expect(x, closeTo(720, 6));
      expect(y, closeTo(450, 6));
      // A quarter of the way in.
      await mouse.moveTo(Offset(second.left + second.width / 4, second.top + second.height / 4));
      await settle(tester);
      expect(s.moves.last.$1, 2);
      expect(s.moves.last.$2, closeTo(360, 6));
      expect(s.moves.last.$3, closeTo(225, 6));
    });

    testWidgets('clicks follow the pointer, and a click in the gap goes to the nearest display', (
      tester,
    ) async {
      final s = await tile(tester);
      final second = tester.getRect(find.byKey(const ValueKey('tile-2')));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: second.center);
      addTearDown(mouse.removePointer);
      await mouse.down(second.center);
      await settle(tester);
      await mouse.up();
      await settle(tester);
      expect(s.moves.last.$1, 2);
      expect(s.debugInputLog.where((e) => e.contains('left')), isNotEmpty);
    });

    testWidgets('an error on one display shows on its place and leaves the other alone', (
      tester,
    ) async {
      final s = await tile(tester);
      s.failures.add(const DisplayStreamFailure(2, 'capture_failed'));
      await settle(tester);
      final first = find.byKey(const ValueKey('tile-1'));
      final second = find.byKey(const ValueKey('tile-2'));
      expect(
        find.descendant(
          of: second,
          matching: find.text('The other computer cannot capture this display'),
        ),
        findsOneWidget,
      );
      expect(find.descendant(of: first, matching: find.byType(DisplayMessage)), findsNothing);
      // The pointer still reaches the display that works.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      final where = tester.getRect(first).center;
      await mouse.addPointer(location: where);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(where + const Offset(10, 10));
      await settle(tester);
      expect(s.moves.last.$1, 1);
    });

    testWidgets('the error on one display goes when that display\'s picture comes back', (
      tester,
    ) async {
      final s = await tile(tester);
      s.failures
        ..add(const DisplayStreamFailure(1, 'decode_failed'))
        ..add(const DisplayStreamFailure(2, 'decode_failed'));
      await settle(tester);
      final first = find.byKey(const ValueKey('tile-1'));
      final second = find.byKey(const ValueKey('tile-2'));
      expect(find.descendant(of: first, matching: find.byType(DisplayMessage)), findsOneWidget);
      expect(find.descendant(of: second, matching: find.byType(DisplayMessage)), findsOneWidget);
      s.simulateDisplayRecovery(2);
      await settle(tester);
      expect(find.descendant(of: second, matching: find.byType(DisplayMessage)), findsNothing);
      expect(find.descendant(of: first, matching: find.byType(DisplayMessage)), findsOneWidget);
    });

    testWidgets('leaving the tiled view goes back to one display', (tester) async {
      final s = await tile(tester);
      await openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-item-2')));
      await tester.pumpAndSettle();
      expect(SessionDisplayViews.of(s)!.tiled, isFalse);
      expect(s.subscribedDisplayIds, [2]);
      expect(find.byKey(const ValueKey('tile-1')), findsNothing);
    });
  });

  group('a window for one display', () {
    testWidgets('keeps the desktop texture until the replacement presents a frame', (tester) async {
      final session = _PresentingDisplay();
      addTearDown(session.close);
      await pumpSession(
        tester,
        DisplayPicture(session: session, displayId: 1, fallbackTextureId: 7),
      );
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 7);
      session.present();
      await tester.pump();
      await tester.pump();
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 9);
    });

    Future<(_MacSession, FakeWindowControls)> window(WidgetTester tester, {int id = 2}) async {
      final s = _MacSession();
      await s.subscribeDisplays([1, id]);
      return _pumpMac(
        tester,
        session: s,
        page: (s) => SessionPage(session: s, displayId: id),
      );
    }

    testWidgets('shows only its display, and the pointer goes to it', (tester) async {
      final (s, _) = await window(tester);
      expect(find.byType(DisplayPicture), findsOneWidget);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(500, 300));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(const Offset(520, 310));
      await settle(tester);
      final (display, x, y) = s.moves.last;
      expect(display, 2);
      // 1440 wide shown 960 wide (600 high, 900 at 2/3): 520 over 0.6667 from the left edge.
      expect(x, closeTo((520 - 20) / (600 / 900), 3));
      expect(y, closeTo(310 / (600 / 900), 3));
    });

    testWidgets('its toolbar tucks away to the handle and comes out when the pointer rests on it', (
      tester,
    ) async {
      final s = _MacSession();
      await s.subscribeDisplays([1, 2]);
      addTearDown(s.close);
      await pumpSession(
        tester,
        SessionPage(session: s, displayId: 2),
        controls: FakeWindowControls(),
      );
      // After the first seconds only the handle is left, and the toolbar has the
      // grip to move it along the edge.
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      final fade = find
          .ancestor(of: find.byType(SessionToolbar), matching: find.byType(AnimatedOpacity))
          .first;
      expect(tester.widget<AnimatedOpacity>(fade).opacity, 0);
      expect(find.byKey(const ValueKey('session-toolbar-handle')), findsOneWidget);
      expect(find.byKey(const ValueKey('session-toolbar-grip')), findsOneWidget);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(10, 300));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(
        tester.getCenter(find.byKey(const ValueKey('session-toolbar-reveal-zone'))),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(tester.widget<AnimatedOpacity>(fade).opacity, 1);
      // Hiding the toolbar from its menu is for the session, and takes the handle away.
      SessionViewState.of(s).toolbarHidden = true;
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('session-toolbar-handle')), findsNothing);
    });

    testWidgets('has no display menu, panels or session features on its toolbar', (
      tester,
    ) async {
      await window(tester);
      expect(find.byType(SessionToolbar), findsOneWidget);
      expect(find.byIcon(Icons.desktop_windows_outlined), findsNothing);
      expect(find.byIcon(Icons.folder_open_rounded), findsNothing);
      expect(find.byIcon(Icons.chat_bubble_outline_rounded), findsNothing);
      // What belongs to the picture stays.
      expect(find.byIcon(Icons.fit_screen_outlined), findsOneWidget);
      expect(find.byIcon(Icons.speed_rounded), findsOneWidget);
      expect(find.byIcon(Icons.fullscreen_rounded), findsOneWidget);
      expect(find.byIcon(Icons.power_settings_new_rounded), findsOneWidget);
    });

    testWidgets('says so when its display is gone, and offers to close the window', (
      tester,
    ) async {
      final s = _MacSession();
      await s.addVirtualDisplay(width: 640, height: 480);
      final id = s.currentDisplays.last.id;
      await s.subscribeDisplays([1, id]);
      final tab = TabState(id: 'display-tab', kind: TabKind.display, session: s, displayId: id);
      final controls = FakeWindowControls();
      addTearDown(s.close);
      await pumpSession(
        tester,
        SessionPage(session: s, displayId: id),
        controls: controls,
        tab: tab,
      );
      expect(find.byKey(const ValueKey('session-display-gone')), findsNothing);
      await s.removeVirtualDisplay(id);
      await settle(tester);
      expect(find.byKey(const ValueKey('session-display-gone')), findsOneWidget);
      expect(find.text('This display is no longer on the other computer.'), findsOneWidget);
      await tester.tap(find.text('Close window'));
      await tester.pump();
      expect(controls.closedTabs, ['display-tab']);
    });

    testWidgets('an error on its display stands where the picture would be', (tester) async {
      final (s, _) = await window(tester);
      s.failures.add(const DisplayStreamFailure(2, 'unavailable'));
      await settle(tester);
      expect(find.text('This display is not available right now'), findsOneWidget);
    });

    testWidgets('an error on its display goes when the picture comes back', (tester) async {
      final (s, _) = await window(tester);
      s.failures.add(const DisplayStreamFailure(2, 'decode_failed'));
      await settle(tester);
      expect(find.byType(DisplayMessage), findsOneWidget);
      s.simulateDisplayRecovery(2);
      await settle(tester);
      expect(find.byType(DisplayMessage), findsNothing);
    });

    testWidgets('an error on another display does not show here', (tester) async {
      final (s, _) = await window(tester);
      s.failures.add(const DisplayStreamFailure(1, 'capture_failed'));
      await settle(tester);
      expect(find.byType(DisplayMessage), findsNothing);
    });
  });

  group('a display that failed and recovered', () {
    const failureText = 'The picture of this display cannot be decoded here';

    MockRemoteSession mockMac() {
      final s = MockRemoteSession(
        options: const MockOptions.test(),
        sessionId: 'mac-2',
        peerId: 'office-mac',
        peerName: 'Office Mac',
        peerPlatform: DevicePlatform.macos,
      );
      addTearDown(s.close);
      return s;
    }

    testWidgets('its failure layer shows the error, and takes it away when the display recovers', (
      tester,
    ) async {
      final s = mockMac();
      await pumpSession(tester, DisplayFailureLayer(session: s, displayId: 1));
      expect(find.byType(DisplayMessage), findsNothing);

      s.simulateDisplayFailure(1, 'decode_failed');
      await settle(tester);
      expect(find.text(failureText), findsOneWidget);

      s.simulateDisplayRecovery(1);
      await settle(tester);
      expect(find.byType(DisplayMessage), findsNothing);

      // The layer is still listening: the next failure shows again.
      s.simulateDisplayFailure(1, 'decode_failed');
      await settle(tester);
      expect(find.text(failureText), findsOneWidget);
    });

    testWidgets('the recovery of another display leaves the error where it is', (tester) async {
      final s = mockMac();
      await pumpSession(tester, DisplayFailureLayer(session: s, displayId: 1));
      s.simulateDisplayFailure(1, 'decode_failed');
      await settle(tester);

      s.simulateDisplayRecovery(2);
      await settle(tester);
      expect(find.text(failureText), findsOneWidget);

      s.simulateDisplayRecovery(1);
      await settle(tester);
      expect(find.byType(DisplayMessage), findsNothing);
    });

    testWidgets('on the session\'s own picture the error goes when the picture comes back', (
      tester,
    ) async {
      final s = mockMac();
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      expect(find.byType(DisplayPicture), findsNothing);

      s.simulateDisplayFailure(1, 'decode_failed');
      await settle(tester);
      expect(find.byKey(const ValueKey('display-failure-1')), findsOneWidget);
      expect(find.text(failureText), findsOneWidget);

      s.simulateDisplayRecovery(2);
      await settle(tester);
      expect(find.text(failureText), findsOneWidget);

      s.simulateDisplayRecovery(1);
      await settle(tester);
      expect(find.byKey(const ValueKey('display-failure-1')), findsNothing);
      expect(find.text(failureText), findsNothing);
    });
  });

  group('the sessions\'s own tab', () {
    testWidgets('does not move the other windows\' displays when it is rebuilt', (tester) async {
      final (s, controls) = await _pumpMac(tester);
      await openDisplayMenu(tester);
      await openMoreOf(tester, 2);
      await tester.tap(find.text('Open in new window'));
      await tester.pumpAndSettle();
      final before = s.subscriptions.length;
      // The tab moves to another window: the page is built again.
      await pumpSession(
        tester,
        SessionPage(key: UniqueKey(), session: s),
        controls: controls,
      );
      await tester.pumpAndSettle();
      expect(s.subscribedDisplayIds, [1, 2]);
      expect(s.subscriptions.length, before);
    });
  });
}
