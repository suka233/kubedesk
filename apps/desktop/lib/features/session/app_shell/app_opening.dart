import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../../brand.dart';
import '../../../l10n/l10n.dart';
import '../../../windowing/workspace.dart';
import '../../connect/connect_dialogs.dart';
import '../app_view_picker.dart' show AppViewIcon;

/// How far a remote app that is opened from a link has come.
enum AppOpeningStep {
  /// Contacting the other computer.
  connecting,

  /// Checking who is who.
  authenticating,

  /// The person at the other computer is asked.
  waitingApproval,

  /// The app is being started there.
  starting,

  /// The app is up; its first window is awaited.
  windows,
}

/// What the small card that shows a remote app opening says, and how the person
/// stops it. The card follows it; whoever opens the app tells it how it goes.
class AppOpeningProgress extends ChangeNotifier {
  AppOpeningProgress({required this.appName, required this.deviceName, this.icon});

  String appName;
  final String deviceName;
  Uint8List? icon;
  AppOpeningStep _step = AppOpeningStep.connecting;
  bool _cancelled = false;
  bool _finished = false;
  VoidCallback? _onCancel;

  AppOpeningStep get step => _step;

  /// The person asked to stop.
  bool get cancelled => _cancelled;

  /// The opening is over, one way or the other: the card has nothing to say.
  bool get finished => _finished;

  /// Whoever is waiting on something says what to do to stop waiting.
  set onCancel(VoidCallback? value) => _onCancel = value;

  void setStep(AppOpeningStep value) {
    if (_step == value) return;
    _step = value;
    notifyListeners();
  }

  /// The handshake of the connection is at [stage].
  void connectStage(SessionStateKind stage) => setStep(switch (stage) {
    SessionStateKind.authenticating => AppOpeningStep.authenticating,
    SessionStateKind.waitingApproval => AppOpeningStep.waitingApproval,
    SessionStateKind.connected => AppOpeningStep.starting,
    _ => AppOpeningStep.connecting,
  });

  /// The app has the names the other computer knows it by.
  void setApp(String name, Uint8List? iconPng) {
    if (appName == name && icon == iconPng) return;
    appName = name;
    icon = iconPng ?? icon;
    notifyListeners();
  }

  /// The person pressed Cancel, or closed the card.
  void cancel() {
    if (_cancelled || _finished) return;
    _cancelled = true;
    notifyListeners();
    _onCancel?.call();
  }

  void finish() {
    if (_finished) return;
    _finished = true;
    notifyListeners();
  }
}

/// Shows and takes away the small card of a remote app that opens, and brings the
/// main window forward where something needs the person.
abstract class AppOpeningPresenter {
  /// Shows the card for [progress]; one that is up is kept (it follows [progress]).
  Future<void> show(AppOpeningProgress progress);

  /// Takes the card away.
  Future<void> hide();

  /// Brings the main window forward, which is kept away while an app opens from a link.
  Future<void> showMain();
}

/// The card in a window of its own, next to the main window and not instead of it.
class WindowOpeningPresenter implements AppOpeningPresenter {
  WindowOpeningPresenter(this.workspace, {this.size = const Size(420, 300)});

  final Workspace workspace;
  final Size size;
  int? _viewId;
  bool _opening = false;
  bool _hideAsked = false;
  AppOpeningProgress? _shown;

  @override
  Future<void> show(AppOpeningProgress progress) async {
    if (_viewId != null || _opening) {
      // Already up: it follows whichever progress it had; a new one replaces it.
      return;
    }
    _opening = true;
    _hideAsked = false;
    _shown = progress;
    try {
      final id = await workspace.openAuxWindow(
        title: Brand.productName,
        size: size,
        builder: (context) => AppOpeningCard(progress: progress),
        onClosed: () {
          _viewId = null;
          // The person closed the window: that is "cancel" unless it was ours to close.
          if (!_hideAsked) _shown?.cancel();
        },
      );
      _viewId = id;
      if (_hideAsked) await hide();
    } on Object {
      // A card that cannot be shown is not a reason not to open the app.
    } finally {
      _opening = false;
    }
  }

  @override
  Future<void> hide() async {
    _hideAsked = true;
    final id = _viewId;
    if (id != null) {
      _viewId = null;
      workspace.closeAuxWindow(id);
    }
  }

  @override
  Future<void> showMain() => workspace.host.focusWindow(workspace.mainWindow.viewId);
}

/// What the card says while a remote app opens from a shortcut: which app on which
/// computer, how far it has come, and a way to stop. It is all there is to see until
/// the app's own window comes.
class AppOpeningCard extends StatelessWidget {
  const AppOpeningCard({super.key, required this.progress});

  final AppOpeningProgress progress;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: progress,
    builder: (context, _) {
      final l = context.l10n;
      final t = context.kd;
      final text = Theme.of(context).textTheme;
      final stepText = _stepText(l, progress);
      return Scaffold(
        backgroundColor: t.surface,
        body: Semantics(
          container: true,
          liveRegion: true,
          label: l.appLinkOpening(progress.appName, progress.deviceName),
          // Centred, and scrolled where the window is too small for it (a long name, a
          // large text size) rather than cut.
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(
                horizontal: KdTokens.s24,
                vertical: KdTokens.s20,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppViewIcon(icon: progress.icon, name: progress.appName, size: 56),
                    const SizedBox(height: KdTokens.s16),
                    Text(
                      l.appLinkOpening(progress.appName, progress.deviceName),
                      key: const ValueKey('app-opening-title'),
                      style: text.titleMedium,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 6),
                    AnimatedSwitcher(
                      duration: KdTokens.medium,
                      switchInCurve: KdTokens.curve,
                      child: Text(
                        stepText,
                        key: ValueKey('app-opening-step-${progress.step.name}'),
                        style: text.bodyMedium!.copyWith(color: t.textSecondary),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    const SizedBox(height: KdTokens.s16),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 260),
                      child: const KdProgressBar(value: null),
                    ),
                    const SizedBox(height: KdTokens.s24),
                    Text(
                      l.appLinkHint,
                      style: text.bodySmall!.copyWith(color: t.textTertiary),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: KdTokens.s12),
                    OutlinedButton(
                      key: const ValueKey('app-opening-cancel'),
                      autofocus: true,
                      onPressed: progress.cancelled ? null : progress.cancel,
                      child: Text(l.actionCancel),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  static String _stepText(AppLocalizations l, AppOpeningProgress progress) =>
      switch (progress.step) {
        AppOpeningStep.connecting => ConnectingDialog.stageText(l, SessionStateKind.connecting),
        AppOpeningStep.authenticating => ConnectingDialog.stageText(
          l,
          SessionStateKind.authenticating,
        ),
        AppOpeningStep.waitingApproval => ConnectingDialog.stageText(
          l,
          SessionStateKind.waitingApproval,
        ),
        AppOpeningStep.starting => l.appLinkStepStarting(progress.appName),
        AppOpeningStep.windows => l.appLinkStepWindows,
      };
}
