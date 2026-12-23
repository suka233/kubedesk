import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/windowing/window_chrome.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/window_shell.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

/// Pumps [WindowShell] for [window] in an app with the KubeDesk theme.
Future<void> pumpShell(
  WidgetTester tester,
  Workspace ws,
  WindowState window, {
  TabBarPosition position = TabBarPosition.top,
  Size size = const Size(1000, 600),
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
  TabContentBuilder? tabBuilder,
  ControlNoteBuilder? controlNoteBuilder,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: brightness == Brightness.light ? KdTheme.light() : KdTheme.dark(),
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: WindowScope(
        controls: window.controls,
        child: WindowShell(
          workspace: ws,
          window: window,
          tabBarPosition: position,
          tabBuilder: tabBuilder ?? (context, tab) => Center(child: Text('content ${tab.id}')),
          controlNoteBuilder: controlNoteBuilder,
        ),
      ),
    ),
  );
  await tester.pump();
}

/// Chrome for tests that need the same numbers as the real macOS runner.
const macChrome = WindowCapabilities(
  platform: 'macos',
  multiView: true,
  ghost: true,
  chromeHeight: 40,
  leadingInset: 78,
);
