import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'workspace_controller.dart';
import 'workspace_messages.dart';
import 'workspace_search.dart';
import 'workspace_widgets.dart';

/// Opens the page that lists the running apps with their windows and every app
/// that can be opened. Completes with the answer to choosing a window (so that
/// the caller can say what went wrong with its size), or null when the page
/// was left without choosing.
Future<WorkspaceResult?> showWorkspaceSwitcher(
  BuildContext context,
  WorkspaceController controller,
) async {
  // The search field's keyboard must not resize the window on the other side.
  controller.reportingPaused = true;
  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  try {
    return await Navigator.of(context).push(
      MaterialPageRoute<WorkspaceResult>(
        builder: (_) => WorkspaceSwitcherPage(controller: controller),
      ),
    );
  } finally {
    controller.reportingPaused = false;
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
  }
}

enum _Tab { running, all }

enum _Choice { newWindow, closeWindow, quitApp }

/// A native page in the spirit of an app library: what is running, grouped by
/// app, every app that can be opened, and one search over both.
class WorkspaceSwitcherPage extends StatefulWidget {
  const WorkspaceSwitcherPage({super.key, required this.controller});

  final WorkspaceController controller;

  @override
  State<WorkspaceSwitcherPage> createState() => _WorkspaceSwitcherPageState();
}

class _WorkspaceSwitcherPageState extends State<WorkspaceSwitcherPage> {
  final TextEditingController _query = TextEditingController();
  final WorkspaceSearch _search = WorkspaceSearch();

  /// Rows with an operation in flight: `w<id>` for windows, `a<id>` for apps.
  final Set<String> _busy = {};
  _Tab _tab = _Tab.running;

  WorkspaceController get _c => widget.controller;
  bool get _searching => _query.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    // Once per opening; the controller tells the session page about it, which
    // cannot happen while this page is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_c.refresh());
    });
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  // Operations ---------------------------------------------------------------

  /// Runs [operation] with a spinner on the row [key]; a refusal is said in a
  /// toast, a success is silent. Returns the result, or null when the page was
  /// left meanwhile.
  Future<WorkspaceResult?> _run(
    WorkspaceAction action,
    String key,
    Future<WorkspaceResult> Function() operation,
  ) async {
    final l = context.l10n;
    setState(() => _busy.add(key));
    final result = await operation();
    if (!mounted) return null;
    setState(() => _busy.remove(key));
    final text = workspaceFailureText(l, action, result.status);
    if (text != null) showKdToast(context, text, tone: KdTone.danger);
    return result;
  }

  Future<void> _select(WorkspaceWindow window) async {
    final result = await _run(WorkspaceAction.select, 'w${window.id}', () => _c.select(window.id));
    if (result != null && result.succeeded && mounted) Navigator.of(context).pop(result);
  }

  Future<void> _open(WorkspaceApp app) =>
      _run(WorkspaceAction.openApp, 'a${app.id}', () => _c.openApp(app.id));

  Future<void> _newWindow(WorkspaceApp app) =>
      _run(WorkspaceAction.newWindow, 'a${app.id}', () => _c.newWindow(app.id));

  Future<void> _close(WorkspaceWindow window) =>
      _run(WorkspaceAction.closeWindow, 'w${window.id}', () => _c.closeWindow(window.id));

  Future<void> _quit(WorkspaceApp app) async {
    if (!await _confirmQuit(app.name) || !mounted) return;
    await _run(WorkspaceAction.quitApp, 'a${app.id}', () => _c.quitApp(app.id));
  }

  Future<bool> _confirmQuit(String name) async {
    final l = context.l10n;
    final t = context.kd;
    final yes = await showKdSheet<bool>(
      context,
      title: l.wsQuitTitle(name),
      builder: (context) => Padding(
        padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l.wsQuitBody,
              key: const ValueKey('ws-quit-body'),
              style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
            ),
            const SizedBox(height: KdTokens.s20),
            FilledButton(
              key: const ValueKey('ws-quit-confirm'),
              style: FilledButton.styleFrom(
                backgroundColor: t.danger,
                foregroundColor: t.isDark ? const Color(0xFF2A0A12) : Colors.white,
              ),
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(l.wsQuitConfirm),
            ),
            const SizedBox(height: KdTokens.s8),
            OutlinedButton(
              key: const ValueKey('ws-quit-cancel'),
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l.actionCancel),
            ),
          ],
        ),
      ),
    );
    return yes ?? false;
  }

  bool _hasMenu({required bool hasApp, required bool hasWindow}) =>
      (hasApp && _c.can(WorkspaceCapability.newWindow)) ||
      (hasWindow && _c.can(WorkspaceCapability.closeWindow)) ||
      (hasApp && _c.can(WorkspaceCapability.quitApp));

  /// The actions of a window, or (with [window] null) of an app header, as a
  /// sheet: only what the other computer implements and the session may do.
  Future<void> _showMenu({
    required String title,
    required WorkspaceApp? app,
    WorkspaceWindow? window,
  }) async {
    final l = context.l10n;
    final newWindow = app != null && _c.can(WorkspaceCapability.newWindow);
    final close = window != null && _c.can(WorkspaceCapability.closeWindow);
    final quit = app != null && _c.can(WorkspaceCapability.quitApp);
    if (!newWindow && !close && !quit) return;
    final choice = await showKdSheet<_Choice>(
      context,
      title: title,
      builder: (context) => Padding(
        padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
        child: KdListGroup(
          children: [
            if (newWindow)
              KdNavRow(
                key: const ValueKey('ws-menu-new-window'),
                icon: Icons.add_box_outlined,
                title: l.wsActionNewWindow,
                subtitle: l.wsActionNewWindowHint,
                onTap: () => Navigator.of(context).pop(_Choice.newWindow),
              ),
            if (close)
              KdNavRow(
                key: const ValueKey('ws-menu-close-window'),
                icon: Icons.close_rounded,
                title: l.wsActionCloseWindow,
                onTap: () => Navigator.of(context).pop(_Choice.closeWindow),
              ),
            if (quit)
              KdNavRow(
                key: const ValueKey('ws-menu-quit-app'),
                icon: Icons.power_settings_new_rounded,
                tone: KdTone.danger,
                title: l.wsActionQuitApp(app.name),
                trailing: const SizedBox.shrink(),
                onTap: () => Navigator.of(context).pop(_Choice.quitApp),
              ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case _Choice.newWindow:
        await _newWindow(app!);
      case _Choice.closeWindow:
        await _close(window!);
      case _Choice.quitApp:
        await _quit(app!);
    }
  }

  // Build -------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return KdPage(
      title: l.wsSwitcherTitle,
      actions: [
        ListenableBuilder(
          listenable: _c,
          builder: (context, _) => IconButton(
            key: const ValueKey('ws-refresh'),
            icon: const Icon(Icons.refresh_rounded),
            tooltip: l.actionRefresh,
            onPressed: _c.refreshing ? null : () => unawaited(_c.refresh()),
          ),
        ),
      ],
      body: ListenableBuilder(
        listenable: Listenable.merge([_c, _query]),
        builder: (context, _) => _body(context),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final catalog = _c.catalog;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s4, KdTokens.s16, KdTokens.s8),
          child: TextField(
            key: const ValueKey('ws-search'),
            controller: _query,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: l.wsSearchHint,
              prefixIcon: Icon(Icons.search_rounded, color: t.textTertiary),
              suffixIcon: _searching
                  ? IconButton(
                      key: const ValueKey('ws-search-clear'),
                      icon: const Icon(Icons.close_rounded),
                      tooltip: l.wsSearchClear,
                      onPressed: _query.clear,
                    )
                  : null,
            ),
          ),
        ),
        if (!_searching)
          Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s8),
            child: KdSegmented<_Tab>(
              expand: true,
              value: _tab,
              onChanged: (tab) => setState(() => _tab = tab),
              options: [
                KdSegment(_Tab.running, l.wsTabRunning),
                KdSegment(_Tab.all, l.wsTabAll),
              ],
            ),
          ),
        SizedBox(
          height: 2,
          child: _c.refreshing && catalog != null
              ? LinearProgressIndicator(minHeight: 2, backgroundColor: t.surfaceSunken)
              : null,
        ),
        Expanded(child: _content(context, catalog)),
      ],
    );
  }

  /// A scrollable that is at least as tall as the area, so that a single
  /// centred message can still be pulled down to refresh.
  Widget _scrollable(Widget child) => LayoutBuilder(
    builder: (context, constraints) => SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: constraints.maxHeight),
        child: Center(child: child),
      ),
    ),
  );

  Widget _content(BuildContext context, WorkspaceCatalog? catalog) {
    final l = context.l10n;
    if (catalog == null) {
      final error = _c.catalogError;
      if (error == null) return const Center(child: CircularProgressIndicator());
      return RefreshIndicator(
        onRefresh: _c.refresh,
        child: _scrollable(
          KdEmptyState(
            icon: Icons.cloud_off_rounded,
            title: l.wsLoadFailedTitle,
            message: workspaceFailureText(l, WorkspaceAction.select, error),
            action: OutlinedButton(
              key: const ValueKey('ws-retry'),
              onPressed: () => unawaited(_c.refresh()),
              child: Text(l.actionRetry),
            ),
          ),
        ),
      );
    }
    final apps = {for (final app in catalog.apps) app.id: app};
    final rows = _searching
        ? _searchResults(context, catalog, apps)
        : _tab == _Tab.running
        ? _runningGroups(context, catalog, apps)
        : _allApps(context, catalog);
    return RefreshIndicator(
      onRefresh: _c.refresh,
      child: rows.isEmpty
          ? _scrollable(_emptyState(context))
          : ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(
                KdTokens.s16,
                KdTokens.s4,
                KdTokens.s16,
                KdTokens.s24,
              ),
              children: [..._notes(context), ...rows],
            ),
    );
  }

  Widget _emptyState(BuildContext context) {
    final l = context.l10n;
    if (_searching) {
      return KdEmptyState(
        icon: Icons.search_off_rounded,
        title: l.wsEmptySearchTitle(_query.text.trim()),
        message: l.wsEmptySearchHint,
      );
    }
    return _tab == _Tab.running
        ? KdEmptyState(
            icon: Icons.web_asset_off_rounded,
            title: l.wsEmptyRunningTitle,
            message: l.wsEmptyRunningHint,
          )
        : KdEmptyState(
            icon: Icons.apps_rounded,
            title: l.wsEmptyAllTitle,
            message: l.wsEmptyAllHint,
          );
  }

  /// Lines above the list: the last refresh failed (the old list stays), or
  /// the session may not operate the other computer.
  List<Widget> _notes(BuildContext context) {
    final l = context.l10n;
    final actions = [
      WorkspaceCapability.openApp,
      WorkspaceCapability.newWindow,
      WorkspaceCapability.closeWindow,
      WorkspaceCapability.quitApp,
    ];
    final viewOnly = actions.any(_c.supports) && !_c.inputAllowed();
    return [
      if (_c.catalogError != null)
        Padding(
          padding: const EdgeInsets.only(bottom: KdTokens.s12),
          child: KdBanner(
            key: const ValueKey('ws-stale'),
            tone: KdTone.warning,
            title: l.wsLoadFailedStale,
            message: workspaceFailureText(l, WorkspaceAction.select, _c.catalogError!),
          ),
        ),
      if (viewOnly)
        Padding(
          padding: const EdgeInsets.only(bottom: KdTokens.s12),
          child: _Note(key: const ValueKey('ws-view-only'), text: l.wsViewOnlyNote),
        ),
    ];
  }

  // Lists --------------------------------------------------------------------

  List<Widget> _runningGroups(
    BuildContext context,
    WorkspaceCatalog catalog,
    Map<int, WorkspaceApp> apps,
  ) {
    final l = context.l10n;
    final byApp = <int, List<WorkspaceWindow>>{};
    for (final window in catalog.windows) {
      (byApp[window.appId] ??= []).add(window);
    }
    final groups = <(WorkspaceApp?, List<WorkspaceWindow>)>[];
    for (final app in catalog.apps) {
      final windows = byApp.remove(app.id) ?? const <WorkspaceWindow>[];
      if (app.running || windows.isNotEmpty) groups.add((app, windows));
    }
    // Windows of an app that is not in the list still can be chosen.
    for (final windows in byApp.values) {
      groups.add((null, windows));
    }
    return [
      for (final (app, windows) in groups)
        Padding(
          padding: const EdgeInsets.only(bottom: KdTokens.s12),
          child: KdListGroup(
            children: [
              _ItemRow(
                key: ValueKey('ws-app-${app?.id ?? 'other'}'),
                leading: _icon(app, windows.isEmpty ? '' : windows.first.title),
                title: app?.name ?? l.wsOtherApp,
                subtitle: windows.isEmpty ? l.wsNoWindows : l.wsWindowCount(windows.length),
                busy: app != null && _busy.contains('a${app.id}'),
                trailing: app != null && _hasMenu(hasApp: true, hasWindow: false)
                    ? _MoreButton(
                        key: ValueKey('ws-app-more-${app.id}'),
                        name: app.name,
                        onPressed: () => unawaited(_showMenu(title: app.name, app: app)),
                      )
                    : null,
              ),
              for (final window in windows) _windowRow(context, window, app, inGroup: true),
            ],
          ),
        ),
    ];
  }

  Widget _icon(WorkspaceApp? app, String fallbackName) => WorkspaceAppIcon(
    name: app?.name ?? fallbackName,
    image: app == null ? null : _c.iconOf(app),
  );

  Widget _windowRow(
    BuildContext context,
    WorkspaceWindow window,
    WorkspaceApp? app, {
    required bool inGroup,
  }) {
    final l = context.l10n;
    final t = context.kd;
    final current = _c.target?.window.id == window.id;
    final name = window.title.trim().isEmpty ? (app?.name ?? l.wsUntitled) : window.title;
    final minimized = window.minimized == true;
    final menu = _hasMenu(hasApp: app != null, hasWindow: true);
    return _ItemRow(
      key: ValueKey('ws-window-${window.id}'),
      leading: inGroup
          ? SizedBox(
              width: 36,
              height: 36,
              child: Icon(
                Icons.web_asset_rounded,
                size: 20,
                color: current ? t.accent : t.textTertiary,
              ),
            )
          : _icon(app, name),
      title: name,
      dimTitle: minimized,
      subtitle: inGroup ? null : app?.name,
      tags: [
        if (current)
          KdStatusPill(
            key: ValueKey('ws-current-${window.id}'),
            label: l.wsCurrent,
            tone: KdTone.accent,
            dot: false,
            icon: Icons.check_rounded,
          ),
        if (minimized) KdStatusPill(label: l.wsMinimized, dot: false),
      ],
      selected: current,
      busy: _busy.contains('w${window.id}'),
      onTap: () => unawaited(_select(window)),
      onLongPress: menu ? () => unawaited(_showMenu(title: name, app: app, window: window)) : null,
      trailing: menu
          ? _MoreButton(
              key: ValueKey('ws-window-more-${window.id}'),
              name: name,
              onPressed: () => unawaited(_showMenu(title: name, app: app, window: window)),
            )
          : null,
    );
  }

  Widget _appRow(BuildContext context, WorkspaceApp app) {
    final l = context.l10n;
    final canOpen = _c.can(WorkspaceCapability.openApp) && app.launchable;
    return _ItemRow(
      key: ValueKey('ws-all-${app.id}'),
      leading: _icon(app, app.name),
      title: app.name,
      trailing: app.running ? KdStatusPill(label: l.wsRunningTag, tone: KdTone.success) : null,
      dim: !canOpen,
      busy: _busy.contains('a${app.id}'),
      semanticsLabel: l.wsActionOpen(app.name),
      onTap: canOpen ? () => unawaited(_open(app)) : null,
    );
  }

  List<Widget> _allApps(BuildContext context, WorkspaceCatalog catalog) => [
    if (catalog.apps.isNotEmpty)
      KdListGroup(children: [for (final app in catalog.apps) _appRow(context, app)]),
  ];

  List<Widget> _searchResults(
    BuildContext context,
    WorkspaceCatalog catalog,
    Map<int, WorkspaceApp> apps,
  ) {
    final l = context.l10n;
    final query = _query.text;
    final windows = [
      for (final window in catalog.windows)
        if (_search.matches(query, [window.title, ?apps[window.appId]?.name])) window,
    ];
    final found = [
      for (final app in catalog.apps)
        if (_search.matches(query, [app.name])) app,
    ];
    return [
      if (windows.isNotEmpty) ...[
        KdSectionHeader(l.wsSectionWindows),
        KdListGroup(
          children: [
            for (final window in windows)
              _windowRow(context, window, apps[window.appId], inGroup: false),
          ],
        ),
        const SizedBox(height: KdTokens.s16),
      ],
      if (found.isNotEmpty) ...[
        KdSectionHeader(l.wsSectionApps),
        KdListGroup(children: [for (final app in found) _appRow(context, app)]),
      ],
    ];
  }
}

/// One row of the lists. A highlighted row is the window being shown.
class _ItemRow extends StatelessWidget {
  const _ItemRow({
    super.key,
    this.leading,
    required this.title,
    this.subtitle,
    this.tags = const [],
    this.trailing,
    this.selected = false,
    this.dim = false,
    this.dimTitle = false,
    this.busy = false,
    this.onTap,
    this.onLongPress,
    this.semanticsLabel,
  });

  final Widget? leading;
  final String title;
  final String? subtitle;
  final List<Widget> tags;
  final Widget? trailing;
  final bool selected;

  /// The whole row is not usable (greyed out).
  final bool dim;

  /// Only the title is quiet (a minimized window).
  final bool dimTitle;
  final bool busy;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final row = Material(
      color: selected ? t.accentSoft : Colors.transparent,
      child: InkWell(
        onTap: busy ? null : onTap,
        onLongPress: busy ? null : onLongPress,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s8),
            child: Row(
              children: [
                if (leading != null) ...[leading!, const SizedBox(width: KdTokens.s12)],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodyLarge!.copyWith(
                          fontWeight: FontWeight.w500,
                          color: dimTitle ? t.textSecondary : t.textPrimary,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodySmall!.copyWith(color: t.textTertiary),
                        ),
                      ],
                      if (tags.isNotEmpty) ...[
                        const SizedBox(height: KdTokens.s4),
                        Wrap(spacing: KdTokens.s8, runSpacing: KdTokens.s4, children: tags),
                      ],
                    ],
                  ),
                ),
                if (busy) ...[
                  const SizedBox(width: KdTokens.s12),
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ] else if (trailing != null) ...[
                  const SizedBox(width: KdTokens.s4),
                  trailing!,
                ],
              ],
            ),
          ),
        ),
      ),
    );
    final labelled = Semantics(
      container: true,
      button: onTap != null,
      selected: selected,
      label: semanticsLabel,
      child: dim ? Opacity(opacity: 0.5, child: row) : row,
    );
    return labelled;
  }
}

class _MoreButton extends StatelessWidget {
  const _MoreButton({super.key, required this.name, required this.onPressed});

  final String name;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => KdIconButton(
    icon: Icons.more_horiz_rounded,
    tooltip: context.l10n.wsActionMore(name),
    size: kdMinTouchTarget,
    iconSize: 22,
    onPressed: onPressed,
  );
}

class _Note extends StatelessWidget {
  const _Note({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(Icons.info_outline_rounded, size: 16, color: t.textTertiary),
        ),
        const SizedBox(width: KdTokens.s8),
        Expanded(
          child: Text(
            text,
            style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textSecondary),
          ),
        ),
      ],
    );
  }
}
