import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart' show WorkspaceApp;

import '../session_app_view.dart';
import 'app_window_choice.dart';

/// Asks which windows of [app] to open, for the `chooseWindows` of [SessionAppView.open]:
/// every way of opening a remote app asks the same question the same way. Null is the
/// answer of a person who gave up, and the app is not opened.
Future<RemoteAppOpenChoice?> askWhichWindows(
  BuildContext context,
  WorkspaceApp app,
  RemoteAppOpenPlan plan,
) => showRemoteAppWindowPicker(
  context,
  appName: app.name,
  appIcon: app.iconPng,
  windows: plan.windows,
  canOpenNewWindow: plan.canOpenNewWindow,
);

/// The answer where nobody can be asked (there is no window to ask in): the window that is
/// in front, which is what the question starts with.
RemoteAppOpenChoice frontWindowChoice(RemoteAppOpenPlan plan) {
  final windows = plan.windows;
  if (windows.isEmpty) return const RemoteAppOpenChoice.windows([]);
  final front = windows.firstWhere((window) => window.frontmost, orElse: () => windows.first);
  return RemoteAppOpenChoice.windows([front.windowId]);
}
