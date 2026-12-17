import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../windowing/workspace.dart';
import 'cast_hub.dart';

/// Keeps one small always-on-top window open while this computer shows its screen on other
/// devices, so that it can always be seen and stopped, whatever window is in front. It says
/// who gets the picture and stops each cast, or all of them. The window opens without taking
/// the keyboard. Closing it hides it until the next cast starts; the bar in the windows of the
/// application stays.
class CastSenderPanel {
  CastSenderPanel({
    required this.hub,
    required this.workspace,
    required this.l10n,
    this.topLeftFor,
  });

  static const double width = 400;

  /// Height of the window for one cast, and what each further cast adds; the line that stops
  /// them all adds [stopAllHeight].
  static const double baseHeight = 76;
  static const double rowHeight = 56;
  static const double stopAllHeight = 40;

  final CastHub hub;
  final Workspace workspace;
  final AppLocalizations Function() l10n;

  /// Where to put a new window (screen units); null picks the top centre of the screen.
  final Offset? Function(Size size)? topLeftFor;

  int? _viewId;
  bool _opening = false;
  bool _dismissed = false;
  bool _closingByUs = false;
  int _applied = 0;

  /// View id of the window, or null while there is none.
  int? get viewId => _viewId;

  Size sizeFor(int casts) => Size(
    width,
    baseHeight + (casts - 1).clamp(0, 99) * rowHeight + (casts > 1 ? stopAllHeight : 0),
  );

  void start() {
    hub.addListener(_onHub);
    _onHub();
  }

  void _onHub() {
    final count = hub.live.length;
    if (count == 0) {
      _dismissed = false;
      _close();
      return;
    }
    if (_viewId == null) {
      if (!_dismissed) unawaited(_open());
    } else if (count != _applied) {
      _fit(count);
    }
  }

  Future<void> _open() async {
    if (_opening || _viewId != null) return;
    _opening = true;
    try {
      final count = hub.live.length;
      final target = sizeFor(count);
      _applied = count;
      final id = await workspace.openAuxWindow(
        title: l10n().castWindowTitle,
        size: target,
        alwaysOnTop: true,
        minimizable: true,
        activate: false,
        topLeft: _placement(target),
        builder: (_) => CastSenderPanelPage(hub: hub),
        onClosed: _onWindowClosed,
      );
      _viewId = id;
      await workspace.host.setContentSize(id, sizeFor(hub.live.length));
    } on Object catch (error) {
      // No window can be shown here; the bar in the windows of the application still tells.
      debugPrint('The window that tells about casting could not be opened: $error');
    } finally {
      _opening = false;
    }
    // The casts may have ended while the window was being created.
    if (hub.live.isEmpty) _close();
  }

  void _onWindowClosed() {
    _viewId = null;
    if (!_closingByUs && hub.live.isNotEmpty) _dismissed = true;
  }

  void _close() {
    final id = _viewId;
    if (id == null) return;
    _closingByUs = true;
    workspace.closeAuxWindow(id);
    _closingByUs = false;
    _viewId = null;
  }

  void _fit(int count) {
    _applied = count;
    final id = _viewId;
    if (id != null) unawaited(workspace.host.setContentSize(id, sizeFor(count)));
  }

  Offset? _placement(Size logical) {
    if (topLeftFor != null) return topLeftFor!(logical);
    try {
      final displays = ui.PlatformDispatcher.instance.displays;
      if (displays.isEmpty) return null;
      final display = displays.first;
      final ratio = display.devicePixelRatio;
      if (ratio <= 0 || display.size.isEmpty) return null;
      final windows = workspace.capabilities.isWindows;
      final unit = windows ? ratio : 1.0;
      final screenWidth = windows ? display.size.width : display.size.width / ratio;
      return Offset((screenWidth - logical.width * unit) / 2, 56 * unit);
    } on Object {
      // Without display metrics the window is simply centred.
      return null;
    }
  }

  void dispose() {
    hub.removeListener(_onHub);
    _close();
  }
}

/// Content of the small window of [CastSenderPanel]: a row for each cast with the way to stop it.
class CastSenderPanelPage extends StatelessWidget {
  const CastSenderPanelPage({super.key, required this.hub});

  final CastHub hub;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Scaffold(
      backgroundColor: t.canvas,
      body: ListenableBuilder(
        listenable: hub,
        builder: (context, _) {
          final casts = hub.live;
          if (casts.isEmpty) return const SizedBox.shrink();
          final l = context.l10n;
          return Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s12, KdTokens.s12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final cast in casts)
                  _Row(
                    key: ValueKey('cast-panel-${cast.id}'),
                    cast: cast,
                    title: l.castBarOne(cast.target.name),
                  ),
                if (casts.length > 1)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      key: const ValueKey('cast-panel-stop-all'),
                      style: TextButton.styleFrom(foregroundColor: t.danger),
                      onPressed: () => unawaited(hub.stopAll().catchError((Object _) {})),
                      child: Text(l.castStopAll),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({super.key, required this.cast, required this.title});

  final CastSending cast;
  final String title;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      liveRegion: true,
      label: title,
      child: SizedBox(
        height: CastSenderPanel.rowHeight,
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: t.accentSoft,
                borderRadius: BorderRadius.circular(KdTokens.rControl),
              ),
              child: Icon(Icons.cast_connected_rounded, size: 19, color: t.accent),
            ),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    l.castBarSource(cast.source.name),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall!.copyWith(color: t.textSecondary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: KdTokens.s8),
            OutlinedButton(
              key: ValueKey('cast-panel-stop-${cast.id}'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, KdTokens.compactControlHeight),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                foregroundColor: t.danger,
                side: BorderSide(color: t.danger.withValues(alpha: 0.5)),
              ),
              onPressed: () => unawaited(cast.stop().catchError((Object _) {})),
              child: Text(l.castStopShort),
            ),
          ],
        ),
      ),
    );
  }
}
