import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/workspace/workspace_controller.dart';

import '../../support/workspace_fakes.dart';

WorkspaceScreen screen(int width, int height, {bool landscape = false}) => WorkspaceScreen(
  width: width,
  height: height,
  scale: 3,
  orientation: landscape ? WorkspaceOrientation.landscape : WorkspaceOrientation.portrait,
);

Duration ms(int v) => Duration(milliseconds: v);

class Rig {
  Rig({Set<WorkspaceCapability>? capabilities}) : session = SpySession(capabilities: capabilities) {
    controller = WorkspaceController(
      workspace: session.workspace!,
      inputAllowed: () => input,
      clipboardAllowed: () => clipboard,
      permissions: permissions,
    );
  }

  final SpySession session;
  late final WorkspaceController controller;
  final permissions = ValueNotifier<int>(0);
  bool input = true;
  bool clipboard = true;

  SpyWorkspace get spy => session.spy!;

  void dispose() {
    controller.dispose();
    session.close();
  }
}

void main() {
  late Rig rig;

  setUp(() => rig = Rig());
  tearDown(() => rig.dispose());

  group('entering', () {
    testWidgets('the first measure is reported at once and answers the entry', (tester) async {
      final entering = rig.controller.enter();
      expect(rig.controller.active, isTrue);
      expect(rig.spy.screens, isEmpty, reason: 'nothing is known about the layout yet');
      rig.controller.viewportChanged(screen(1170, 2200));
      expect(await entering, WorkspaceStatus.success);
      expect(rig.spy.screens.single.width, 1170);
      expect(rig.spy.screens.single.height, 2200);
      expect(rig.spy.screens.single.scale, 3);
      expect(rig.controller.active, isTrue);
    });

    testWidgets('a refusal leaves the workspace again', (tester) async {
      rig.spy.scripted['screen'] = const WorkspaceResult(WorkspaceStatus.invalidRequest);
      final entering = rig.controller.enter();
      rig.controller.viewportChanged(screen(1170, 2200));
      expect(await entering, WorkspaceStatus.invalidRequest);
      expect(rig.controller.active, isFalse);
    });

    testWidgets('no layout within the time limit is a failure', (tester) async {
      final entering = rig.controller.enter();
      await tester.pump(const Duration(seconds: 5));
      expect(await entering, WorkspaceStatus.unavailable);
      expect(rig.controller.active, isFalse);
    });

    testWidgets('entering twice is one entry', (tester) async {
      final first = rig.controller.enter();
      final second = rig.controller.enter();
      rig.controller.viewportChanged(screen(1170, 2200));
      expect(await first, WorkspaceStatus.success);
      expect(await second, WorkspaceStatus.success);
      expect(rig.spy.screens, hasLength(1));
      expect(await rig.controller.enter(), WorkspaceStatus.success);
    });

    testWidgets('leaving tells the other side and forgets the reported size', (tester) async {
      final entering = rig.controller.enter();
      rig.controller.viewportChanged(screen(1170, 2200));
      await entering;
      await rig.controller.leave();
      expect(rig.controller.active, isFalse);
      expect(rig.spy.count('leave'), 1);
      // Entering again reports again, even with the very same size.
      final again = rig.controller.enter();
      rig.controller.viewportChanged(screen(1170, 2200));
      await again;
      expect(rig.spy.screens, hasLength(2));
    });
  });

  group('reporting the phone screen', () {
    Future<void> enter(WidgetTester tester) async {
      final entering = rig.controller.enter();
      rig.controller.viewportChanged(screen(1170, 2200));
      await entering;
    }

    testWidgets('a keyboard sliding in is reported once, when it has settled', (tester) async {
      await enter(tester);
      // The picture area shrinks over many frames.
      for (final h in [2100, 1900, 1700, 1500, 1400, 1300]) {
        rig.controller.viewportChanged(screen(1170, h));
        await tester.pump(ms(40));
      }
      expect(rig.spy.screens, hasLength(1), reason: 'still moving');
      await tester.pump(ms(400));
      expect(rig.spy.screens, hasLength(1), reason: 'not yet 450 ms since the last change');
      await tester.pump(ms(100));
      expect(rig.spy.screens, hasLength(2));
      expect(rig.spy.screens.last.height, 1300);
    });

    testWidgets('a keyboard that comes and goes is never reported', (tester) async {
      await enter(tester);
      rig.controller.viewportChanged(screen(1170, 1300));
      await tester.pump(ms(200));
      rig.controller.viewportChanged(screen(1170, 2200));
      await tester.pump(const Duration(seconds: 2));
      expect(rig.spy.screens, hasLength(1));
    });

    testWidgets('a turn of the phone is reported after a short pause', (tester) async {
      await enter(tester);
      rig.controller.viewportChanged(screen(2200, 1000, landscape: true));
      await tester.pump(ms(60));
      expect(rig.spy.screens, hasLength(1));
      await tester.pump(ms(100));
      expect(rig.spy.screens, hasLength(2));
      expect(rig.spy.screens.last.orientation, WorkspaceOrientation.landscape);
      expect(rig.spy.screens.last.width, 2200);
    });

    testWidgets('the same size again sends nothing', (tester) async {
      await enter(tester);
      rig.controller.viewportChanged(screen(1170, 2200));
      await tester.pump(const Duration(seconds: 2));
      expect(rig.spy.screens, hasLength(1));
    });

    testWidgets('while another page covers the session nothing is sent', (tester) async {
      await enter(tester);
      rig.controller.reportingPaused = true;
      rig.controller.viewportChanged(screen(1170, 1200));
      await tester.pump(const Duration(seconds: 2));
      expect(rig.spy.screens, hasLength(1));
      rig.controller.reportingPaused = false;
      await tester.pump(ms(500));
      expect(rig.spy.screens, hasLength(2));
      expect(rig.spy.screens.last.height, 1200);
    });

    testWidgets('a size that only came and went while covered sends nothing', (tester) async {
      await enter(tester);
      rig.controller.reportingPaused = true;
      rig.controller.viewportChanged(screen(1170, 1200));
      rig.controller.viewportChanged(screen(1170, 2200));
      rig.controller.reportingPaused = false;
      await tester.pump(const Duration(seconds: 2));
      expect(rig.spy.screens, hasLength(1));
    });

    testWidgets('after leaving, measures are kept but nothing is sent', (tester) async {
      await enter(tester);
      await rig.controller.leave();
      rig.controller.viewportChanged(screen(1170, 1000));
      await tester.pump(const Duration(seconds: 2));
      expect(rig.spy.screens, hasLength(1));
    });
  });

  group('the list of apps and windows', () {
    testWidgets('a refresh brings the catalog; two at once share one request', (tester) async {
      expect(rig.controller.catalog, isNull);
      expect(rig.controller.loadingFirst, isTrue);
      final a = rig.controller.refresh();
      final b = rig.controller.refresh();
      expect(rig.controller.refreshing, isTrue);
      await Future.wait([a, b]);
      expect(rig.spy.count('refresh'), 1);
      expect(rig.controller.refreshing, isFalse);
      expect(rig.controller.catalog!.apps, hasLength(4));
      expect(rig.controller.loadingFirst, isFalse);
      expect(rig.controller.appOf(1)!.name, 'Notes');
      expect(rig.controller.appOf(99), isNull);
    });

    testWidgets('a failed refresh keeps the old list and says why', (tester) async {
      await rig.controller.refresh();
      rig.spy.scripted['refresh'] = const WorkspaceResult(WorkspaceStatus.unavailable);
      await rig.controller.refresh();
      expect(rig.controller.catalog, isNotNull);
      expect(rig.controller.catalogError, WorkspaceStatus.unavailable);
      rig.spy.scripted.remove('refresh');
      await rig.controller.refresh();
      expect(rig.controller.catalogError, isNull);
    });

    testWidgets('a failure before any list leaves it empty with the reason', (tester) async {
      rig.spy.scripted['refresh'] = const WorkspaceResult(WorkspaceStatus.busy);
      await rig.controller.refresh();
      expect(rig.controller.catalog, isNull);
      expect(rig.controller.loadingFirst, isFalse);
      expect(rig.controller.catalogError, WorkspaceStatus.busy);
    });

    testWidgets('after an operation the list is refreshed once more, a moment later', (
      tester,
    ) async {
      await rig.controller.refresh();
      expect(rig.spy.count('refresh'), 1);
      expect((await rig.controller.openApp(4)).succeeded, isTrue);
      await tester.pump(ms(500));
      expect(rig.spy.count('refresh'), 1, reason: 'not yet');
      await tester.pump(ms(500));
      expect(rig.spy.count('refresh'), 2);
      // Several operations in a row still refresh once.
      await rig.controller.newWindow(1);
      await rig.controller.newWindow(1);
      await tester.pump(const Duration(seconds: 2));
      expect(rig.spy.count('refresh'), 3);
    });

    testWidgets('a refused operation does not refresh later', (tester) async {
      await rig.controller.refresh();
      expect((await rig.controller.newWindow(3)).status, WorkspaceStatus.unsupported);
      await tester.pump(const Duration(seconds: 2));
      expect(rig.spy.count('refresh'), 1);
    });

    testWidgets('a window or app that is gone refreshes the stale list at once', (tester) async {
      await rig.controller.refresh();
      expect((await rig.controller.closeWindow(999)).status, WorkspaceStatus.windowNotFound);
      await tester.pump();
      expect(rig.spy.count('refresh'), 2);
      expect((await rig.controller.openApp(999)).status, WorkspaceStatus.appNotFound);
      await tester.pump();
      expect(rig.spy.count('refresh'), 3);
    });

    testWidgets('quitting passes the confirmation on', (tester) async {
      await rig.controller.quitApp(2);
      expect(rig.spy.calls, contains('quit 2 confirmed'));
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('an error of the bridge is an unavailable workspace', (tester) async {
      final session = SpySession();
      await session.close();
      final controller = WorkspaceController(
        workspace: _Throwing(session.workspace!),
        inputAllowed: () => true,
        clipboardAllowed: () => true,
      );
      addTearDown(controller.dispose);
      expect((await controller.select(10)).status, WorkspaceStatus.unavailable);
      await controller.refresh();
      expect(controller.catalogError, WorkspaceStatus.unavailable);
    });

    testWidgets('icons are decoded once for as long as the picture is the same', (tester) async {
      await rig.controller.refresh();
      final app = rig.controller.catalog!.apps.first;
      final first = rig.controller.iconOf(app);
      expect(first, isNotNull);
      await rig.controller.refresh();
      expect(rig.controller.iconOf(rig.controller.catalog!.apps.first), same(first));
      expect(
        rig.controller.iconOf(
          const WorkspaceApp(id: 9, name: 'None', running: false, launchable: true),
        ),
        isNull,
      );
    });
  });

  group('what may be offered', () {
    test('a capability the other side lacks is never offered', () {
      final lacking = Rig(capabilities: {WorkspaceCapability.list, WorkspaceCapability.select});
      addTearDown(lacking.dispose);
      for (final c in WorkspaceCapability.values) {
        expect(
          lacking.controller.can(c),
          c == WorkspaceCapability.list || c == WorkspaceCapability.select,
        );
      }
      expect(lacking.controller.usable, isTrue);
    });

    test('without listing or choosing the workspace is not usable', () {
      for (final missing in [WorkspaceCapability.list, WorkspaceCapability.select]) {
        final partial = Rig(capabilities: WorkspaceCapability.values.toSet()..remove(missing));
        addTearDown(partial.dispose);
        expect(partial.controller.usable, isFalse, reason: missing.name);
      }
    });

    test('keyboard and mouse gate the operations, the clipboard grant its own', () {
      final c = rig.controller;
      expect(c.can(WorkspaceCapability.openApp), isTrue);
      expect(c.can(WorkspaceCapability.clipboard), isTrue);
      rig.input = false;
      rig.clipboard = false;
      for (final op in [
        WorkspaceCapability.openApp,
        WorkspaceCapability.newWindow,
        WorkspaceCapability.closeWindow,
        WorkspaceCapability.quitApp,
        WorkspaceCapability.clipboard,
      ]) {
        expect(c.can(op), isFalse, reason: op.name);
      }
      // Viewing needs none of them.
      expect(c.can(WorkspaceCapability.list), isTrue);
      expect(c.can(WorkspaceCapability.select), isTrue);
      expect(c.can(WorkspaceCapability.screenshot), isTrue);
    });

    test('a change of the permissions is passed on to listeners', () {
      var calls = 0;
      rig.controller.addListener(() => calls++);
      rig.permissions.value++;
      expect(calls, 1);
    });
  });

  group('the window being shown', () {
    testWidgets('it follows the other side and its loss is announced', (tester) async {
      var lost = 0;
      rig.controller.onTargetLost = () => lost++;
      final entering = rig.controller.enter();
      rig.controller.viewportChanged(screen(1170, 2200));
      await entering;
      expect((await rig.controller.select(10)).succeeded, isTrue);
      await tester.pump();
      expect(rig.controller.target!.window.id, 10);
      // The window is closed on the other computer.
      await rig.controller.closeWindow(10);
      await tester.pump(const Duration(seconds: 1));
      expect(rig.controller.target, isNull);
      expect(lost, 1);
    });

    testWidgets('leaving on purpose is not a loss', (tester) async {
      var lost = 0;
      rig.controller.onTargetLost = () => lost++;
      final entering = rig.controller.enter();
      rig.controller.viewportChanged(screen(1170, 2200));
      await entering;
      await rig.controller.select(10);
      await tester.pump();
      await rig.controller.leave();
      await tester.pump();
      expect(rig.controller.target, isNull);
      expect(lost, 0);
    });
  });
}

/// A workspace whose every call fails the way a broken bridge does.
class _Throwing extends SpyWorkspace {
  _Throwing(super.inner);

  @override
  Future<WorkspaceResult> selectWindow(int windowId) => throw const KdError('closed', 'gone');

  @override
  Future<WorkspaceResult> refresh() => throw const KdError('closed', 'gone');
}
