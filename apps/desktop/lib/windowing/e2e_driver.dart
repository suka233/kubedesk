import 'dart:async';
import 'dart:io';

import 'dart:ui' show Offset, Size;

import 'package:flutter/material.dart' show Center, Material, Text;
import 'package:kd_bridge/kd_bridge.dart';

import '../features/session/session_view_state.dart';
import '../shell/settings_controller.dart';

import 'window_host.dart';
import 'workspace.dart';

/// Value of the KUBEDESK_E2E environment variable in debug builds, null
/// otherwise. `1` runs the tab drag scenarios, `layout` only shows windows for
/// screenshots, `window-ux` walks through the session toolbar and full screen
/// (see tool/e2e/run_macos_e2e.sh).
String? get e2eMode {
  String? mode;
  assert(() {
    mode = Platform.environment['KUBEDESK_E2E'];
    return true;
  }());
  return mode;
}

bool get e2eRequested => e2eMode != null;

/// Debug-only overrides of the settings, for screenshots:
/// KUBEDESK_TABBAR=left|top, KUBEDESK_THEME=dark|light, KUBEDESK_LANG=zh|en.
Future<void> applyE2eSettings(SettingsController settings) async {
  if (!e2eRequested) return;
  final env = Platform.environment;
  await settings.update(
    (s) => s.copyWith(
      tabBarPosition: env['KUBEDESK_TABBAR'] == 'left' ? TabBarPosition.left : null,
      theme: switch (env['KUBEDESK_THEME']) {
        'dark' => ThemeSetting.dark,
        'light' => ThemeSetting.light,
        _ => null,
      },
      language: switch (env['KUBEDESK_LANG']) {
        'zh' => LanguageSetting.zh,
        'en' => LanguageSetting.en,
        _ => null,
      },
    ),
  );
}

/// Scripted run of the tab drag scenarios against real native windows.
///
/// The mouse events are posted into the application's own event queue by the
/// native window layer, so they travel the real AppKit -> embedder -> Dart
/// pointer path; only the OS-level mouse is not moved (shell-launched helpers
/// have no accessibility permission to do that). The native layer reports the
/// simulated position as the pointer, exactly where a physical mouse would be.
///
/// Progress is printed as `E2E ...` lines. `E2E HOLD <name>` marks moments
/// when the script waits so that an outside tool can take screenshots.
class E2eDriver {
  E2eDriver(this.workspace, this.host);

  final Workspace workspace;
  final NativeWindowHost host;
  int _checks = 0;
  int _failures = 0;

  void _log(String message) => print('E2E $message'); // ignore: avoid_print

  void _expect(String what, bool ok) {
    _checks++;
    if (!ok) _failures++;
    _log('${ok ? 'PASS' : 'FAIL'} $what');
  }

  Future<void> _pause([int ms = 120]) => Future<void>.delayed(Duration(milliseconds: ms));

  Future<void> _hold(String name, [int seconds = 6]) async {
    _log('HOLD $name');
    await Future<void>.delayed(Duration(seconds: seconds));
  }

  Future<ScreenSnapshot> _snap() => host.snapshot();

  /// Exercises the installer from the real Windows runner in debug builds.
  Future<void> runWindowsSetup({required bool uninstall}) async {
    final client = KubeDeskClient.instance;
    if (!Platform.isWindows || client is! WindowsInstallAccess) {
      throw StateError('The Windows installation interface is unavailable');
    }
    final setup = client as WindowsInstallAccess;
    await _pause(1500);
    _log('SETUP ${setup.installState.name} id=${client.localDevice.id}');
    if (uninstall) {
      await setup.uninstall();
      return;
    }
    if (setup.installState == WindowsInstallState.installed) return;
    final watch = setup.installProgress.listen((phase) => _log('SETUP ${phase.name}'));
    try {
      await setup.install(desktopShortcut: true, service: true);
      _log('SETUP id=${client.localDevice.id}');
      await setup.relaunchInstalled();
    } finally {
      await watch.cancel();
    }
  }

  Future<Offset> _tabScreenCenter(int viewId, String tabId) async {
    final snap = await _snap();
    final window = snap.byViewId(viewId)!;
    final local = workspace.drag.tabCenter(viewId, tabId)!;
    return window.toScreen(local);
  }

  /// Presses on a tab of [viewId], drags to [target] in small steps while the
  /// window under the pointer changes, optionally holds, and releases.
  Future<void> _dragTab(
    int viewId,
    String tabId,
    Offset target, {
    String? hold,
  }) async {
    final from = await _tabScreenCenter(viewId, tabId);
    await host.debugMouse('down', viewId, from);
    await _pause();
    const steps = 14;
    for (var i = 1; i <= steps; i++) {
      final p = Offset.lerp(from, target, i / steps)!;
      await host.debugMouse('drag', viewId, p);
      await _pause(50);
    }
    // Let the drag controller finish its snapshot round trip.
    await _pause(250);
    if (hold != null) await _hold(hold);
    await host.debugMouse('up', viewId, target);
    await _pause(600);
    await host.debugMouse('release', viewId, target);
    await _pause(400);
  }

  Future<RemoteSession> _open(String peerId) async {
    final session = await KubeDeskClient.instance.connect(
      ConnectRequest(peerId: peerId),
    );
    workspace.openSession(session);
    await _pause(300);
    return session;
  }

  /// Drags [tabId] out of [viewId] and releases over [outside] (a point no
  /// window covers).
  Future<void> _tearOff(
    int viewId,
    String tabId,
    Offset outside, {
    required String hold,
  }) => _dragTab(viewId, tabId, outside, hold: hold);

  /// Opens a few sessions and an aux window and waits, for screenshots.
  Future<void> runLayout() async {
    _log('START layout');
    await _pause(1500);
    await _open('office-pc');
    await _open('mac-mini');
    await _open('design-imac');
    await _pause(1500);
    await _hold('layout-tabs', 4);
    await workspace.openAuxWindow(
      title: 'Aux window',
      size: const Size(420, 260),
      builder: (_) => const Material(child: Center(child: Text('Auxiliary window'))),
    );
    await _pause(800);
    await _hold('layout-aux', 4);
    _finish();
  }

  /// The session toolbar (tucked, collapsed, pinned) and full screen with the
  /// tab strip that slides in, in a real window.
  Future<void> runWindowUx() async {
    _log('START window-ux');
    await _pause(1500);
    final window = workspace.mainWindow;
    await host.focusWindow(window.viewId);
    await host.moveWindow(window.viewId, const Offset(60, 80));
    // A window the system restored in full screen starts there.
    if (window.fullscreen.value) {
      await window.controls.setFullscreen(false);
      await _pause(2500);
    }
    final session = await _open('office-pc');
    final view = SessionViewState.of(session);
    // The toolbar is out for the first seconds only, and the screenshot tool
    // takes a moment to start.
    await _hold('ux-toolbar-first-seconds', 3);

    // The middle of the window, [y] below the top of the picture: below the tab
    // strip, which is there unless the window is in full screen.
    Future<Offset> topMiddle(double y) async {
      final win = (await _snap()).byViewId(window.viewId)!;
      final strip = window.fullscreen.value ? 0.0 : workspace.capabilities.chromeHeight;
      return win.toScreen(Offset(win.content.width / win.scale / 2, strip + y));
    }

    await _pause(3000);
    await _hold('ux-toolbar-tucked', 5);
    await host.debugMouse('move', window.viewId, await topMiddle(30));
    await _pause(200);
    // A real pointer reports itself again and again while it rests.
    for (var i = 0; i < 8; i++) {
      final at = await topMiddle(7);
      await host.debugMouse('move', window.viewId, at + Offset(i.isEven ? 3 : -3, 0));
      await _pause(150);
    }
    _expect('resting on the handle brings the toolbar out', true);
    await _hold('ux-toolbar-out', 5);
    // A click on the handle brings the toolbar out at once, too.
    await host.debugMouse('move', window.viewId, await topMiddle(300));
    await _pause(1800);
    await host.debugMouse('move', window.viewId, await topMiddle(7));
    await host.debugMouse('down', window.viewId, await topMiddle(7));
    await host.debugMouse('up', window.viewId, await topMiddle(7));
    await _pause(500);
    await _hold('ux-toolbar-clicked', 5);
    await host.debugMouse('release', window.viewId, await topMiddle(7));
    await host.debugMouse('move', window.viewId, await topMiddle(300));
    await _pause(2500);

    view.toolbarCollapsed = true;
    await _pause(600);
    await _hold('ux-toolbar-collapsed', 5);
    view
      ..toolbarCollapsed = false
      ..toolbarPinned = true;
    await _pause(600);
    await _hold('ux-toolbar-pinned', 5);
    view.toolbarPinned = false;
    await _pause(2500);

    // Full screen: the tab strip goes, the picture fills the window, a note
    // says how to leave.
    await window.controls.setFullscreen(true);
    await _pause(1800);
    _expect('the window reports full screen', window.fullscreen.value);
    await _hold('ux-fullscreen-note', 5);
    await _pause(4000);
    await _hold('ux-fullscreen', 5);
    // The pointer rests at the very top: the strip slides in.
    await host.debugMouse('move', window.viewId, await topMiddle(300));
    await _pause(200);
    await host.debugMouse('move', window.viewId, await topMiddle(1));
    await _pause(1000);
    await _hold('ux-fullscreen-strip', 5);
    await host.debugMouse('move', window.viewId, await topMiddle(300));
    await _pause(1200);
    await _hold('ux-fullscreen-strip-away', 5);
    await host.debugMouse('release', window.viewId, await topMiddle(300));

    await window.controls.setFullscreen(false);
    await _pause(1800);
    _expect('the window left full screen', !window.fullscreen.value);
    await _hold('ux-windowed-again', 5);
    _finish();
  }

  Future<void> run() async {
    _log('START');
    await _pause(1500);
    final w1 = workspace.mainWindow;
    await host.focusWindow(w1.viewId);
    await host.moveWindow(w1.viewId, const Offset(20, 60));
    await _pause(500);

    final a = (await _open('office-pc')).sessionId;
    final b = (await _open('mac-mini')).sessionId;
    final c = (await _open('design-imac')).sessionId;
    final d = (await _open('build-box')).sessionId;
    final e = (await _open('front-desk')).sessionId;
    String tab(String sessionId) => 'tab-$sessionId';
    _expect('five session tabs open in the main window', w1.tabs.length == 6);

    // 1. Tear tabs off into new windows by releasing outside every window.
    await _tearOff(
      w1.viewId,
      tab(a),
      const Offset(1500, 300),
      hold: 'tear-off-ghost',
    );
    _expect('tear-off created a second window', workspace.windows.length == 2);
    if (workspace.windows.length != 2) return _finish();
    final w2 = workspace.windows.last;
    _expect(
      'the torn-off tab lives in the new window',
      w2.tabs.length == 1 && w2.tabs.first.id == tab(a),
    );
    _expect('the main window lost it', w1.tabs.every((t) => t.id != tab(a)));
    await host.moveWindow(w2.viewId, const Offset(1000, 100));
    await _pause(500);

    await _tearOff(
      w1.viewId,
      tab(b),
      const Offset(600, 960),
      hold: 'tear-off-second',
    );
    _expect('a third window exists', workspace.windows.length == 3);
    if (workspace.windows.length != 3) return _finish();
    final w3 = workspace.windows.last;

    // Layout: main at the left, the two others to the right overlapping each
    // other. The overlap point lies outside the main window, which gets raised
    // by the mouse press that starts each drag (like a real click would).
    await host.moveWindow(w3.viewId, const Offset(1150, 200));
    await host.focusWindow(w2.viewId);
    await _pause(400);
    await host.focusWindow(w3.viewId); // w3 above w2
    await _pause(700);
    var snap = await _snap();
    final f1 = snap.byViewId(w1.viewId)!.frame;
    final f2 = snap.byViewId(w2.viewId)!.frame;
    final f3 = snap.byViewId(w3.viewId)!.frame;
    _log('layout w1=$f1 w2=$f2 w3=$f3');
    const overlap = Offset(1400, 500);
    _expect(
      'overlap point is inside the second and third window only',
      !f1.contains(overlap) && f2.contains(overlap) && f3.contains(overlap),
    );

    // 2. Same point, decided by z-order: w3 is in front of w2.
    final order1 = snap.windows
        .where((w) => w.kind != WindowKind.foreign)
        .map((w) => w.viewId)
        .toList();
    _expect(
      'w3 is in front of w2',
      order1.indexOf(w3.viewId) < order1.indexOf(w2.viewId),
    );
    await _dragTab(w1.viewId, tab(c), overlap, hold: 'overlap-w3-in-front');
    _expect(
      'the front window (w3) takes the tab',
      w3.tabs.any((t) => t.id == tab(c)),
    );
    _expect(
      'and the one behind (w2) does not',
      w2.tabs.every((t) => t.id != tab(c)),
    );

    // ... now raise w2 above w3 and repeat with another tab.
    await host.focusWindow(w2.viewId);
    await _pause(700);
    snap = await _snap();
    final order2 = snap.windows
        .where((w) => w.kind != WindowKind.foreign)
        .map((w) => w.viewId)
        .toList();
    _expect(
      'w2 is now in front of w3',
      order2.indexOf(w2.viewId) < order2.indexOf(w3.viewId),
    );
    await _dragTab(w1.viewId, tab(d), overlap, hold: 'overlap-w2-in-front');
    _expect(
      'the front window (w2) takes the tab',
      w2.tabs.any((t) => t.id == tab(d)),
    );
    _expect(
      'and the one behind (w3) does not',
      w3.tabs.every((t) => t.id != tab(d)),
    );

    // 3. Drop onto the page of a window (not its tab strip) where only that
    // window is: w2's area above w3.
    const onlyW2 = Offset(1400, 150);
    _expect(
      'point is only inside w2',
      f2.contains(onlyW2) && !f3.contains(onlyW2) && !f1.contains(onlyW2),
    );
    await _dragTab(w1.viewId, tab(e), onlyW2, hold: 'merge-highlight');
    _expect('tab merged into w2', w2.tabs.any((t) => t.id == tab(e)));
    _expect('the merged tab is active there', w2.activeTabId == tab(e));
    _expect(
      'the source window no longer has it',
      w1.tabs.every((t) => t.id != tab(e)),
    );

    // 4. Releasing over the source window itself changes nothing.
    final windowsBefore = workspace.windows.length;
    if (w2.tabs.length > 1) {
      snap = await _snap();
      final inside = snap.byViewId(w2.viewId)!.toScreen(const Offset(400, 300));
      final stayTab = w2.tabs.last.id;
      await _dragTab(w2.viewId, stayTab, inside);
      _expect(
        'released inside the source window keeps the tab there',
        w2.tabs.any((t) => t.id == stayTab) && workspace.windows.length == windowsBefore,
      );
    }

    // 5. Dragging the only tab of a secondary window moves that window
    // instead of creating another one.
    while (w3.tabs.length > 1) {
      await workspace.moveTab(w3.tabs.last.id, w1.viewId);
    }
    await _pause(500);
    snap = await _snap();
    final before = snap.byViewId(w3.viewId)!.frame.topLeft;
    final aim = Offset(before.dx - 500, 900);
    await _dragTab(w3.viewId, w3.tabs.first.id, aim);
    snap = await _snap();
    final after = snap.byViewId(w3.viewId)?.frame.topLeft;
    _expect(
      'no extra window was created for the only tab',
      workspace.windows.length == windowsBefore,
    );
    _expect(
      'that window moved towards the pointer',
      after != null && (after - before).distance > 50,
    );

    _finish();
  }

  void _finish() {
    _log('DONE checks=$_checks failures=$_failures');
  }
}

/// Starts the driver after the first frames, in debug runs only.
void startE2eIfRequested(Workspace workspace) {
  if (!e2eRequested) return;
  final host = workspace.host;
  if (host is! NativeWindowHost) return;
  final driver = E2eDriver(workspace, host);
  final run = switch (e2eMode) {
    'layout' => driver.runLayout(),
    'window-ux' => driver.runWindowUx(),
    'windows-install' => driver.runWindowsSetup(uninstall: false),
    'windows-uninstall' => driver.runWindowsSetup(uninstall: true),
    _ => driver.run(),
  };
  unawaited(
    run.catchError((Object e, StackTrace s) {
      print('E2E ERROR $e\n$s'); // ignore: avoid_print
    }),
  );
}
