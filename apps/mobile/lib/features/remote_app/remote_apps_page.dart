import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/mobile_prefs.dart';
import '../collab/collab_labels.dart';
import '../collab/collab_takeover.dart';
import '../collab/session_collab.dart';
import '../workspace/workspace_search.dart';
import 'remote_app_controller.dart';
import 'remote_app_text.dart';
import 'remote_app_view.dart';

/// What was chosen on the page of applications: [run] does it, and [failed] says that it did not
/// work, with the reason; null where the controller tells that.
typedef RemoteAppRequest = ({
  Future<void> Function() run,
  String Function(String reason)? failed,
});

/// Opens the page of applications; completes with what was chosen there, or null.
Future<RemoteAppRequest?> showRemoteApps(
  BuildContext context,
  RemoteAppController controller, {
  SessionCollab? collab,
}) async {
  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  try {
    return await Navigator.of(context).push(
      MaterialPageRoute<RemoteAppRequest>(
        builder: (_) => RemoteAppsPage(controller: controller, collab: collab),
      ),
    );
  } finally {
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
  }
}

/// The applications of the other computer. While one is on the phone, its windows and the ways
/// out of it come first. While somebody else has one, choosing an application takes over from
/// them where this phone may.
class RemoteAppsPage extends StatefulWidget {
  const RemoteAppsPage({super.key, required this.controller, this.collab});

  final RemoteAppController controller;

  /// The other people on the computer; null when the session has no collaboration.
  final SessionCollab? collab;

  @override
  State<RemoteAppsPage> createState() => _RemoteAppsPageState();
}

class _RemoteAppsPageState extends State<RemoteAppsPage> {
  final _query = TextEditingController();
  final _search = WorkspaceSearch();
  List<WorkspaceApp>? _apps;
  WorkspaceApp? _current;
  AppViewWindowCatalog? _windows;
  Object? _error;
  bool _loading = false;
  late bool _supported;

  /// Whom this phone takes over from now or tried to, and why that did not work.
  CollaborationParticipant? _from;
  Object? _takeOverError;

  RemoteAppController get _c => widget.controller;
  SessionCollab? get _collab => widget.collab;
  bool get _takingOver => _from != null && _takeOverError == null;

  /// Who has the screen for applications, where that is known.
  CollaborationParticipant? get _occupant =>
      _c.occupied ? _collab?.person(_c.state.occupantParticipantId) : null;
  bool get _searching => _query.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    _supported = _c.supported;
    _c.addListener(_onState);
    unawaited(_load());
  }

  @override
  void dispose() {
    _c.removeListener(_onState);
    _query.dispose();
    super.dispose();
  }

  /// A lost connection that is back has other IDs for the applications.
  void _onState() {
    final back = _c.supported && !_supported;
    _supported = _c.supported;
    if (back) unawaited(_load());
  }

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      final apps = await _c.apps();
      final current = _c.currentIn(apps);
      final windows = current == null || !_c.state.windowChoiceSupported
          ? null
          : await _c.windows(current);
      if (!mounted) return;
      _apps = apps;
      _current = current;
      _windows = windows;
      _error = null;
    } on Object catch (e) {
      _error = e;
    } finally {
      _loading = false;
      if (mounted) setState(() {});
    }
  }

  void _choose(Future<void> Function() run, [String Function(String reason)? failed]) =>
      Navigator.of(context).pop<RemoteAppRequest>((run: run, failed: failed));

  void _open(WorkspaceApp app) => _choose(() => _c.open(app));

  Future<void> _takeOver(WorkspaceApp app, CollaborationParticipant from) async {
    final l = context.l10n;
    final sure = await _confirm(
      title: l.remoteAppsTakeOverTitle(app.name),
      message: l.remoteAppsTakeOverBody(participantName(l, from)),
      action: l.remoteAppsTakeOver,
    );
    if (!sure) return;
    setState(() {
      _from = from;
      _takeOverError = null;
    });
    var error = await _collab!.disconnect([from]);
    try {
      if (error == null && mounted) await _c.released();
    } on Object catch (e) {
      error = e;
    }
    if (!mounted) return;
    if (error == null) return _open(app);
    setState(() => _takeOverError = error);
  }

  Future<void> _quit(WorkspaceApp app) async {
    final l = context.l10n;
    final sure = await _confirm(
      title: l.remoteAppsQuitTitle(app.name),
      message: l.remoteAppsQuitBody,
      action: l.remoteAppsQuitConfirm,
      danger: true,
    );
    if (sure) _choose(_c.quit, l.remoteAppQuitFailed);
  }

  /// Asks before something that others notice. True when the page is still there to do it.
  Future<bool> _confirm({
    required String title,
    required String message,
    required String action,
    bool danger = false,
  }) async {
    final t = context.kd;
    final sure = await showKdSheet<bool>(
      context,
      title: title,
      builder: (sheet) => Padding(
        padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              message,
              style: Theme.of(sheet).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
            ),
            const SizedBox(height: KdTokens.s20),
            FilledButton(
              key: const ValueKey('remote-app-confirm'),
              style: danger
                  ? FilledButton.styleFrom(
                      backgroundColor: t.danger,
                      foregroundColor: t.isDark ? const Color(0xFF2A0A12) : Colors.white,
                    )
                  : null,
              onPressed: () => Navigator.of(sheet).pop(true),
              child: Text(action),
            ),
            const SizedBox(height: KdTokens.s8),
            OutlinedButton(
              onPressed: () => Navigator.of(sheet).pop(false),
              child: Text(context.l10n.actionCancel),
            ),
          ],
        ),
      ),
    );
    return (sure ?? false) && mounted;
  }

  // Build -------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return KdPage(
      title: l.remoteAppsTitle,
      actions: [
        IconButton(
          key: const ValueKey('remote-apps-refresh'),
          icon: const Icon(Icons.refresh_rounded),
          tooltip: l.actionRefresh,
          onPressed: () => unawaited(_load()),
        ),
      ],
      body: ListenableBuilder(
        listenable: Listenable.merge([_c, _query, _collab]),
        builder: (context, _) => _body(context),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final apps = _apps;
    final code = _c.state.unavailableCode;
    final occupied = _c.occupied || _takingOver;
    if (!_c.active && code != null && !occupied) {
      return _message(l.remoteAppsUnavailable, remoteAppReason(l, code));
    }
    if (apps == null) {
      return _error == null
          ? const Center(child: CircularProgressIndicator())
          : _message(l.remoteAppsFailed, remoteAppReason(l, _error));
    }
    final rows = [
      if (occupied) _occupied(l, t),
      if (_current case final current? when !_searching && _c.active) ..._currentRows(l, current),
      ..._appRows(l, apps, enabled: !_takingOver && (!occupied || _mayTakeOver)),
    ];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s4, KdTokens.s16, KdTokens.s16),
          child: TextField(
            key: const ValueKey('remote-apps-search'),
            controller: _query,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: l.remoteAppsSearch,
              prefixIcon: Icon(Icons.search_rounded, color: t.textTertiary),
              suffixIcon: _searching
                  ? IconButton(
                      icon: const Icon(Icons.close_rounded),
                      tooltip: l.wsSearchClear,
                      onPressed: _query.clear,
                    )
                  : null,
            ),
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s24),
              children: rows,
            ),
          ),
        ),
      ],
    );
  }

  Widget _message(String title, String reason) => KdEmptyState(
    icon: Icons.web_asset_off_rounded,
    title: title,
    message: reason,
    action: OutlinedButton(
      onPressed: () => unawaited(_load()),
      child: Text(context.l10n.actionRetry),
    ),
  );

  /// This phone may end the session of whoever has the screen for applications.
  bool get _mayTakeOver {
    final occupant = _occupant;
    return occupant != null && _collab!.state.canDisconnect(occupant);
  }

  /// Who has the screen for applications, and how this phone gets it.
  Widget _occupied(AppLocalizations l, KdTokens t) {
    const key = ValueKey('remote-apps-occupied');
    const padding = EdgeInsets.only(bottom: KdTokens.s20);
    if (_takingOver) {
      return Padding(
        padding: padding,
        child: KdListGroup(
          key: key,
          children: [
            KdNavRow(
              leading: SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2.4, color: t.accent),
              ),
              title: l.remoteAppsTakingOver(participantName(l, _from!)),
              trailing: const SizedBox.shrink(),
            ),
          ],
        ),
      );
    }
    final occupant = _occupant;
    final name = occupant == null ? null : participantName(l, occupant);
    final use = occupant == null ? null : participantUseText(l, occupant);
    final error = occupant != null && occupant.id == _from?.id ? _takeOverError : null;
    return Padding(
      padding: padding,
      child: KdBanner(
        key: key,
        tone: error == null ? KdTone.warning : KdTone.danger,
        title: name == null
            ? l.remoteAppsOccupiedUnknown
            : error != null
            ? l.remoteAppsTakeOverFailed(name, remoteAppReason(l, error))
            : use == null
            ? l.remoteAppsOccupied(name)
            : l.collabInUse(name, use),
        message: _mayTakeOver
            ? l.remoteAppsOccupiedTakeOver
            : [
                l.remoteAppsOccupiedHint,
                if (_collab?.state.disconnectSupported ?? false) l.collabInUseNotAllowed,
              ].join('\n'),
      ),
    );
  }

  void _tap(WorkspaceApp app) {
    final occupant = _occupant;
    if (occupant == null) return _open(app);
    unawaited(_takeOver(app, occupant));
  }

  List<Widget> _currentRows(AppLocalizations l, WorkspaceApp current) {
    final t = context.kd;
    final windows = _windows;
    return [
      KdSectionHeader(l.remoteAppsCurrent),
      KdListGroup(
        children: [
          KdNavRow(
            leading: RemoteAppIcon(app: current),
            title: current.name,
          ),
          for (final window in windows?.windows ?? const <AppViewWindowChoice>[])
            KdNavRow(
              key: ValueKey('remote-app-window-${window.windowId}'),
              leading: _WindowPicture(window.thumbnailPng),
              title: window.title.trim().isEmpty ? l.remoteAppsUntitled : window.title,
              trailing: window.frontmost
                  ? Icon(Icons.check_rounded, color: t.accent)
                  : const SizedBox.shrink(),
              onTap: () => _choose(() => _c.showWindow(window.windowId), l.remoteAppWindowFailed),
            ),
          if (windows?.canOpenNewWindow ?? false)
            KdNavRow(
              key: const ValueKey('remote-app-new-window'),
              icon: Icons.add_rounded,
              title: l.remoteAppsNewWindow,
              trailing: const SizedBox.shrink(),
              onTap: () => _choose(_c.newWindow, l.remoteAppWindowFailed),
            ),
        ],
      ),
      const SizedBox(height: KdTokens.s12),
      KdListGroup(
        children: [
          KdNavRow(
            key: const ValueKey('remote-app-leave'),
            icon: Icons.desktop_windows_outlined,
            title: l.remoteAppsDesktop,
            subtitle: l.remoteAppsDesktopHint,
            trailing: const SizedBox.shrink(),
            onTap: () => _choose(_c.leave, l.remoteAppLeaveFailed),
          ),
          if (_c.state.quitApplicationSupported)
            KdNavRow(
              key: const ValueKey('remote-app-quit'),
              icon: Icons.power_settings_new_rounded,
              tone: KdTone.danger,
              title: l.remoteAppsQuit(current.name),
              trailing: const SizedBox.shrink(),
              onTap: () => unawaited(_quit(current)),
            ),
        ],
      ),
      const SizedBox(height: KdTokens.s20),
    ];
  }

  /// Every application but the one on the phone: the last used ones, the running ones and the
  /// others; a search looks through all of them at once.
  List<Widget> _appRows(AppLocalizations l, List<WorkspaceApp> apps, {required bool enabled}) {
    final others = [
      for (final app in apps)
        if (app.id != _current?.id || !_c.active) app,
    ];
    if (_searching) {
      final query = _query.text.trim();
      final found = [
        for (final app in others)
          if (_search.matches(query, [app.name])) app,
      ];
      return found.isEmpty
          ? [KdEmptyState(icon: Icons.search_off_rounded, title: l.remoteAppsNoMatch(query))]
          : [_group(l, found, enabled: enabled, mark: true)];
    }
    if (others.isEmpty) {
      return [KdEmptyState(icon: Icons.apps_rounded, title: l.remoteAppsEmpty)];
    }
    final recent = [
      for (final key in MobilePrefs.instance.recentAppsOf(_c.peerId))
        ...others.where((app) => RemoteAppController.appKey(app) == key).take(1),
    ];
    final rest = others.where((app) => !recent.contains(app));
    return [
      for (final (title, list) in [
        (l.remoteAppsRecent, recent),
        (l.remoteAppsRunning, [...rest.where((app) => app.running)]),
        (l.remoteAppsOthers, [...rest.where((app) => !app.running)]),
      ])
        if (list.isNotEmpty) ...[
          KdSectionHeader(title),
          _group(l, list, enabled: enabled, mark: identical(list, recent)),
          const SizedBox(height: KdTokens.s20),
        ],
    ];
  }

  /// [mark] says which of the applications are running.
  Widget _group(
    AppLocalizations l,
    List<WorkspaceApp> apps, {
    required bool enabled,
    required bool mark,
  }) => KdListGroup(
    children: [
      for (final app in apps)
        if (app.running || app.launchable)
          Opacity(
            opacity: enabled ? 1 : 0.5,
            child: KdNavRow(
              key: ValueKey('remote-app-${app.id}'),
              leading: RemoteAppIcon(app: app),
              title: app.name,
              trailing: mark && app.running
                  ? KdStatusPill(label: l.remoteAppsRunning, tone: KdTone.success)
                  : const SizedBox.shrink(),
              onTap: enabled ? () => _tap(app) : null,
            ),
          )
        else
          Opacity(
            opacity: 0.5,
            child: KdNavRow(
              key: ValueKey('remote-app-${app.id}'),
              leading: RemoteAppIcon(app: app),
              title: app.name,
              subtitle: l.remoteAppsNotLaunchable,
            ),
          ),
    ],
  );
}

/// A small picture of a window, or a symbol while there is none.
class _WindowPicture extends StatelessWidget {
  const _WindowPicture(this.png);

  final Uint8List? png;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final symbol = Icon(Icons.web_asset_rounded, size: 20, color: t.textTertiary);
    return ExcludeSemantics(
      child: Container(
        width: 52,
        height: 36,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: t.surfaceSunken,
          borderRadius: BorderRadius.circular(6),
        ),
        child: switch (png) {
          final png? => Image.memory(
            png,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => symbol,
          ),
          null => symbol,
        },
      ),
    );
  }
}
