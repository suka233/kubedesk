import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../collaboration/participant_style.dart';
import 'app_shell/app_shortcut_button.dart';
import 'app_shell/app_target.dart';
import 'app_view_text.dart';
import 'session_app_view.dart';

/// The apps of [apps] in the order the list shows them: the ones that are running
/// first, each group by name. With a [query] only the ones whose name or
/// identifier contains it, ignoring case.
List<WorkspaceApp> sortedApps(List<WorkspaceApp> apps, {String query = ''}) {
  final needle = query.trim().toLowerCase();
  final found = [
    for (final app in apps)
      if (needle.isEmpty ||
          app.name.toLowerCase().contains(needle) ||
          (app.identifier?.toLowerCase().contains(needle) ?? false))
        app,
  ];
  int byName(WorkspaceApp a, WorkspaceApp b) =>
      a.name.toLowerCase().compareTo(b.name.toLowerCase());
  return [
    ...found.where((app) => app.running).toList()..sort(byName),
    ...found.where((app) => !app.running).toList()..sort(byName),
  ];
}

/// Whether the app can be chosen: it is running, or the other computer can start
/// it.
bool appCanOpen(WorkspaceApp app) => app.running || app.launchable;

/// Lists the apps of the other computer and returns the one that was chosen, or
/// null when the dialog was closed. With [takeOver] the list says that the app
/// opens by ending the remote app another participant has.
Future<WorkspaceApp?> showAppViewPicker(
  BuildContext context, {
  required SessionAppView appView,
  required String peerName,
  bool takeOver = false,
}) => showDialog<WorkspaceApp>(
  context: context,
  builder: (context) =>
      AppViewPickerDialog(appView: appView, peerName: peerName, takeOver: takeOver),
);

class AppViewPickerDialog extends StatefulWidget {
  const AppViewPickerDialog({
    super.key,
    required this.appView,
    required this.peerName,
    this.takeOver = false,
  });

  final SessionAppView appView;
  final String peerName;
  final bool takeOver;

  @override
  State<AppViewPickerDialog> createState() => _AppViewPickerDialogState();
}

class _AppViewPickerDialogState extends State<AppViewPickerDialog> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'app picker search');
  final _scroll = ScrollController();
  final Map<int, GlobalKey> _rowKeys = {};
  List<WorkspaceApp>? _apps;
  Object? _error;
  int _cursor = 0;

  @override
  void initState() {
    super.initState();
    _search.addListener(() => setState(() => _cursor = 0));
    unawaited(_load());
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _apps = null;
      _error = null;
    });
    try {
      final apps = await widget.appView.loadApps();
      if (mounted) setState(() => _apps = apps);
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  /// The rows in order that can be chosen.
  List<WorkspaceApp> get _shown => sortedApps(_apps ?? const [], query: _search.text);

  /// Taking over is for whoever operates; anybody else sees the list greyed out.
  bool get _blocked => widget.takeOver && !widget.appView.canTakeOver;

  void _choose(WorkspaceApp app) {
    if (_blocked || !appCanOpen(app)) return;
    Navigator.pop(context, app);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final shown = _shown;
    if (shown.isEmpty) return KeyEventResult.ignored;
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown => 1,
      LogicalKeyboardKey.arrowUp => -1,
      _ => 0,
    };
    if (step == 0) return KeyEventResult.ignored;
    setState(() => _cursor = (_cursor + step) % shown.length);
    _reveal();
    return KeyEventResult.handled;
  }

  /// Scrolls the row of the cursor into view.
  void _reveal() => WidgetsBinding.instance.addPostFrameCallback((_) {
    final row = _rowKeys[_cursor]?.currentContext;
    if (row != null) unawaited(Scrollable.ensureVisible(row, duration: KdTokens.fast));
  });

  /// How tall the list may be: 340 where the window has room, less where it has
  /// not (the rest of the dialog needs about 300).
  double _listHeight(BuildContext context) =>
      (MediaQuery.sizeOf(context).height - 320).clamp(140.0, 340.0);

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final holder = widget.appView.occupant;
    final who = holder == null ? null : participantName(l, holder);
    return KdDialog(
      title: l.appPickerTitle,
      icon: Icons.web_asset_rounded,
      maxWidth: 480,
      actions: [
        TextButton(
          key: const ValueKey('app-picker-cancel'),
          onPressed: () => Navigator.pop(context),
          child: Text(l.actionCancel),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l.appPickerIntro(widget.peerName),
            style: text.bodyMedium!.copyWith(color: t.textSecondary),
          ),
          if (widget.takeOver) ...[
            const SizedBox(height: KdTokens.s12),
            KdBanner(
              key: const ValueKey('app-picker-takeover'),
              tone: KdTone.warning,
              title: who == null
                  ? l.appPickerTakeOverBannerUnknown
                  : l.appPickerTakeOverBanner(who),
              message: _blocked ? l.appPickerTakeOverNeedControl : null,
              icon: Icons.swap_horiz_rounded,
            ),
          ],
          const SizedBox(height: KdTokens.s12),
          Focus(
            canRequestFocus: false,
            onKeyEvent: _onKey,
            child: TextField(
              key: const ValueKey('app-picker-search'),
              controller: _search,
              focusNode: _searchFocus,
              autofocus: true,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) {
                final shown = _shown;
                if (shown.isNotEmpty) _choose(shown[_cursor.clamp(0, shown.length - 1)]);
                _searchFocus.requestFocus();
              },
              decoration: InputDecoration(
                hintText: l.appPickerSearch,
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                isDense: true,
                suffixIcon: _search.text.isEmpty
                    ? null
                    : KdIconButton(
                        key: const ValueKey('app-picker-clear'),
                        icon: Icons.close_rounded,
                        tooltip: l.appPickerClearSearch,
                        onPressed: _search.clear,
                      ),
              ),
            ),
          ),
          const SizedBox(height: KdTokens.s8),
          // The list is as tall as it needs, up to what the window leaves it.
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: _listHeight(context)),
            child: _body(context, l, t),
          ),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, AppLocalizations l, KdTokens t) {
    final apps = _apps;
    if (_error != null && apps == null) {
      final error = _error;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
        child: KdBanner(
          key: const ValueKey('app-picker-error'),
          tone: KdTone.danger,
          title: l.appPickerFailed(appViewReasonText(l, error is KdError ? error.code : null)),
          actions: [
            OutlinedButton(
              key: const ValueKey('app-picker-retry'),
              onPressed: _load,
              child: Text(l.actionRetry),
            ),
          ],
        ),
      );
    }
    if (apps == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s24),
        child: Row(
          key: const ValueKey('app-picker-loading'),
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2.2),
            ),
            const SizedBox(width: KdTokens.s12),
            Text(
              l.appPickerLoading,
              style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
            ),
          ],
        ),
      );
    }
    final shown = _shown;
    final query = _search.text.trim();
    if (shown.isEmpty) {
      return SizedBox(
        height: 160,
        child: KdEmptyState(
          key: const ValueKey('app-picker-empty'),
          icon: Icons.apps_outlined,
          title: query.isEmpty ? l.appPickerEmptyTitle : l.appPickerNoMatch(query),
          message: query.isEmpty ? l.appPickerEmptyBody : null,
        ),
      );
    }
    final running = shown.where((app) => app.running).length;
    return ListView(
      key: const ValueKey('app-picker-list'),
      controller: _scroll,
      shrinkWrap: true,
      padding: EdgeInsets.zero,
      children: [
        if (running > 0) _Header(label: l.appPickerRunning),
        for (var i = 0; i < shown.length; i++) ...[
          if (i == running && running > 0) _Header(label: l.appPickerOthers),
          _AppRow(
            key: _rowKeys.putIfAbsent(i, GlobalKey.new),
            app: shown[i],
            target: AppTarget.of(widget.appView.session, shown[i], deviceName: widget.peerName),
            highlighted: i == _cursor,
            enabled: !_blocked && appCanOpen(shown[i]),
            onTap: () => _choose(shown[i]),
            onHover: () => setState(() => _cursor = i),
          ),
        ],
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, KdTokens.s8, 4, KdTokens.s4),
    child: Text(
      label,
      style: Theme.of(context).textTheme.labelMedium!.copyWith(
        color: context.kd.textTertiary,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}

class _AppRow extends StatelessWidget {
  const _AppRow({
    super.key,
    required this.app,
    required this.target,
    required this.highlighted,
    required this.enabled,
    required this.onTap,
    required this.onHover,
  });

  final WorkspaceApp app;

  /// The app on this computer, for its shortcut.
  final AppTarget target;

  /// The row the keyboard (or the pointer) is on.
  final bool highlighted;
  final bool enabled;
  final VoidCallback onTap;
  final VoidCallback onHover;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final row = Semantics(
      button: true,
      enabled: enabled,
      selected: highlighted,
      label: app.name,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => onHover(),
        child: Material(
          color: highlighted && enabled ? t.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(KdTokens.rControl),
          child: InkWell(
            key: ValueKey('app-picker-row-${app.id}'),
            onTap: enabled ? onTap : null,
            borderRadius: BorderRadius.circular(KdTokens.rControl),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8, vertical: 6),
              child: Row(
                children: [
                  Opacity(
                    opacity: enabled ? 1 : 0.5,
                    child: AppViewIcon(icon: app.iconPng, name: app.name, size: 32),
                  ),
                  const SizedBox(width: KdTokens.s12),
                  Expanded(
                    child: Text(
                      app.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyMedium!.copyWith(
                        fontWeight: FontWeight.w500,
                        color: enabled ? t.textPrimary : t.textTertiary,
                      ),
                    ),
                  ),
                  if (app.running) ...[
                    const SizedBox(width: KdTokens.s8),
                    // The header above the group says what the dot stands for.
                    KdStatusDot(tone: enabled ? KdTone.success : KdTone.neutral, size: 7),
                  ],
                  // A shortcut can be made of what can be opened; the button is not there
                  // where the program has no desktop to put it on.
                  if (appCanOpen(app)) ...[
                    const SizedBox(width: KdTokens.s4),
                    AppShortcutButton(target: target, size: 30, iconSize: 17),
                  ],
                  const SizedBox(width: KdTokens.s4),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: enabled && highlighted ? t.accent : t.textTertiary,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (appCanOpen(app)) return row;
    return Tooltip(message: l.appPickerCannotOpen(app.name), child: row);
  }
}

/// The picture of an app, or a tile with its first letter where the other
/// computer sent none. The tile's colour comes from the name, so that an app is
/// always the same colour.
class AppViewIcon extends StatelessWidget {
  const AppViewIcon({super.key, required this.icon, required this.name, this.size = 32});

  final Uint8List? icon;
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(size * 0.24);
    final bytes = icon;
    Widget tile() {
      final style = ParticipantStyle.indexed(_hash(name), dark: context.kd.isDark);
      return Container(
        key: const ValueKey('app-icon-fallback'),
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: style.fill, borderRadius: radius),
        child: Text(
          participantInitial(name),
          style: TextStyle(
            fontSize: size * 0.46,
            height: 1,
            fontWeight: FontWeight.w700,
            color: style.onFill,
          ),
        ),
      );
    }

    if (bytes == null || bytes.isEmpty) return tile();
    return ClipRRect(
      borderRadius: radius,
      child: Image.memory(
        bytes,
        width: size,
        height: size,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => tile(),
      ),
    );
  }

  static int _hash(String name) {
    var h = 0;
    for (final unit in name.codeUnits) {
      h = (h * 31 + unit) & 0x7fffffff;
    }
    return h;
  }
}
