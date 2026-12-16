// What a window of a remote app does between being opened and having its picture: the cover
// and the island's status, the way it fails and is tried again; and what the island's menu does
// to open more windows of the app (the list of the others, a new one, and the note about it).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_note.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_opening_cover.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_view.dart';
import 'package:kubedesk_desktop/shell/app_view_memory.dart';

import '../_harness.dart';
import '_late_pictures.dart';
import '_seamless_harness.dart';

const _content = Size(400, 520);

AppViewWindow _win(int id, {bool active = false, int? stream = 0, String title = ''}) => window(
  id,
  active: active,
  stream: stream,
  title: title,
  width: (_content.width * 2).round(),
  height: (_content.height * 2).round(),
);

const _stageStream = 801;

AppViewWindow _stageWindow(int id, int generation) => AppViewWindow(
  windowId: id,
  kind: AppViewWindowKind.normal,
  widthPx: 800,
  heightPx: 1040,
  widthPoints: 400,
  heightPoints: 520,
  streamId: _stageStream,
  stageCrop: Rect.fromLTWH(id == 1 ? 0 : 900, 0, 800, 1040),
  layoutGeneration: generation,
);

class _StageMac extends LateMac implements AppViewStagePresentation {
  final _changes = StreamController<void>.broadcast();
  AppViewStageFrame? _frame;

  @override
  AppViewStageFrame? appStageFrame(int streamId) => streamId == _stageStream ? _frame : null;

  @override
  Stream<void> get appStageFrameChanges => _changes.stream;

  void showStage(int generation, List<AppViewWindow> windows) {
    _frame = AppViewStageFrame(
      textureId: 29,
      generation: generation,
      size: const Size(1800, 1120),
      crops: {for (final window in windows) window.windowId: window.stageCrop!},
    );
    _changes.add(null);
  }

  @override
  Future<void> close() async {
    unawaited(_changes.close());
    await super.close();
  }
}

class _TexturedMac extends LateMac {
  @override
  int? textureIdForDisplay(int displayId) =>
      hasPresentedFrame(displayId: displayId) == true ? displayId + 1000 : null;
}

const _cover = ValueKey('app-window-opening');
const _island = ValueKey('app-window-island');
const _more = ValueKey('app-island-more');
const _others = ValueKey('app-island-other-windows');
const _newWindow = ValueKey('app-island-new-window');
const _retry = ValueKey('app-window-opening-retry');

ValueKey<String> _entry(int id) => ValueKey('app-island-other-window-$id');

/// The windows of the rig side by side, each [_content] large at two pixels to the logical pixel.
Future<void> _pump(
  WidgetTester tester,
  SeamlessRig rig,
  List<int> ids, {
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
}) async {
  tester.view
    ..devicePixelRatio = 2
    ..physicalSize = Size(_content.width * 2 * ids.length, _content.height * 2);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    SessionHarness(
      locale: locale,
      brightness: brightness,
      child: Align(
        alignment: Alignment.topLeft,
        child: Row(
          children: [
            for (final id in ids)
              SizedBox(
                width: _content.width,
                height: _content.height,
                child: AppWindowView(
                  key: ValueKey('view-$id'),
                  windows: rig.windows,
                  window: rig.windows.windowById(id)!,
                ),
              ),
          ],
        ),
      ),
    ),
  );
  await settle(tester);
}

Future<SeamlessRig> _rig(
  WidgetTester tester,
  List<AppViewWindow> windows, {
  required LateMac session,
}) async {
  final rig = SeamlessRig.create(session: session);
  await rig.open(tester);
  await rig.list(tester, windows);
  return rig;
}

AppViewMemory _memory() {
  final memory = AppViewMemory(toolbarIntroduced: true);
  final before = AppViewMemory.instance;
  AppViewMemory.instance = memory;
  addTearDown(() => AppViewMemory.instance = before);
  return memory;
}

Finder _in(int id, Finder finder) =>
    find.descendant(of: find.byKey(ValueKey('view-$id')), matching: finder);

int _stream(SeamlessRig rig, int id) => rig.windows.windowById(id)!.info.streamId!;

Future<void> _later(WidgetTester tester, Duration by) async {
  for (var left = by; left > Duration.zero; left -= const Duration(milliseconds: 100)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _openMenu(WidgetTester tester, [int id = 1]) async {
  await tester.tapAt(tester.getCenter(_in(id, find.byKey(_island))));
  await settle(tester, by: const Duration(milliseconds: 60));
  await tester.tap(_in(id, find.byKey(_more)));
  await settle(tester, by: const Duration(milliseconds: 60));
  expect(find.byKey(const ValueKey('app-island-refresh')), findsOneWidget);
}

Future<void> _choose(WidgetTester tester, Key key) async {
  await tester.tap(find.byKey(key));
  await settle(tester, by: const Duration(milliseconds: 60));
}

const _catalog = AppViewWindowCatalog(
  canOpenNewWindow: true,
  windows: [
    AppViewWindowChoice(windowId: 71, title: 'Meeting notes', frontmost: true),
    AppViewWindowChoice(windowId: 72, title: 'Shopping list'),
  ],
);

void main() {
  group('until the first picture has come', () {
    seamlessTest('the window is covered, and the island says it is waiting', (tester) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)], session: LateMac());
      await _pump(tester, rig, [1]);
      expect(_in(1, find.byKey(_cover)), findsOneWidget);
      expect(_in(1, find.text('Google Chrome')), findsWidgets);
      expect(_in(1, find.text('Waiting for picture')), findsOneWidget);
      expect(_in(1, find.textContaining('fps')), findsNothing);
    });

    seamlessTest('the first picture lifts the cover, and the island says how it comes', (
      tester,
    ) async {
      _memory();
      final session = LateMac();
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      expect(_in(1, find.byKey(_cover)), findsOneWidget);

      session.pictureComes(_stream(rig, 1));
      await settle(tester);
      await _later(tester, const Duration(milliseconds: 400));
      expect(_in(1, find.byKey(_cover)), findsNothing);
      expect(_in(1, find.text('Waiting for picture')), findsNothing);
      expect(_in(1, find.text('60 fps · Sharp')), findsOneWidget);
    });

    seamlessTest('a window added to a shared stage waits for its own crop', (tester) async {
      _memory();
      final session = _StageMac();
      final first = _stageWindow(1, 1);
      final added = _stageWindow(2, 2);
      final rig = await _rig(tester, [first], session: session);
      session.presentFrame(_stageStream);
      session.showStage(1, [first]);
      await _pump(tester, rig, [1]);
      expect(_in(1, find.byKey(_cover)), findsNothing);

      await rig.list(tester, [_stageWindow(1, 2), added]);
      await _pump(tester, rig, [1, 2]);
      expect(_in(1, find.byKey(_cover)), findsNothing);
      expect(_in(2, find.byKey(_cover)), findsOneWidget);
      expect(_in(2, find.text('Waiting for picture')), findsOneWidget);

      session.showStage(2, [first, added]);
      await _later(tester, const Duration(milliseconds: 400));
      expect(_in(2, find.byKey(_cover)), findsNothing);
      expect(_in(2, find.text('Waiting for picture')), findsNothing);
    });

    seamlessTest('the texture presenting a frame lifts it as well', (tester) async {
      _memory();
      final session = LateMac();
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      session.presentFrame(_stream(rig, 1));
      await settle(tester);
      await _later(tester, const Duration(milliseconds: 400));
      expect(_in(1, find.byKey(_cover)), findsNothing);
    });

    seamlessTest('only the window whose picture has come is uncovered', (tester) async {
      _memory();
      final session = LateMac();
      final rig = await _rig(tester, [_win(1, active: true), _win(2)], session: session);
      await _pump(tester, rig, [1, 2]);
      session.pictureComes(_stream(rig, 2));
      await settle(tester);
      await _later(tester, const Duration(milliseconds: 400));
      expect(_in(1, find.byKey(_cover)), findsOneWidget);
      expect(_in(2, find.byKey(_cover)), findsNothing);
      expect(_in(1, find.text('Waiting for picture')), findsOneWidget);
    });

    seamlessTest('it tells the window by its title, where that is not the app\'s name', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(
        tester,
        [_win(1, active: true, title: 'Inbox — Mail')],
        session: LateMac(),
      );
      await _pump(tester, rig, [1]);
      expect(_in(1, find.byKey(const ValueKey('app-window-opening-title'))), findsOneWidget);
      expect(_in(1, find.text('Inbox — Mail')), findsOneWidget);
    });

    seamlessTest('what is shown is read out in the language of the app', (tester) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)], session: LateMac());
      await _pump(tester, rig, [1], locale: const Locale('zh'));
      expect(_in(1, find.text('等待画面')), findsOneWidget);
      expect(_in(1, find.bySemanticsLabel('正在打开 Google Chrome 的窗口')), findsOneWidget);
    });

    seamlessTest('a window that is slow says so after a few seconds, and keeps its place', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)], session: LateMac());
      await _pump(tester, rig, [1]);
      final name = _in(1, find.byKey(const ValueKey('app-window-opening-name')));
      final before = tester.getTopLeft(name);
      expect(find.byKey(const ValueKey('app-window-opening-slow')), findsNothing);
      await _later(tester, kAppWindowSlowAfter + const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('app-window-opening-slow')), findsOneWidget);
      expect(tester.getTopLeft(name), before, reason: 'the line takes room that was kept');
    });

    seamlessTest('nothing is sent to the other computer through the cover', (tester) async {
      _memory();
      final session = LateMac();
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      await tester.tapAt(const Offset(200, 300));
      await settle(tester);
      expect(rig.session.appViewPointerLog, isEmpty);
      session.pictureComes(_stream(rig, 1));
      await settle(tester);
      await _later(tester, const Duration(milliseconds: 400));
      await tester.tapAt(const Offset(200, 300));
      await settle(tester);
      expect(rig.session.appViewPointerLog, isNotEmpty);
    });

    seamlessTest('a paused window shows that it is paused, not that it is opening', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [_win(1, stream: null)], session: LateMac());
      await _pump(tester, rig, [1]);
      expect(find.byKey(const ValueKey('app-window-paused')), findsOneWidget);
      expect(_in(1, find.byKey(_cover)), findsNothing);
      expect(_in(1, find.text('Waiting for picture')), findsNothing);
    });

    seamlessTest('the window stays uncovered once it had a picture, whatever its stream does', (
      tester,
    ) async {
      _memory();
      final session = LateMac();
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      session.pictureComes(_stream(rig, 1));
      await settle(tester);
      await _later(tester, const Duration(milliseconds: 400));
      // The other computer lists the window again, with no stream, and then with one.
      await rig.list(tester, [_win(1, active: true, stream: null)]);
      await rig.list(tester, [_win(1, active: true)]);
      await _later(tester, const Duration(milliseconds: 400));
      expect(_in(1, find.byKey(_cover)), findsNothing);
    });
  });

  group('when the picture fails', () {
    seamlessTest('the cover says so with the reason and a way to try again; the island too', (
      tester,
    ) async {
      _memory();
      final session = LateMac();
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      session.simulateDisplayFailure(_stream(rig, 1), 'decode_failed');
      await settle(tester);
      expect(_in(1, find.byKey(const ValueKey('app-window-opening-failed'))), findsOneWidget);
      expect(_in(1, find.text('This window could not be opened')), findsOneWidget);
      expect(
        tester.widget<Text>(_in(1, find.byKey(const ValueKey('app-window-opening-reason')))).data,
        'The picture of this window cannot be decoded here',
      );
      expect(_in(1, find.text('No picture')), findsOneWidget);
      expect(_in(1, find.text('Waiting for picture')), findsNothing);
    });

    seamlessTest('Try again asks for the picture again and waits again', (tester) async {
      _memory();
      final session = LateMac();
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      final stream = _stream(rig, 1);
      session.simulateDisplayFailure(stream, 'decode_failed');
      await settle(tester);
      await tester.tap(_in(1, find.byKey(_retry)));
      await _later(tester, const Duration(milliseconds: 400));
      expect(session.refreshedWindows, [stream]);
      expect(_in(1, find.byKey(const ValueKey('app-window-opening-failed'))), findsNothing);
      expect(_in(1, find.text('Waiting for picture')), findsOneWidget);

      // It fails again, and is told again.
      session.simulateDisplayFailure(stream, 'capture_failed');
      await _later(tester, const Duration(milliseconds: 400));
      expect(
        tester.widget<Text>(_in(1, find.byKey(const ValueKey('app-window-opening-reason')))).data,
        'The other computer cannot capture this window',
      );

      // And then the picture comes.
      session.simulateDisplayRecovery(stream);
      session.pictureComes(stream);
      await settle(tester);
      await _later(tester, const Duration(milliseconds: 400));
      expect(_in(1, find.byKey(_cover)), findsNothing);
    });

    seamlessTest(
      'a failed window keeps its texture while another window closes',
      (
        tester,
      ) async {
        _memory();
        final session = _TexturedMac();
        final first = _win(1, active: true);
        final rig = await _rig(tester, [first, _win(2)], session: session);
        await _pump(tester, rig, [1, 2]);
        final stream = _stream(rig, 1);
        session.presentFrame(stream);
        await settle(tester);
        await _later(tester, const Duration(milliseconds: 400));
        session.simulateDisplayFailure(stream, 'encode_failed');
        await settle(tester);
        expect(_in(1, find.byKey(_cover)), findsNothing, reason: 'the cover is for the opening');
        expect(_in(1, find.byKey(ValueKey('display-failure-$stream'))), findsNothing);
        expect(_in(1, find.text('No picture')), findsOneWidget);
        await rig.list(tester, [first]);
        await _pump(tester, rig, [1]);
        await tester.pump(const Duration(seconds: 12));
        final textures = tester.widgetList<Texture>(_in(1, find.byType(Texture)));
        expect(textures.map((texture) => texture.textureId).toSet(), {stream + 1000});
        expect(_in(1, find.byKey(_cover)), findsNothing);
        session.simulateDisplayRecovery(stream);
        await settle(tester);
        expect(_in(1, find.text('No picture')), findsNothing);
      },
    );

    seamlessTest('a stage failure holds the presented crop through a layout update', (
      tester,
    ) async {
      _memory();
      final session = _StageMac();
      final shown = _stageWindow(2, 1);
      final closed = _stageWindow(1, 1);
      final rig = await _rig(tester, [closed, shown], session: session);
      session.presentFrame(_stageStream);
      session.showStage(1, [closed, shown]);
      await _pump(tester, rig, [1, 2], locale: const Locale('zh'));
      expect(_in(2, find.byKey(_cover)), findsNothing);

      session.simulateDisplayFailure(_stageStream, 'capture_failed');
      await settle(tester);
      await rig.list(tester, [_stageWindow(2, 2)]);
      await _pump(tester, rig, [2], locale: const Locale('zh'));
      await tester.pump(const Duration(seconds: 12));
      final textures = tester.widgetList<Texture>(_in(2, find.byType(Texture)));
      expect(textures.map((texture) => texture.textureId).toSet(), {29});
      expect(_in(2, find.byKey(const ValueKey('display-failure-$_stageStream'))), findsNothing);
      expect(_in(2, find.byKey(_cover)), findsNothing);
    });

    seamlessTest('the Refresh entry of the menu is the same ask', (tester) async {
      _memory();
      final session = LateMac();
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      final stream = _stream(rig, 1);
      session.simulateDisplayFailure(stream, 'decode_failed');
      await settle(tester);
      await _openMenu(tester);
      await _choose(tester, const ValueKey('app-island-refresh'));
      await _later(tester, const Duration(milliseconds: 400));
      expect(session.refreshedWindows, [stream]);
      expect(_in(1, find.byKey(const ValueKey('app-window-opening-failed'))), findsNothing);
    });
  });

  group('more windows from the island', () {
    seamlessTest('Other windows reopens only the locally closed window chosen', (tester) async {
      _memory();
      final session = LateMac(
        pictures: true,
        catalog: AppViewWindowCatalog(
          canOpenNewWindow: true,
          windows: [
            ..._catalog.windows,
            const AppViewWindowChoice(windowId: 2, title: 'Old title'),
          ],
        ),
      );
      final rig = await _rig(tester, [_win(1, active: true), _win(2), _win(3)], session: session);
      final oldView = rig.view(2);
      final secondStream = _stream(rig, 2);
      final thirdStream = _stream(rig, 3);
      await _pump(tester, rig, [1]);

      await rig.windows.closeLocal(rig.windows.windowById(2)!);
      await rig.windows.closeLocal(rig.windows.windowById(3)!);
      await rig.list(tester, [_win(1, active: true), _win(2, title: 'Renamed document'), _win(3)]);
      expect(session.subscribedDisplayIds, isNot(contains(secondStream)));
      await _openMenu(tester);
      expect(find.text('Other windows (4)'), findsOneWidget);
      await _choose(tester, _others);
      expect(find.text('Renamed document'), findsOneWidget);
      await _choose(tester, _entry(2));

      expect(rig.view(2), isNot(oldView));
      expect(rig.windows.windowById(3), isNull);
      expect(session.subscribedDisplayIds, contains(secondStream));
      expect(session.subscribedDisplayIds, isNot(contains(thirdStream)));
      await rig.app.openWindow(2);
      expect(session.additions, isEmpty);
      expect(rig.app.otherWindows.map((choice) => choice.windowId), unorderedEquals([3, 71, 72]));

      await rig.list(tester, [_win(1, active: true), _win(2)]);
      expect(rig.app.otherWindows.map((choice) => choice.windowId), unorderedEquals([71, 72]));
    });

    seamlessTest('the menu lists the other windows, and one is asked for from the other computer', (
      tester,
    ) async {
      _memory();
      final session = LateMac(pictures: true, catalog: _catalog);
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      await _openMenu(tester);
      expect(find.text('Other windows (2)'), findsOneWidget);
      expect(find.byKey(_newWindow), findsOneWidget);
      await _choose(tester, _others);
      expect(find.text('Meeting notes'), findsOneWidget);
      expect(find.text('Shopping list'), findsOneWidget);
      await _choose(tester, _entry(72));
      final (viewId, selection) = session.additions.single;
      expect(viewId, rig.app.display!.appViewId);
      expect(selection.windowIds, [72]);
      expect(selection.newWindow, isFalse);
    });

    seamlessTest('a new window is asked for from the island too', (tester) async {
      _memory();
      final session = LateMac(pictures: true, catalog: _catalog);
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      await _openMenu(tester);
      await _choose(tester, _newWindow);
      expect(session.additions.single.$2.newWindow, isTrue);
    });

    seamlessTest('an app with no other window and no new one has neither entry', (tester) async {
      _memory();
      final session = LateMac(pictures: true);
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      await _openMenu(tester);
      expect(find.byKey(_others), findsNothing);
      expect(find.byKey(_newWindow), findsNothing);
    });

    seamlessTest('a request that takes a while says it is under way, and stops saying it', (
      tester,
    ) async {
      _memory();
      final session = LateMac(pictures: true, catalog: _catalog)..additionGate = Completer<void>();
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      await _openMenu(tester);
      await _choose(tester, _newWindow);
      expect(find.byKey(const ValueKey('app-window-note-text')), findsNothing, reason: 'not yet');
      await _later(tester, kAppWindowNoteDelay + const Duration(milliseconds: 200));
      expect(find.text('Opening the window…'), findsOneWidget);
      session.additionGate!.complete();
      await _later(tester, const Duration(milliseconds: 400));
      expect(find.text('Opening the window…'), findsNothing);
    });

    seamlessTest('a request that is answered at once says nothing', (tester) async {
      _memory();
      final session = LateMac(pictures: true, catalog: _catalog);
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      await _openMenu(tester);
      await _choose(tester, _newWindow);
      await _later(tester, kAppWindowNoteDelay * 3);
      expect(find.byKey(const ValueKey('app-window-note-text')), findsNothing);
    });

    seamlessTest('one that did not work says why, here, and goes away by itself', (tester) async {
      _memory();
      final session = LateMac(pictures: true, catalog: _catalog)
        ..additionError = const KdError('app_view_window_busy', 'busy');
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      await _openMenu(tester);
      await _choose(tester, _newWindow);
      await _later(tester, const Duration(milliseconds: 300));
      expect(find.textContaining('Could not open the window: '), findsOneWidget);
      expect(find.textContaining('try again in a moment'), findsOneWidget);
      await _later(tester, kAppWindowNoteTime + const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('app-window-note-text')), findsNothing);
    });

    seamlessTest('the note is read out, and takes no pointer events', (tester) async {
      _memory();
      final session = LateMac(pictures: true, catalog: _catalog)
        ..additionError = const KdError('app_view_not_active', 'gone');
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      final handle = tester.ensureSemantics();
      await _openMenu(tester);
      await _choose(tester, _newWindow);
      await _later(tester, const Duration(milliseconds: 300));
      expect(
        find.bySemanticsLabel(RegExp('Could not open the window')),
        findsOneWidget,
      );
      final note = find.byKey(const ValueKey('app-window-note-text'));
      expect(
        find.ancestor(of: note, matching: find.byType(IgnorePointer)).evaluate().isNotEmpty,
        isTrue,
      );
      handle.dispose();
    });

    seamlessTest('in Chinese, and with the long titles of windows', (tester) async {
      _memory();
      final session = LateMac(
        pictures: true,
        catalog: const AppViewWindowCatalog(
          canOpenNewWindow: true,
          windows: [
            AppViewWindowChoice(windowId: 71, title: '会议纪要 — 设计评审（第三轮，含全部修改意见）'),
          ],
        ),
      )..additionError = const KdError('app_view_window_busy', 'busy');
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1], locale: const Locale('zh'));
      await _openMenu(tester);
      expect(find.text('新开一个窗口'), findsOneWidget);
      expect(find.text('其他窗口（1）'), findsOneWidget);
      await _choose(tester, _newWindow);
      await _later(tester, const Duration(milliseconds: 300));
      expect(find.textContaining('没能打开窗口：'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('the cover and the picture are laid out together', () {
    seamlessTest('the cover is as large as the window, and nothing overflows when it is small', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)], session: LateMac());
      tester.view
        ..devicePixelRatio = 2
        ..physicalSize = const Size(260, 220);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        SessionHarness(
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 130,
              height: 110,
              child: AppWindowView(windows: rig.windows, window: rig.windows.windowById(1)!),
            ),
          ),
        ),
      );
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byKey(_cover)), const Size(130, 110));
    });

    for (final locale in [const Locale('en'), const Locale('zh')]) {
      seamlessTest('a narrow window keeps the island, the cover and the note inside it, '
          '${locale.languageCode}', (tester) async {
        _memory();
        final session = LateMac(catalog: _catalog)
          ..additionError = const KdError('app_view_window_busy', 'busy');
        final rig = await _rig(tester, [_win(1, active: true)], session: session);
        const logical = Size(180, 260);
        tester.view
          ..devicePixelRatio = 2
          ..physicalSize = logical * 2;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          SessionHarness(
            locale: locale,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: logical.width,
                height: logical.height,
                child: AppWindowView(
                  key: const ValueKey('view-1'),
                  windows: rig.windows,
                  window: rig.windows.windowById(1)!,
                ),
              ),
            ),
          ),
        );
        await settle(tester);
        expect(tester.takeException(), isNull);
        // Waiting, then slow, then failed: each fits.
        await _later(tester, kAppWindowSlowAfter + const Duration(milliseconds: 500));
        expect(tester.takeException(), isNull);
        session.simulateDisplayFailure(_stream(rig, 1), 'decode_failed');
        await _later(tester, const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('app-window-opening-failed')), findsOneWidget);
        final island = tester.getRect(find.byKey(_island));
        expect(island.left, greaterThanOrEqualTo(0));
        expect(island.right, lessThanOrEqualTo(logical.width));
        // The note, for a request that failed with a long reason.
        session.pictureComes(_stream(rig, 1));
        await settle(tester);
        await _later(tester, const Duration(milliseconds: 400));
        await _openMenu(tester);
        await _choose(tester, _newWindow);
        await _later(tester, const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);
        final note = tester.getRect(find.byKey(const ValueKey('app-window-note-text')));
        expect(note.left, greaterThanOrEqualTo(0));
        expect(note.right, lessThanOrEqualTo(logical.width));
        expect(note.bottom, lessThanOrEqualTo(logical.height));
      });
    }

    seamlessTest('the cover in the dark is the colour of the window, not of a hole', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)], session: LateMac());
      await _pump(tester, rig, [1], brightness: Brightness.dark);
      final box = tester.widget<ColoredBox>(find.byKey(_cover));
      expect(box.color.computeLuminance(), lessThan(0.05));
    });
  });
}
