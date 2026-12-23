import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../l10n/l10n.dart';
import '../windowing/title_bar.dart';
import '../windowing/window_chrome.dart';
import '../windowing/workspace.dart';
import 'kd_app.dart';

/// Waits for the local start-up. Shows nothing while it runs, [ready] once it
/// is done, and a short error page with a retry button when it failed.
///
/// It stands where `runWidget` expects a root: what it builds is a view
/// collection.
class StartupGate extends StatefulWidget {
  const StartupGate({super.key, required this.initial, required this.retry, required this.ready});

  /// The start-up that began before the first frame.
  final Future<void> initial;

  /// Starts the start-up again after a failure.
  final Future<void> Function() retry;

  final WidgetBuilder ready;

  @override
  State<StartupGate> createState() => _StartupGateState();
}

class _StartupGateState extends State<StartupGate> {
  late Future<void> _startup = widget.initial;

  void _retry() {
    final attempt = widget.retry()..ignore();
    setState(() {
      _startup = attempt;
    });
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: _startup,
    builder: (context, snapshot) {
      // A new future keeps the previous error until it completes, so the page
      // stays while the retry runs.
      if (snapshot.hasError) {
        return ViewCollection(
          views: [
            for (final view in WidgetsBinding.instance.platformDispatcher.views)
              View(
                key: ValueKey('startup-failed-${view.viewId}'),
                view: view,
                child: KdApp(
                  home: StartupFailedPage(
                    retrying: snapshot.connectionState != ConnectionState.done,
                    onRetry: _retry,
                  ),
                ),
              ),
          ],
        );
      }
      if (snapshot.connectionState != ConnectionState.done) {
        return const ViewCollection(views: []);
      }
      return widget.ready(context);
    },
  );
}

/// What the app shows when its local start-up failed.
class StartupFailedPage extends StatelessWidget {
  const StartupFailedPage({super.key, required this.retrying, required this.onRetry});

  /// A retry is running; the button waits for it.
  final bool retrying;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final page = KdEmptyState(
      icon: Icons.error_outline_rounded,
      title: l.startupFailedTitle,
      message: l.startupFailedBody,
      action: FilledButton(
        key: const ValueKey('startup-retry'),
        onPressed: retrying ? null : onRetry,
        child: retrying
            ? const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Text(l.actionRetry),
      ),
    );
    return Scaffold(
      backgroundColor: context.kd.canvas,
      body: defaultTargetPlatform == TargetPlatform.windows ? _titled(context, page) : page,
    );
  }

  /// The window has no other title bar on Windows.
  Widget _titled(BuildContext context, Widget page) {
    final host = Workspace.instance.host;
    return TitleBarScope(
      key: ObjectKey(host),
      host: host,
      viewId: View.of(context).viewId,
      enabled: true,
      child: Column(
        children: [
          const SizedBox(
            height: kCaptionHeight,
            child: TitleBarPart.caption(
              child: Align(alignment: Alignment.centerRight, child: WindowButtons()),
            ),
          ),
          Expanded(child: page),
        ],
      ),
    );
  }
}
