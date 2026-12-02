import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/workspace/workspace_controller.dart';
import 'package:kubedesk_mobile/features/workspace/workspace_switcher.dart';

import 'harness.dart';
import 'workspace_fakes.dart';

/// A phone screen as the page would report it.
const portraitScreen = WorkspaceScreen(
  width: 1170,
  height: 2200,
  scale: 3,
  orientation: WorkspaceOrientation.portrait,
);

/// What the session lets the phone do, switchable while a test runs.
class Grants extends ChangeNotifier {
  bool _input = true;
  bool _clipboard = true;

  bool get input => _input;
  bool get clipboard => _clipboard;

  set input(bool value) {
    _input = value;
    notifyListeners();
  }

  set clipboard(bool value) {
    _clipboard = value;
    notifyListeners();
  }
}

/// A controller on a spied mock session, and the answers of the pages opened
/// over it.
class SwitcherRig {
  SwitcherRig(this.session) {
    controller = WorkspaceController(
      workspace: session.workspace!,
      inputAllowed: () => grants.input,
      clipboardAllowed: () => grants.clipboard,
      permissions: grants,
    );
  }

  final SpySession session;
  final Grants grants = Grants();
  late final WorkspaceController controller;

  /// What each opening of the page completed with.
  final List<WorkspaceResult?> results = [];

  SpyWorkspace get spy => session.spy!;
}

/// Shows the switcher over a page with an "open" button (so that choosing a
/// window can pop it) and opens it.
Future<SwitcherRig> pumpSwitcher(
  WidgetTester tester, {
  SpySession? session,
  Size size = kPhone,
  double textScale = 1,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
  WorkspaceCatalog Function(WorkspaceCatalog)? reshape,
  bool open = true,
}) async {
  final rig = SwitcherRig(session ?? SpySession());
  addTearDown(() async {
    rig.controller.dispose();
    await rig.session.close();
  });
  rig.spy.reshape = reshape;
  await pumpMobileApp(
    tester,
    Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () async =>
                rig.results.add(await showWorkspaceSwitcher(context, rig.controller)),
            child: const Text('open-switcher'),
          ),
        ),
      ),
    ),
    size: size,
    textScale: textScale,
    settings: settings,
  );
  if (open) {
    await tester.tap(find.text('open-switcher'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // The list arrives on the first frame after the page is built.
    await tester.pump(const Duration(milliseconds: 50));
  }
  return rig;
}
