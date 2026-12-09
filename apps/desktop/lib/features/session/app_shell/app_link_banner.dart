import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../windowing/window_controls.dart';
import '../../../windowing/workspace.dart';
import 'app_link_launcher.dart';

/// What the main window says when an app that was opened from a shortcut or a
/// notification could not be opened: which app on which computer, why, and the two
/// things to do about it. It is also where the main window lends the launcher the
/// context its connection dialogs are shown in.
///
/// It takes no room while there is nothing to say, and only the main window has it.
class AppLinkBanner extends StatefulWidget {
  const AppLinkBanner({super.key, this.launcher, this.isMain});

  /// The launcher to follow; the one of the process where none is given.
  final AppLinkLauncher? launcher;

  /// Whether this is the main window; worked out from the window it is in where null.
  final bool? isMain;

  @override
  State<AppLinkBanner> createState() => _AppLinkBannerState();
}

class _AppLinkBannerState extends State<AppLinkBanner> {
  AppLinkLauncher? _launcher;
  bool _main = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final launcher = widget.launcher ?? AppLinkLauncher.instance;
    final main = widget.isMain ?? _isMainWindow(context);
    if (!identical(launcher, _launcher) || main != _main) {
      _detach();
      _launcher = launcher;
      _main = main;
      if (main) launcher?.mainContext = _lend;
    }
  }

  static bool _isMainWindow(BuildContext context) {
    final controls = WindowScope.of(context);
    try {
      return controls.viewId == Workspace.instance.mainWindow.viewId;
    } on Object {
      return false;
    }
  }

  BuildContext? _lend() => mounted ? context : null;

  void _detach() {
    final launcher = _launcher;
    if (launcher != null && _main && launcher.mainContext == _lend) launcher.mainContext = null;
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final launcher = _launcher;
    if (launcher == null || !_main) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: launcher,
      builder: (context, _) {
        final failure = launcher.failure;
        if (failure == null) return const SizedBox.shrink();
        final l = context.l10n;
        final reason = launcher.failureText(l, failure);
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            KdTokens.s16,
            KdTokens.s12,
            KdTokens.s16,
            KdTokens.s4,
          ),
          child: KdBanner(
            key: const ValueKey('app-link-failed'),
            tone: KdTone.danger,
            title: l.appViewStartFailed(l.appShortcutName(failure.appName, failure.deviceName)),
            message: l.appLinkFailedMessage(reason),
            actions: [
              FilledButton(
                key: const ValueKey('app-link-retry'),
                onPressed: launcher.retryFailure,
                child: Text(l.actionRetry),
              ),
              OutlinedButton(
                key: const ValueKey('app-link-dismiss'),
                onPressed: launcher.dismissFailure,
                child: Text(l.actionClose),
              ),
            ],
          ),
        );
      },
    );
  }
}
