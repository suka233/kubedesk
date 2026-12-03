import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/chat/chat_panel.dart';
import 'package:kubedesk_desktop/features/files/file_manager.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/features/session/video_geometry.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '_harness.dart';

const _twoDisplays = [
  RemoteDisplay(
    id: 1,
    name: 'Display 1',
    width: 1920,
    height: 1080,
    primary: true,
  ),
  RemoteDisplay(id: 2, name: 'Display 2', width: 1440, height: 900),
];

Future<(FakeRemoteSession, FakeWindowControls)> pumpPage(
  WidgetTester tester, {
  List<RemoteDisplay>? displays,
  TabState? tab,
  Size size = const Size(1000, 600),
}) async {
  final s = FakeRemoteSession(displays: displays);
  await giveFrame(tester, s);
  final controls = FakeWindowControls();
  await pumpSession(
    tester,
    SessionPage(session: s),
    controls: controls,
    tab: tab,
    size: size,
  );
  return (s, controls);
}

void main() {
  testWidgets(
    'the toolbar is visible when the session opens and offers every action',
    (tester) async {
      await pumpPage(tester);
      for (final icon in [
        Icons.fit_screen_outlined,
        Icons.speed_rounded,
        Icons.visibility_outlined,
        Icons.content_paste_rounded,
        Icons.folder_open_rounded,
        Icons.chat_bubble_outline_rounded,
        Icons.fullscreen_rounded,
        Icons.info_outline_rounded,
        Icons.more_horiz_rounded,
        Icons.power_settings_new_rounded,
      ]) {
        expect(find.byIcon(icon), findsOneWidget, reason: '$icon');
      }
      // One display: no display switcher.
      expect(find.byIcon(Icons.desktop_windows_outlined), findsNothing);
    },
  );

  testWidgets(
    'the toolbar hides after the first seconds and returns when pinned',
    (tester) async {
      await pumpPage(tester);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      final toolbarFade = find
          .ancestor(of: find.byType(SessionToolbar), matching: find.byType(AnimatedOpacity))
          .first;
      expect(tester.widget<AnimatedOpacity>(toolbarFade).opacity, 0);
      SessionViewState.of(
        (tester.widget<SessionPage>(find.byType(SessionPage))).session,
      ).toolbarPinned = true;
      await tester.pumpAndSettle();
      expect(tester.widget<AnimatedOpacity>(toolbarFade).opacity, 1);
    },
  );

  testWidgets('view-only button toggles the session flag', (tester) async {
    final (s, _) = await pumpPage(tester);
    await tester.tap(find.byIcon(Icons.visibility_outlined));
    await tester.pump();
    expect(s.viewOnly, isTrue);
    expect(s.log, contains('viewOnly true'));
    await tester.pump();
    final button = find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.visibility_rounded),
    );
    await tester.tap(button);
    await tester.pump();
    expect(s.viewOnly, isFalse);
  });

  testWidgets('the rarely used actions are in the more menu, not on the bar', (tester) async {
    await pumpPage(tester);
    expect(find.byIcon(Icons.keyboard_outlined), findsNothing);
    expect(find.byIcon(Icons.security_rounded), findsNothing);

    await openToolbarMore(tester);
    expect(find.text('Keyboard mode'), findsOneWidget);
    expect(find.text('Send Ctrl+Alt+Del'), findsOneWidget);
    expect(find.text('Hide toolbar'), findsOneWidget);
    // Keeping the toolbar out is a button of the bar now.
    expect(find.text('Keep toolbar visible'), findsNothing);
    // This session has no assistance interface: no recording and no power.
    expect(find.text('Record session'), findsNothing);
    expect(find.text('Remote power'), findsNothing);
  });

  testWidgets('Ctrl+Alt+Del in the more menu sends the combination and says so', (tester) async {
    final (s, _) = await pumpPage(tester);
    await chooseFromToolbarMore(tester, 'Send Ctrl+Alt+Del');
    expect(s.log, contains('ctrlAltDel'));
    expect(find.text('Ctrl+Alt+Del sent'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('the pin button keeps the toolbar visible, and a second press lets it tuck away', (
    tester,
  ) async {
    final (s, _) = await pumpPage(tester);
    final view = SessionViewState.of(s);
    expect(view.toolbarPinned, isFalse);
    final pin = find.byKey(const ValueKey('session-toolbar-pin'));
    expect(
      find.descendant(of: pin, matching: find.byIcon(Icons.push_pin_outlined)),
      findsOneWidget,
    );

    await tester.tap(pin);
    await tester.pump();
    expect(view.toolbarPinned, isTrue);
    // It says that it is on, and what a press does now.
    expect(find.descendant(of: pin, matching: find.byIcon(Icons.push_pin_rounded)), findsOneWidget);
    expect(find.byTooltip('Hide toolbar automatically'), findsOneWidget);

    await tester.tap(pin);
    await tester.pump();
    expect(view.toolbarPinned, isFalse);
    expect(find.byTooltip('Keep toolbar visible'), findsOneWidget);
  });

  testWidgets('display menu lists the displays and switches', (tester) async {
    final (s, _) = await pumpPage(tester, displays: _twoDisplays);
    await tester.tap(find.byIcon(Icons.desktop_windows_outlined));
    await tester.pumpAndSettle();
    expect(find.text('Display 1'), findsOneWidget);
    expect(find.text('1920×1080'), findsOneWidget);
    expect(find.text('Primary'), findsOneWidget);
    expect(find.text('1440×900'), findsOneWidget);
    await tester.tap(find.text('Display 2'));
    await tester.pumpAndSettle();
    expect(s.log, contains('select 2'));
    expect(s.activeDisplayId, 2);
  });

  testWidgets('display mode menu changes the scale mode of the session view', (
    tester,
  ) async {
    final (s, _) = await pumpPage(tester);
    final view = SessionViewState.of(s);
    expect(view.scaleMode, VideoScaleMode.fit);
    await tester.tap(find.byIcon(Icons.fit_screen_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Original size'));
    await tester.pumpAndSettle();
    expect(view.scaleMode, VideoScaleMode.original);
    expect(find.byIcon(Icons.crop_free_rounded), findsOneWidget);
    await tester.tap(find.byIcon(Icons.crop_free_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stretch to window'));
    await tester.pumpAndSettle();
    expect(view.scaleMode, VideoScaleMode.stretch);
  });

  testWidgets('quality menu applies a preset', (tester) async {
    final (s, _) = await pumpPage(tester);
    await tester.tap(find.byIcon(Icons.speed_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Speed first'));
    await tester.pumpAndSettle();
    expect(s.log, contains('quality speed'));
    expect(s.quality, QualityPreset.speed);
  });

  testWidgets('quality menu custom sliders set fps and bitrate', (
    tester,
  ) async {
    final (s, _) = await pumpPage(tester);
    await tester.tap(find.byIcon(Icons.speed_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Frame rate: 30 fps'), findsOneWidget);
    await tester.drag(find.byType(Slider).first, const Offset(60, 0));
    await tester.pumpAndSettle();
    expect(s.quality.kind, QualityKind.custom);
    expect(s.quality.fps, greaterThan(30));
  });

  testWidgets('keyboard mode menu switches between mapped and translate', (
    tester,
  ) async {
    final (s, _) = await pumpPage(tester);
    expect(s.keyboardMode, KeyboardMode.mapped);
    await chooseFromToolbarMore(tester, 'Keyboard mode');
    await tester.pumpAndSettle();
    expect(
      find.text('Sends physical keys. Best for shortcuts and games.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Translate characters'));
    await tester.pumpAndSettle();
    expect(s.log, contains('keyboardMode translate'));
    expect(s.keyboardMode, KeyboardMode.translate);
  });

  testWidgets('clipboard button toggles synchronisation', (tester) async {
    final (s, _) = await pumpPage(tester);
    expect(s.clipboard.enabled, isTrue);
    await tester.tap(find.byIcon(Icons.content_paste_rounded));
    await tester.pump();
    expect(s.clipboard.enabled, isFalse);
  });

  testWidgets('files and chat buttons open and close their panels', (
    tester,
  ) async {
    ignorePanelOverflow();
    final (s, _) = await pumpPage(tester);
    expect(find.byType(FileManagerPanel), findsNothing);
    await tester.tap(find.byIcon(Icons.folder_open_rounded).first);
    await tester.pumpAndSettle();
    expect(find.byType(FileManagerPanel), findsOneWidget);
    await tester.tap(find.byIcon(Icons.chat_bubble_outline_rounded).first);
    await tester.pumpAndSettle();
    expect(find.byType(ChatPanel), findsOneWidget);
    // The panel header has its own close button.
    await tester.tap(find.byTooltip('Close panel').last);
    await tester.pumpAndSettle();
    expect(find.byType(ChatPanel), findsNothing);
    expect(SessionViewState.of(s).chatOpen, isFalse);
    expect(SessionViewState.of(s).filesOpen, isTrue);
  });

  testWidgets('a panel can be resized by dragging its splitter', (
    tester,
  ) async {
    ignorePanelOverflow();
    final (s, _) = await pumpPage(tester);
    final view = SessionViewState.of(s);
    view.chatOpen = true;
    await tester.pumpAndSettle();
    final before = view.chatWidth;
    final splitter = find.bySemanticsLabel('Resize panel');
    expect(splitter, findsOneWidget);
    await tester.drag(splitter, const Offset(-40, 0));
    await tester.pumpAndSettle();
    expect(view.chatWidth, greaterThan(before));
  });

  testWidgets(
    'chat messages that arrive while the panel is closed show a badge',
    (tester) async {
      final (s, _) = await pumpPage(tester);
      s.chat.receive('hello');
      s.chat.receive('are you there?');
      await tester.pump();
      await tester.pump();
      expect(find.text('2'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.chat_bubble_outline_rounded).first);
      await tester.pumpAndSettle();
      expect(find.text('2'), findsNothing);
    },
  );

  testWidgets('full screen button asks the window', (tester) async {
    final (_, controls) = await pumpPage(tester);
    await tester.tap(find.byIcon(Icons.fullscreen_rounded));
    await tester.pumpAndSettle();
    expect(controls.fullscreenValue.value, isTrue);
    expect(find.byIcon(Icons.fullscreen_exit_rounded), findsOneWidget);
  });

  testWidgets('info menu shows the numbers and the security code', (
    tester,
  ) async {
    await pumpPage(tester);
    await tester.tap(find.byIcon(Icons.info_outline_rounded));
    await tester.pumpAndSettle();
    expect(find.text('A1-B2-C3'), findsOneWidget);
    expect(find.text('18 ms'), findsWidgets);
    expect(find.text('VP9'), findsOneWidget);
    expect(find.text('Direct'), findsWidgets);
  });

  testWidgets('disconnect closes the session and the tab', (tester) async {
    final s = FakeRemoteSession();
    await giveFrame(tester, s);
    final tab = TabState(id: 'tab-1', kind: TabKind.session, session: s);
    final controls = FakeWindowControls();
    await pumpSession(
      tester,
      SessionPage(session: s),
      controls: controls,
      tab: tab,
    );
    await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
    await tester.pumpAndSettle();
    expect(s.log, contains('close'));
    expect(controls.closedTabs, ['tab-1']);
  });

  testWidgets('disconnect asks first while a transfer is running', (
    tester,
  ) async {
    final s = FakeRemoteSession();
    await giveFrame(tester, s);
    (s.files as FakeFiles).jobs0 = const [
      TransferJob(
        id: 'j1',
        direction: TransferDirection.upload,
        source: 'a',
        target: 'b',
        totalBytes: 100,
        doneBytes: 10,
        state: TransferState.running,
      ),
    ];
    await pumpSession(
      tester,
      SessionPage(session: s),
      controls: FakeWindowControls(),
    );
    await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Disconnect now?'), findsOneWidget);
    expect(
      find.textContaining('A file transfer is still running'),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(s.log, isNot(contains('close')));
    await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Disconnect'));
    await tester.pumpAndSettle();
    expect(s.log, contains('close'));
  });

  testWidgets(
    'presentation state survives rebuilding the page, as when a tab moves to another window',
    (tester) async {
      ignorePanelOverflow();
      final (s, controls) = await pumpPage(tester);
      final view = SessionViewState.of(s);
      view.scaleMode = VideoScaleMode.stretch;
      view.chatOpen = true;
      view.chatWidth = 400;
      await tester.pumpAndSettle();
      // A new page widget for the same session, like the one a second window builds.
      await pumpSession(
        tester,
        SessionPage(key: UniqueKey(), session: s),
        controls: controls,
      );
      await tester.pumpAndSettle();
      expect(find.byType(ChatPanel), findsOneWidget);
      expect(SessionViewState.of(s).scaleMode, VideoScaleMode.stretch);
      expect(tester.getSize(find.byType(ChatPanel)).width, 400);
    },
  );

  testWidgets('the toolbar fits a 640 pixel wide window', (tester) async {
    await pumpPage(tester, size: const Size(640, 420), displays: _twoDisplays);
    expect(tester.takeException(), isNull);
    final right = tester.getTopRight(find.byIcon(Icons.power_settings_new_rounded)).dx;
    final left = tester.getTopLeft(find.byIcon(Icons.desktop_windows_outlined)).dx;
    expect(left, greaterThanOrEqualTo(0));
    expect(right, lessThanOrEqualTo(640));
  });

  testWidgets('works in Chinese and in dark mode without layout errors', (
    tester,
  ) async {
    final s = FakeRemoteSession(displays: _twoDisplays);
    await giveFrame(tester, s);
    await pumpSession(
      tester,
      SessionPage(session: s),
      controls: FakeWindowControls(),
      brightness: Brightness.dark,
      locale: const Locale('zh'),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.byIcon(Icons.desktop_windows_outlined));
    await tester.pumpAndSettle();
    expect(find.text('Display 2'), findsOneWidget);
    expect(find.text('1440×900'), findsOneWidget);
    expect(find.text('主屏'), findsOneWidget);
  });
}
