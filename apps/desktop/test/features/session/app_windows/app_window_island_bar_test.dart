// The island as a thin bar: what it tells by its shape, where it can be pressed, and that a
// press does the same as on the capsule. And what both styles say of the connection.
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RendererBinding;
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_island.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_island_bar.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_presence.dart';

import '../_harness.dart';

const _island = ValueKey('app-window-island');
const _bar = ValueKey('app-island-bar');
const _close = ValueKey('app-island-close');
const _size = Size(800, 500);

Future<void> _pump(
  WidgetTester tester, {
  AppIslandStyle style = AppIslandStyle.bar,
  AppWindowPresence presence = AppWindowPresence.foreground,
  AppIslandLink link = AppIslandLink.good,
  AppIslandPicture picture = AppIslandPicture.ready,
  AppIslandDock dock = AppIslandDock.center,
  bool sizing = false,
  bool paused = false,
  bool maximized = false,
  bool fullscreen = false,
  bool hoverExpand = true,
  bool still = false,
  Size size = _size,
  Locale locale = const Locale('en'),
  List<String>? log,
  ValueChanged<AppIslandStyle>? onStyleChanged,
}) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  void Function() note(String what) =>
      () => log?.add(what);
  await tester.pumpWidget(
    SessionHarness(
      locale: locale,
      child: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: still),
          child: AppWindowIsland(
            style: style,
            presence: presence,
            link: link,
            picture: picture,
            dock: dock,
            sizing: sizing,
            paused: paused,
            maximized: maximized,
            fullscreen: fullscreen,
            hoverExpand: hoverExpand,
            appName: 'Notes',
            onDragStart: note('drag'),
            onMinimize: note('minimize'),
            onToggleMaximize: note('maximize'),
            onClose: note('close'),
            onStyleChanged: onStyleChanged,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<TestGesture> _mouse(WidgetTester tester, [Offset at = const Offset(5, 400)]) async {
  final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await gesture.addPointer(location: at);
  addTearDown(gesture.removePointer);
  await tester.pump();
  return gesture;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

bool _out(WidgetTester tester) => find.byKey(_close).evaluate().isNotEmpty;

Rect _reach(WidgetTester tester) => tester.getRect(find.byKey(_island));

AppIslandBar _shown(WidgetTester tester) => tester.widget<AppIslandBar>(find.byKey(_bar));

/// The status, as assistive technology reads it from the island.
String _spoken(WidgetTester tester) => tester.getSemantics(find.byKey(_island)).label;

void main() {
  group('the bar tells the status without words', () {
    testWidgets('each state has a shape of its own, and a colour, and is said', (tester) async {
      final semantics = tester.ensureSemantics();
      final seen = <(AppIslandBarShape, Color)>[];
      Future<void> expectState(
        AppIslandBarShape shape,
        String label, {
        AppWindowPresence presence = AppWindowPresence.foreground,
        AppIslandLink link = AppIslandLink.good,
        AppIslandPicture picture = AppIslandPicture.ready,
        bool paused = false,
        bool sizing = false,
      }) async {
        await _pump(
          tester,
          presence: presence,
          link: link,
          picture: picture,
          paused: paused,
          sizing: sizing,
        );
        expect(_shown(tester).shape, shape, reason: label);
        expect(_spoken(tester), contains(label));
        expect(find.text(label), findsNothing);
        seen.add((shape, _shown(tester).color));
      }

      await expectState(AppIslandBarShape.full, '60 fps · Sharp');
      await expectState(
        AppIslandBarShape.short,
        '15 fps · Background',
        presence: AppWindowPresence.background,
      );
      await expectState(
        AppIslandBarShape.brief,
        '1 fps · Hidden',
        presence: AppWindowPresence.hidden,
      );
      await expectState(AppIslandBarShape.paused, 'Paused', paused: true);
      await expectState(AppIslandBarShape.weak, 'Poor connection', link: AppIslandLink.poor);
      await expectState(
        AppIslandBarShape.hollow,
        'No picture',
        picture: AppIslandPicture.failed,
      );
      await expectState(AppIslandBarShape.broken, 'Disconnected', link: AppIslandLink.lost);
      await expectState(
        AppIslandBarShape.busy,
        'Reconnecting…',
        link: AppIslandLink.reconnecting,
      );
      expect({for (final (shape, _) in seen) shape}, hasLength(AppIslandBarShape.values.length));
      await expectState(
        AppIslandBarShape.busy,
        'Waiting for picture',
        picture: AppIslandPicture.waiting,
      );
      await expectState(AppIslandBarShape.busy, 'Resizing…', sizing: true);
      expect({for (final (_, color) in seen) color}, hasLength(6));
      semantics.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('it breathes while something is under way, and not where motion is reduced', (
      tester,
    ) async {
      double light() => tester
          .widget<FadeTransition>(
            find.descendant(of: find.byKey(_bar), matching: find.byType(FadeTransition)).first,
          )
          .opacity
          .value;
      await _pump(tester);
      expect(tester.hasRunningAnimations, isFalse, reason: 'a window that is well stands still');
      await _pump(tester, sizing: true);
      await tester.pump(kAppIslandBreath ~/ 2);
      expect(light(), lessThan(0.5));
      await tester.pump(kAppIslandBreath ~/ 2);
      expect(light(), greaterThan(0.9));

      await _pump(tester, sizing: true, still: true);
      await _settle(tester);
      expect(tester.hasRunningAnimations, isFalse);
      expect(light(), 1);
      await _pump(tester);
      expect(light(), 1);
    });

    testWidgets('it is a little larger with the pointer near', (tester) async {
      await _pump(tester, hoverExpand: false);
      final rest = tester.getSize(find.byKey(_bar));
      final mouse = await _mouse(tester);
      await mouse.moveTo(_reach(tester).bottomCenter - const Offset(0, 2));
      await _settle(tester);
      final near = tester.getSize(find.byKey(_bar));
      expect(near.width, greaterThan(rest.width));
      expect(near.height, greaterThan(rest.height));
      await mouse.moveTo(const Offset(5, 400));
      await _settle(tester);
      expect(tester.getSize(find.byKey(_bar)), rest);
    });
  });

  group('what the connection is, in words', () {
    for (final (locale, poor, reconnecting, lost) in [
      (const Locale('en'), 'Poor connection', 'Reconnecting…', 'Disconnected'),
      (const Locale('zh'), '线路较差', '正在重连…', '已断开'),
    ]) {
      testWidgets('the capsule says it too, $locale', (tester) async {
        Future<void> says(
          String text,
          AppIslandLink link, {
          AppWindowPresence presence = AppWindowPresence.foreground,
          bool paused = false,
        }) async {
          await _pump(
            tester,
            style: AppIslandStyle.capsule,
            link: link,
            presence: presence,
            paused: paused,
            locale: locale,
          );
          expect(find.text(text), findsOneWidget);
        }

        await says(poor, AppIslandLink.poor);
        await says(reconnecting, AppIslandLink.reconnecting);
        // Without a connection nothing else that is known of the window counts.
        await says(reconnecting, AppIslandLink.reconnecting, paused: true);
        await says(lost, AppIslandLink.lost, presence: AppWindowPresence.background);
        // A window in the background is sent few pictures whatever the connection is.
        await _pump(
          tester,
          style: AppIslandStyle.capsule,
          link: AppIslandLink.poor,
          presence: AppWindowPresence.background,
          locale: locale,
        );
        expect(find.text(poor), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  });

  group('what can be pressed', () {
    testWidgets('is more than what is seen, and below the edge the window is resized by', (
      tester,
    ) async {
      for (final dock in AppIslandDock.values) {
        await _pump(tester, dock: dock);
        final reach = _reach(tester);
        final seen = tester.getRect(find.byKey(_bar));
        expect(reach.top, 8);
        expect(reach.size, kAppIslandBarReach);
        expect(reach.contains(seen.topLeft) && reach.contains(seen.bottomRight), isTrue);
        expect(seen.height, lessThan(6));
      }
    });

    testWidgets('goes up to the top of the screen in a window that has no such edge', (
      tester,
    ) async {
      for (final (maximized, fullscreen) in [(true, false), (false, true)]) {
        final log = <String>[];
        await _pump(tester, maximized: maximized, fullscreen: fullscreen, log: log);
        final seen = tester.getRect(find.byKey(_bar));
        expect(_reach(tester).top, 0);
        final top = Offset(_size.width / 2, 0);
        final mouse = await tester.startGesture(top, kind: PointerDeviceKind.mouse);
        await mouse.moveBy(const Offset(0, 6));
        await mouse.up();
        expect(log, ['drag']);
        // It is in the same place, and stays under a pointer that rests at the very top.
        await _pump(tester);
        expect(tester.getRect(find.byKey(_bar)).top, seen.top);
        await _pump(tester, maximized: maximized, fullscreen: fullscreen);
        await tester.tapAt(top);
        await _settle(tester);
        expect(_out(tester), isTrue);
        expect(_reach(tester).contains(top), isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
      }
    });

    testWidgets('keeps inside a narrow window', (tester) async {
      for (final dock in AppIslandDock.values) {
        await _pump(tester, dock: dock, size: const Size(110, 200));
        expect(tester.takeException(), isNull);
        expect(_reach(tester).left, greaterThanOrEqualTo(0));
        expect(_reach(tester).right, lessThanOrEqualTo(110));
      }
    });
  });

  group('a press on the bar does what it does on the capsule', () {
    testWidgets('a drag moves the window and does not bring it out', (tester) async {
      final log = <String>[];
      await _pump(tester, log: log);
      // Beside what is seen of it.
      final at = _reach(tester).bottomRight - const Offset(3, 3);
      expect(tester.getRect(find.byKey(_bar)).contains(at), isFalse);
      final mouse = await _mouse(tester, at);
      await mouse.down(at);
      await mouse.moveBy(const Offset(5, 0));
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 100));
      expect(log, ['drag']);
      expect(_out(tester), isFalse);
    });

    testWidgets('a finger can drag it, and bring it out', (tester) async {
      final log = <String>[];
      await _pump(tester, log: log);
      final finger = await tester.startGesture(_reach(tester).center);
      await finger.moveBy(const Offset(0, kTouchSlop + 1));
      await finger.up();
      expect(log, ['drag']);
      await tester.tapAt(_reach(tester).center);
      await _settle(tester);
      expect(_out(tester), isTrue);
      await tester.pump(kAppIslandCollapseDelay);
      expect(_out(tester), isFalse);
    });

    testWidgets('a click brings it out as the capsule, a double click maximizes', (tester) async {
      final log = <String>[];
      await _pump(tester, log: log);
      final at = _reach(tester).center;
      final mouse = await _mouse(tester, at);
      await mouse.down(at);
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 60));
      expect(_out(tester), isTrue);
      expect(find.text('60 fps · Sharp'), findsOneWidget);
      expect(find.byKey(_bar), findsNothing);
      await mouse.down(at);
      await mouse.up();
      await _settle(tester);
      expect(log, ['maximize']);
      expect(_reach(tester).height, kAppIslandExpandedHeight);

      await tester.tap(find.byKey(_close));
      expect(log, ['maximize', 'close']);
    });

    testWidgets('resting on it brings it out, and leaving puts the bar back', (tester) async {
      await _pump(tester);
      final mouse = await _mouse(tester);
      await mouse.moveTo(_reach(tester).center);
      await tester.pump(kAppIslandHoverDelay);
      await _settle(tester);
      expect(_out(tester), isTrue);
      await mouse.moveTo(const Offset(5, 400));
      await tester.pump(kAppIslandCollapseDelay);
      await _settle(tester);
      expect(find.byKey(_bar), findsOneWidget);
    });
  });

  for (final style in AppIslandStyle.values) {
    testWidgets('without coming out by itself, only a click brings the ${style.name} out', (
      tester,
    ) async {
      await _pump(tester, style: style, hoverExpand: false);
      final mouse = await _mouse(tester);
      final at = _reach(tester).center;
      await mouse.moveTo(at);
      await tester.pump(const Duration(seconds: 5));
      expect(_out(tester), isFalse);
      await mouse.down(at);
      await mouse.up();
      await _settle(tester);
      expect(_out(tester), isTrue);
      await mouse.moveTo(const Offset(5, 400));
      await tester.pump();
      await tester.pump(kAppIslandCollapseDelay);
      expect(_out(tester), isFalse);
    });

    testWidgets(
      'the pointer over the ${style.name} says that it can be moved',
      (tester) async {
        MouseCursor cursor() => RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1)!;
        final windows = debugDefaultTargetPlatformOverride == TargetPlatform.windows;
        await _pump(tester, style: style, hoverExpand: false);
        final at = _reach(tester).center;
        final mouse = await _mouse(tester, at);
        expect(cursor(), windows ? SystemMouseCursors.move : SystemMouseCursors.grab);
        await mouse.down(at);
        await tester.pump();
        expect(cursor(), windows ? SystemMouseCursors.move : SystemMouseCursors.grabbing);
        await mouse.up();
        await _settle(tester);
      },
      variant: const TargetPlatformVariant({TargetPlatform.windows, TargetPlatform.macOS}),
    );
  }

  group('what it says when the pointer rests on it', () {
    Future<void> rest(WidgetTester tester) async {
      final mouse = await _mouse(tester);
      await mouse.moveTo(_reach(tester).center);
      await tester.pump(const Duration(milliseconds: 600));
      await _settle(tester);
    }

    testWidgets('the bar: the status, and what a press does', (tester) async {
      await _pump(tester, hoverExpand: false);
      await rest(tester);
      expect(
        find.text('60 fps · Sharp\nHold to move the window, click to expand'),
        findsOneWidget,
      );
    });

    testWidgets('the capsule: what a press does', (tester) async {
      await _pump(
        tester,
        style: AppIslandStyle.capsule,
        hoverExpand: false,
        locale: const Locale('zh'),
      );
      await rest(tester);
      expect(find.text('按住可移动窗口，点击展开'), findsOneWidget);
    });

    testWidgets('in full screen it does not speak of moving the window', (tester) async {
      await _pump(tester, hoverExpand: false, fullscreen: true);
      await rest(tester);
      expect(find.text('60 fps · Sharp\nClick to expand'), findsOneWidget);
    });

    testWidgets('a press that is held and moved is not talked over', (tester) async {
      await _pump(tester, hoverExpand: false);
      final mouse = await _mouse(tester);
      final at = _reach(tester).center;
      await mouse.moveTo(at);
      await tester.pump(const Duration(milliseconds: 100));
      await mouse.down(at);
      await mouse.moveBy(const Offset(8, 0));
      await tester.pump(const Duration(seconds: 2));
      expect(find.textContaining('Hold to move'), findsNothing);
      await mouse.up();
    });
  });

  testWidgets('the menu has the two styles, with the one in use ticked', (tester) async {
    final chosen = <AppIslandStyle>[];
    await _pump(tester, onStyleChanged: chosen.add);
    await tester.tapAt(_reach(tester).center);
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('app-island-more')));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('app-island-style')));
    await _settle(tester);
    final semantics = tester.ensureSemantics();
    expect(
      tester.getSemantics(find.byKey(const ValueKey('app-island-style-bar'))),
      isSemantics(label: 'Thin bar', isChecked: true),
    );
    semantics.dispose();
    await tester.tap(find.byKey(const ValueKey('app-island-style-capsule')));
    await _settle(tester);
    expect(chosen, [AppIslandStyle.capsule]);
  });
}
