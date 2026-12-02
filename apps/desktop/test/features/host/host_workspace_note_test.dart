import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/host/host_panel_page.dart';
import 'package:kubedesk_desktop/features/host/host_sessions_card.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '../home/_harness.dart' show pumpApp;
import '_host_harness.dart';

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

AppLocalizations _en() => lookupAppLocalizations(const Locale('en'));

HostPanelController _controller(HostEnv env) {
  final c = HostPanelController(
    client: env.client,
    workspace: env.workspace,
    l10n: _en,
    topLeftFor: (size) => const Offset(900, 60),
  );
  addTearDown(c.dispose);
  return c;
}

const _adjustment = HostWorkspaceAdjustment(windowId: 7, title: 'Project notes', appName: 'Notes');

final _note = find.byKey(const ValueKey('host-panel-workspace-note'));

const _virtual = HostWorkspaceAdjustment(
  windowId: 7,
  title: 'Project notes',
  appName: 'Notes',
  virtualDisplay: true,
);

const _title = 'Project notes';
const _virtualText =
    'Using a virtual display for the phone workspace. “Project notes” will be restored when the controller disconnects.';
const _virtualShort = 'Virtual display for the phone. Restored on disconnect.';
const _virtualZh = '正在使用虚拟屏承载手机工作区，「Project notes」断开后会还原';
const _enText =
    '“Project notes” was resized to a phone layout. It will be restored when the controller disconnects.';

void main() {
  group('the panel', () {
    Future<(HostEnv, HostPanelController, HostSessionInfo)> open(
      WidgetTester tester, {
      required bool expanded,
      HostWorkspaceAdjustment? adjustment,
    }) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(
        controllerName: 'Alex Chen',
        workspaceAdjustment: adjustment,
      );
      await _flush(tester);
      if (expanded) {
        c.toggleCollapsed();
        await _flush(tester);
      }
      await pumpApp(tester, HostPanelPage(controller: c), size: c.size);
      return (env, c, info);
    }

    testWidgets('says which window was resized and that it will be restored', (tester) async {
      await open(tester, expanded: true, adjustment: _adjustment);
      expect(_note, findsOneWidget);
      expect(find.text(_enText), findsOneWidget);
    });

    testWidgets('says nothing while no window was resized', (tester) async {
      await open(tester, expanded: true);
      expect(_note, findsNothing);
      expect(find.textContaining('phone layout'), findsNothing);
    });

    testWidgets('appears and goes away as the controller picks and drops a window', (
      tester,
    ) async {
      final (env, c, info) = await open(tester, expanded: true);
      expect(_note, findsNothing);
      env.client.simulateWorkspaceAdjustment(info.sessionId, _adjustment);
      await _flush(tester);
      expect(find.text(_enText), findsOneWidget);
      // Another window: the words change with the title.
      env.client.simulateWorkspaceAdjustment(
        info.sessionId,
        const HostWorkspaceAdjustment(windowId: 8, title: 'Terminal', appName: 'Terminal'),
      );
      await _flush(tester);
      expect(find.textContaining('“Terminal” was resized'), findsOneWidget);
      expect(find.textContaining(_title), findsNothing);
      env.client.simulateWorkspaceAdjustment(info.sessionId, null);
      await _flush(tester);
      expect(_note, findsNothing);
      expect(c.selectedSession!.workspaceAdjustment, isNull);
    });

    testWidgets('the window grows by the note and shrinks again', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession();
      await _flush(tester);
      final id = c.viewId!;
      double height() => env.host.windows.firstWhere((w) => w.viewId == id).content.height;

      // The slim bar: one more line.
      expect(height(), HostPanelController.collapsedHeight);
      env.client.simulateWorkspaceAdjustment(info.sessionId, _adjustment);
      await _flush(tester);
      expect(height(), HostPanelController.collapsedHeight + HostPanelController.workspaceBarExtra);

      // The expanded panel: room for the note.
      c.toggleCollapsed();
      await _flush(tester);
      final withNote = height();
      env.client.simulateWorkspaceAdjustment(info.sessionId, null);
      await _flush(tester);
      expect(withNote - height(), HostPanelController.workspaceNoteHeight);
      c.toggleCollapsed();
      await _flush(tester);
      expect(height(), HostPanelController.collapsedHeight);
    });

    testWidgets('the slim bar tells it in one line', (tester) async {
      await open(tester, expanded: false, adjustment: _adjustment);
      expect(_note, findsOneWidget);
      expect(
        find.text('“Project notes” resized for a phone. Restored on disconnect.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('with several sessions the bar tells about the one that has a window', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      env.client.simulateHostSession(controllerName: 'Sam');
      env.client.simulateHostSession(controllerName: 'Alex', workspaceAdjustment: _adjustment);
      await _flush(tester);
      expect(c.barAdjustment, same(c.sessions.last.workspaceAdjustment));
      await pumpApp(tester, HostPanelPage(controller: c), size: c.size);
      expect(_note, findsOneWidget);
    });

    testWidgets('the expanded panel tells it for the session that is selected', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      env.client.simulateHostSession(controllerName: 'Sam');
      final second = env.client.simulateHostSession(
        controllerName: 'Alex',
        workspaceAdjustment: _adjustment,
      );
      await _flush(tester);
      c.toggleCollapsed();
      await _flush(tester);
      await pumpApp(tester, HostPanelPage(controller: c), size: c.size);
      expect(_note, findsNothing, reason: 'the first session is selected');
      c.select(second.sessionId);
      await tester.pump();
      await pumpApp(tester, HostPanelPage(controller: c), size: c.size);
      expect(_note, findsOneWidget);
    });

    testWidgets('a window without a title is named by its app, or plainly', (tester) async {
      final (env, _, info) = await open(tester, expanded: true);
      env.client.simulateWorkspaceAdjustment(
        info.sessionId,
        const HostWorkspaceAdjustment(windowId: 1, title: '  ', appName: 'Notes'),
      );
      await _flush(tester);
      expect(find.textContaining('“Notes” was resized'), findsOneWidget);
      env.client.simulateWorkspaceAdjustment(
        info.sessionId,
        const HostWorkspaceAdjustment(windowId: 1, title: '', appName: ''),
      );
      await _flush(tester);
      expect(find.textContaining('“A window” was resized'), findsOneWidget);
    });

    testWidgets('in Chinese', (tester) async {
      final (env, _, _) = await open(tester, expanded: true, adjustment: _adjustment);
      await env.useChineseAndDark(tester);
      expect(find.text('「Project notes」已调整为手机比例，断开后会还原'), findsOneWidget);
    });

    for (final (name, expanded, dark, zh) in [
      ('expanded, English, light', true, false, false),
      ('expanded, Chinese, dark', true, true, true),
      ('slim bar, English, dark', false, true, false),
      ('slim bar, Chinese, light', false, false, true),
    ]) {
      testWidgets('nothing overflows: $name', (tester) async {
        final (env, c, _) = await open(
          tester,
          expanded: expanded,
          adjustment: const HostWorkspaceAdjustment(
            windowId: 1,
            title: 'A very long document title that does not fit on one line at all - final.txt',
            appName: 'Notes',
          ),
        );
        if (zh || dark) {
          await env.settings.update(
            (s) => s.copyWith(
              language: zh ? LanguageSetting.zh : LanguageSetting.en,
              theme: dark ? ThemeSetting.dark : ThemeSetting.light,
            ),
          );
          await tester.pump();
        }
        expect(tester.takeException(), isNull);
        expect(_note, findsOneWidget);
        expect(c.size.height, expanded ? greaterThan(500) : greaterThan(70));
      });
    }
  });

  group('on a virtual display', () {
    Future<(HostEnv, HostPanelController, HostSessionInfo)> open(
      WidgetTester tester, {
      required bool expanded,
      HostWorkspaceAdjustment? adjustment,
    }) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession(
        controllerName: 'Alex Chen',
        workspaceAdjustment: adjustment,
      );
      await _flush(tester);
      if (expanded) {
        c.toggleCollapsed();
        await _flush(tester);
      }
      await pumpApp(tester, HostPanelPage(controller: c), size: c.size);
      return (env, c, info);
    }

    testWidgets('the expanded panel says so and that the window will be restored, in one note', (
      tester,
    ) async {
      await open(tester, expanded: true, adjustment: _virtual);
      expect(_note, findsOneWidget, reason: 'one note, not two');
      expect(find.text(_virtualText), findsOneWidget);
      expect(find.textContaining('virtual display'), findsOneWidget);
      expect(find.textContaining('will be restored'), findsOneWidget);
      // The resize note is not stacked on top of it.
      expect(find.textContaining('resized to a phone layout'), findsNothing);
      expect(find.textContaining('resized for a phone'), findsNothing);
    });

    testWidgets('the slim bar says it in one line', (tester) async {
      await open(tester, expanded: false, adjustment: _virtual);
      expect(_note, findsOneWidget);
      expect(find.text(_virtualShort), findsOneWidget);
      expect(find.textContaining('resized for a phone'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the sentence that was asked for, in Chinese, and nothing else about resizing', (
      tester,
    ) async {
      final (env, _, _) = await open(tester, expanded: true, adjustment: _virtual);
      await env.useChineseAndDark(tester);
      expect(find.text(_virtualZh), findsOneWidget);
      expect(find.textContaining('正在使用虚拟屏承载手机工作区'), findsOneWidget);
      expect(find.textContaining('断开后会还原'), findsOneWidget);
      expect(find.textContaining('已调整为手机比例'), findsNothing);
    });

    testWidgets('the slim bar in Chinese', (tester) async {
      final (env, _, _) = await open(tester, expanded: false, adjustment: _virtual);
      await env.useChineseAndDark(tester);
      expect(find.text('正在使用虚拟屏承载手机工作区，断开后会还原'), findsOneWidget);
    });

    testWidgets('a computer that fell back to resizing says what it said before', (tester) async {
      // The same window, resized in place: the virtual display was not used.
      await open(tester, expanded: true, adjustment: _adjustment);
      expect(find.text(_enText), findsOneWidget);
      expect(find.textContaining('virtual display'), findsNothing);
    });

    testWidgets('the note changes with the way the window is hosted, and goes with the window', (
      tester,
    ) async {
      final (env, c, info) = await open(tester, expanded: true);
      expect(_note, findsNothing);
      env.client.simulateWorkspaceAdjustment(info.sessionId, _virtual);
      await _flush(tester);
      expect(find.text(_virtualText), findsOneWidget);
      env.client.simulateWorkspaceAdjustment(info.sessionId, _adjustment);
      await _flush(tester);
      expect(find.text(_enText), findsOneWidget);
      expect(find.textContaining('virtual display'), findsNothing);
      env.client.simulateWorkspaceAdjustment(info.sessionId, _virtual);
      await _flush(tester);
      expect(find.text(_virtualText), findsOneWidget);
      env.client.simulateWorkspaceAdjustment(info.sessionId, null);
      await _flush(tester);
      expect(_note, findsNothing);
      expect(c.selectedSession!.workspaceAdjustment, isNull);
    });

    testWidgets('the window is as tall as with the note about resizing', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession();
      await _flush(tester);
      final id = c.viewId!;
      double height() => env.host.windows.firstWhere((w) => w.viewId == id).content.height;
      env.client.simulateWorkspaceAdjustment(info.sessionId, _virtual);
      await _flush(tester);
      expect(height(), HostPanelController.collapsedHeight + HostPanelController.workspaceBarExtra);
      c.toggleCollapsed();
      await _flush(tester);
      final withNote = height();
      env.client.simulateWorkspaceAdjustment(info.sessionId, null);
      await _flush(tester);
      expect(withNote - height(), HostPanelController.workspaceNoteHeight);
    });

    testWidgets('a window without a title is named by its app', (tester) async {
      await open(
        tester,
        expanded: true,
        adjustment: const HostWorkspaceAdjustment(
          windowId: 1,
          title: ' ',
          appName: 'Notes',
          virtualDisplay: true,
        ),
      );
      expect(find.textContaining('“Notes” will be restored'), findsOneWidget);
    });

    for (final (name, expanded, dark, zh) in [
      ('expanded, English, light', true, false, false),
      ('expanded, Chinese, dark', true, true, true),
      ('slim bar, English, dark', false, true, false),
      ('slim bar, Chinese, light', false, false, true),
    ]) {
      testWidgets('nothing overflows: $name', (tester) async {
        final (env, _, _) = await open(
          tester,
          expanded: expanded,
          adjustment: const HostWorkspaceAdjustment(
            windowId: 1,
            title: 'A very long document title that does not fit on one line at all - final.txt',
            appName: 'Notes',
            virtualDisplay: true,
          ),
        );
        if (zh || dark) {
          await env.settings.update(
            (s) => s.copyWith(
              language: zh ? LanguageSetting.zh : LanguageSetting.en,
              theme: dark ? ThemeSetting.dark : ThemeSetting.light,
            ),
          );
          await tester.pump();
        }
        expect(tester.takeException(), isNull);
        expect(_note, findsOneWidget);
      });
    }

    testWidgets('the sessions card of the main window says it too', (tester) async {
      final env = await HostEnv.create(tester);
      await pumpApp(
        tester,
        const SingleChildScrollView(child: HostSessionsCard(gap: 20)),
        size: const Size(420, 900),
      );
      final info = env.client.simulateHostSession(
        controllerName: 'Alex Chen',
        workspaceAdjustment: _virtual,
      );
      await _flush(tester);
      expect(find.byKey(ValueKey('host-card-workspace-note-${info.sessionId}')), findsOneWidget);
      expect(find.text(_virtualText), findsOneWidget);
      expect(find.textContaining('resized to a phone layout'), findsNothing);
    });
  });

  group('the sessions card of the main window', () {
    testWidgets('has the same note under the session', (tester) async {
      final env = await HostEnv.create(tester);
      await pumpApp(
        tester,
        const SingleChildScrollView(child: HostSessionsCard(gap: 20)),
        size: const Size(420, 900),
      );
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await _flush(tester);
      final note = find.byKey(ValueKey('host-card-workspace-note-${info.sessionId}'));
      expect(note, findsNothing);
      env.client.simulateWorkspaceAdjustment(info.sessionId, _adjustment);
      await _flush(tester);
      expect(note, findsOneWidget);
      expect(find.text(_enText), findsOneWidget);
      env.client.simulateWorkspaceAdjustment(info.sessionId, null);
      await _flush(tester);
      expect(note, findsNothing);
    });
  });
}
