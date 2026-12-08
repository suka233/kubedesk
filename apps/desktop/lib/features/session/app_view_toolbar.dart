import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../../windowing/window_controls.dart';
import 'app_view_picker.dart';
import 'session_app_view.dart';
import 'session_view_state.dart';
import 'toolbar_dock.dart';

/// The Command key as it is written on a Mac.
const String kCommandKey = '⌘';

/// What the key that Windows (and Linux) controllers have where a Mac has
/// Command is called in a sentence.
String appViewWinKeyName() => defaultTargetPlatform == TargetPlatform.linux ? 'Super' : 'Win';

/// The floating toolbar of the window of a remote app. It is a small part of
/// the toolbar of a session: what the app needs (go to the full desktop, the
/// key mapping, end it) and what belongs to every window of the session
/// (full screen, where the toolbar sits).
class AppViewToolbar extends StatelessWidget {
  const AppViewToolbar({
    super.key,
    required this.session,
    required this.appView,
    required this.view,
    required this.onFullDesktop,
    required this.onEnd,
    required this.onActionDone,
    this.onCollapse,
    this.scopeNode,
    this.drag,
  });

  final RemoteSession session;
  final SessionAppView appView;
  final SessionViewState view;

  /// Goes to the normal picture of the other computer.
  final VoidCallback onFullDesktop;

  /// Ends the remote app, and its window goes with it.
  final VoidCallback onEnd;

  /// Called after an action ran, to give keyboard focus back to the picture.
  final VoidCallback onActionDone;
  final VoidCallback? onCollapse;
  final FocusScopeNode? scopeNode;
  final ToolbarDrag? drag;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final window = WindowScope.of(context);
    return Semantics(
      container: true,
      label: l.appViewToolbarLabel,
      child: FocusScope(
        node: scopeNode,
        child: Container(
          key: const ValueKey('app-view-toolbar'),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
          decoration: BoxDecoration(
            color: t.surfaceRaised.withValues(alpha: 0.96),
            borderRadius: BorderRadius.circular(99),
            border: Border.all(color: t.outline),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: t.isDark ? 0.5 : 0.16),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: ListenableBuilder(
            listenable: Listenable.merge([appView, view, window.fullscreen]),
            builder: (context, _) {
              final mapping = appView.keyMapping;
              final name = appView.appName ?? '';
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (drag case final drag?) ToolbarGrip(drag: drag),
                  _AppChip(
                    name: name,
                    icon: appView.launch?.icon,
                    tooltip: l.appViewChipTip(name, nameOrId(session.peerName, session.peerId)),
                  ),
                  _divider(t),
                  _PillButton(
                    key: const ValueKey('app-view-full-desktop'),
                    icon: Icons.desktop_windows_outlined,
                    label: l.appViewFullDesktop,
                    tooltip: l.appViewFullDesktopTip,
                    onPressed: onFullDesktop,
                  ),
                  if (mapping != null)
                    _PillButton(
                      key: const ValueKey('app-view-key-mapping'),
                      icon: Icons.keyboard_command_key_rounded,
                      label: l.appViewKeyMappingLabel(kCommandKey),
                      tooltip: mapping.enabled
                          ? l.appViewKeyMappingOnTip(kCommandKey, appViewWinKeyName())
                          : l.appViewKeyMappingOffTip(kCommandKey, appViewWinKeyName()),
                      selected: mapping.enabled,
                      toggled: mapping.enabled,
                      onPressed: () {
                        unawaited(appView.setKeyMapping(!mapping.enabled));
                        onActionDone();
                      },
                    ),
                  _divider(t),
                  ValueListenableBuilder<bool>(
                    valueListenable: window.fullscreen,
                    builder: (context, full, _) => KdIconButton(
                      key: const ValueKey('app-view-fullscreen'),
                      icon: full ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
                      tooltip: full
                          ? '${l.sessionExitFullscreen}\n${l.sessionExitFullscreenHint}'
                          : l.sessionFullscreen,
                      selected: full,
                      onPressed: () {
                        unawaited(window.setFullscreen(!full));
                        onActionDone();
                      },
                    ),
                  ),
                  KdIconButton(
                    key: const ValueKey('session-toolbar-pin'),
                    icon: view.toolbarPinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                    tooltip: view.toolbarPinned ? l.sessionUnpinToolbar : l.sessionPinToolbar,
                    selected: view.toolbarPinned,
                    onPressed: () => view.toolbarPinned = !view.toolbarPinned,
                  ),
                  if (onCollapse case final collapse?)
                    KdIconButton(
                      key: const ValueKey('session-toolbar-collapse'),
                      icon: Icons.keyboard_arrow_up_rounded,
                      tooltip: '${l.sessionCollapseToolbar}\n${l.sessionCollapseToolbarHint}',
                      onPressed: collapse,
                    ),
                  _divider(t),
                  KdIconButton(
                    key: const ValueKey('app-view-end'),
                    icon: Icons.power_settings_new_rounded,
                    tooltip: '${l.appViewEnd}\n${l.appViewEndTip}',
                    tone: KdTone.danger,
                    onPressed: onEnd,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _divider(KdTokens t) => Container(
    width: 1,
    height: 18,
    margin: const EdgeInsets.symmetric(horizontal: 4),
    color: t.outline,
  );
}

/// The app the window is about: its picture and its name.
class _AppChip extends StatelessWidget {
  const _AppChip({required this.name, required this.icon, required this.tooltip});

  final String name;
  final Uint8List? icon;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Tooltip(
      message: tooltip,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppViewIcon(icon: icon, name: name.isEmpty ? '?' : name, size: 22),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 180),
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelLarge!.copyWith(
                  color: t.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A button with a small icon and a few words, for the two things the toolbar of
/// a remote app is for.
class _PillButton extends StatelessWidget {
  const _PillButton({
    super.key,
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.onPressed,
    this.selected = false,
    this.toggled,
  });

  final IconData icon;
  final String label;
  final String tooltip;
  final VoidCallback onPressed;

  /// Drawn as on.
  final bool selected;

  /// Told to assistive technology as the state of a switch, where it is one.
  final bool? toggled;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final fg = selected ? t.accent : t.textSecondary;
    return Tooltip(
      message: tooltip,
      child: KdHover(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => Semantics(
          button: true,
          toggled: toggled,
          label: label,
          child: InkResponse(
            onTap: onPressed,
            radius: 20,
            containedInkWell: true,
            highlightShape: BoxShape.rectangle,
            borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
            child: AnimatedContainer(
              duration: KdTokens.fast,
              height: KdTokens.compactControlHeight,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: selected
                    ? t.accentSoft
                    : (hovered ? t.textPrimary.withValues(alpha: 0.07) : Colors.transparent),
                borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 18, color: fg),
                  const SizedBox(width: 6),
                  Text(
                    label,
                    style: Theme.of(context).textTheme.labelLarge!.copyWith(
                      color: selected ? t.accent : t.textPrimary,
                      fontWeight: FontWeight.w500,
                      fontFeatures: KdTheme.tabularFigures,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
