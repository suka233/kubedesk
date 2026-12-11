import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../shell/settings_controller.dart';
import '../../windowing/workspace.dart';
import '../connect/connect_flow.dart';
import '../home/home_navigation.dart';
import 'whats_new_dialog.dart';

/// Shows "Updated to x.y.z" once, in the main window, when the version that
/// just started has release notes the person has not seen. Put it in the main
/// window only.
///
/// It waits for a moment when it is no trouble: the home page is in front of the
/// main window, no connection or session is active, no session window has
/// focus, no other dialog is open, and the main window is not hidden in the
/// tray (an update that installed itself while idle leaves it there). It
/// does not take the person's place in anything; once things are quiet, it
/// shows the card after a short pause, and not again for this version: closing
/// the card tells the updater the notes were seen.
///
/// The notes can arrive a little after the start (the check at start-up is
/// still on its way), so it reads them again whenever the updater reports.
class WhatsNewHost extends StatefulWidget {
  const WhatsNewHost({
    super.key,
    this.workspace,
    this.mainWindowOpen,
    this.pause = const Duration(milliseconds: 900),
    this.recheck = const Duration(seconds: 2),
  });

  /// Where the windows and tabs are; the one of the process unless a test gives its own.
  final Workspace? workspace;

  /// Whether the main window is on the screen (or at least in the Dock or on the taskbar), as
  /// the native layer says it. Null where there is no tray to hide in.
  final Future<bool> Function()? mainWindowOpen;

  /// How long things must have been quiet before the card appears.
  final Duration pause;

  /// How often to ask [mainWindowOpen] again while the window is hidden.
  final Duration recheck;

  @override
  State<WhatsNewHost> createState() => _WhatsNewHostState();
}

class _WhatsNewHostState extends State<WhatsNewHost> {
  late final Workspace _workspace = widget.workspace ?? Workspace.instance;
  DesktopMaintenance? _maintenance;
  StreamSubscription<UpdateStatus>? _updates;
  StreamSubscription<int>? _sessionCounts;
  Timer? _timer;

  /// The windows whose focus is being watched.
  final _watched = <ValueNotifier<bool>>{};

  /// Versions that were shown (or are being shown) in this run of the app.
  final _shown = <String>{};
  bool _showing = false;

  late final Listenable _quiet = Listenable.merge([
    _workspace,
    HomeNavigation.route,
    HomeNavigation.onboardingSkipped,
    ConnectFlow.running,
    SettingsController.instance,
  ]);

  @override
  void initState() {
    super.initState();
    _maintenance = KubeDeskClient.instance.desktopMaintenance;
    if (_maintenance == null) return;
    _updates = _maintenance!.updates.listen((_) => _evaluate());
    _sessionCounts = _maintenance!.activeSessionCountChanges.listen((_) => _evaluate());
    _quiet.addListener(_onChange);
    _watchWindows();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A dialog or page that opens above the home page, or closes, changes the answer: the host
    // follows the route it is on. The pause also leaves the first frame to the window.
    ModalRoute.of(context);
    if (_maintenance != null) _evaluate();
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_updates?.cancel());
    unawaited(_sessionCounts?.cancel());
    if (_maintenance != null) _quiet.removeListener(_onChange);
    for (final focus in _watched) {
      focus.removeListener(_evaluate);
    }
    super.dispose();
  }

  void _onChange() {
    _watchWindows();
    _evaluate();
  }

  /// Follows the focus of the windows other than the main one, as windows come and go.
  void _watchWindows() {
    final next = {
      for (final window in _workspace.windows)
        if (!window.isMain) window.focused,
    };
    for (final gone in _watched.difference(next)) {
      gone.removeListener(_evaluate);
    }
    for (final added in next.difference(_watched)) {
      added.addListener(_evaluate);
    }
    _watched
      ..clear()
      ..addAll(next);
  }

  /// The notes to show, or null when there are none or they were shown already.
  WhatsNew? _pending() {
    final news = _maintenance?.whatsNew;
    if (news == null || news.notes.trim().isEmpty || _shown.contains(news.version)) return null;
    return news;
  }

  /// Whether nothing the person is doing would be broken into.
  bool _calm() {
    if (_maintenance!.activeSessionCount > 0) return false;
    final main = _workspace.windows.where((window) => window.isMain).firstOrNull;
    if (main == null || main.activeTab?.isHome != true) return false;
    // A window of a session that is being used: the person is controlling something there.
    if (_workspace.windows.any((window) => !window.isMain && window.focused.value)) return false;
    if (HomeNavigation.route.value != HomeRoute.home) return false;
    // The first-run setup is in the place of the home page.
    if (SettingsController.instance.value.serverAddress.isEmpty &&
        !HomeNavigation.onboardingSkipped.value) {
      return false;
    }
    if (ConnectFlow.running.value) return false;
    return ModalRoute.of(context)?.isCurrent ?? true;
  }

  /// Starts the pause when the moment is right, and stops it when it is not.
  void _evaluate() {
    if (!mounted || _showing) return;
    _timer?.cancel();
    _timer = null;
    if (_pending() == null || !_calm()) return;
    _timer = Timer(widget.pause, () => unawaited(_present()));
  }

  Future<void> _present() async {
    if (!mounted || _showing) return;
    var news = _pending();
    if (news == null || !_calm()) return;
    final open = widget.mainWindowOpen;
    if (open != null) {
      final scheduled = _timer;
      bool shown;
      try {
        shown = await open();
      } on Object {
        // Without an answer the window is taken to be there.
        shown = true;
      }
      if (!mounted || _timer != scheduled) return;
      if (!shown) {
        _timer = Timer(widget.recheck, () => unawaited(_present()));
        return;
      }
      // What was asked took time, and things may have changed meanwhile.
      news = _pending();
      if (news == null || !_calm()) return;
    }
    _showing = true;
    _shown.add(news.version);
    try {
      await showWhatsNew(context, news);
    } finally {
      _showing = false;
    }
    try {
      await _maintenance!.dismissWhatsNew();
    } on Object {
      // Not saved, so it shows again next time; this run does not show it twice.
    }
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
