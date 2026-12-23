import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/match_window_memory.dart';
import '../../util/labels.dart';
import '../../windowing/window_controls.dart';
import '../annotation/annotation_bar.dart';
import '../annotation/annotation_live.dart';
import '../camera/camera_live.dart';
import '../camera/camera_picker.dart';
import '../chat/chat_feed.dart';
import '../collaboration/collaboration_live.dart';
import '../collaboration/collaboration_panel.dart';
import '../collaboration/participant_style.dart';
import '../rdp/rdp_open.dart';
import '../voice/voice_live.dart';
import 'app_view_menu.dart';
import 'app_view_picker.dart';
import 'app_windows/app_window_open.dart';
import 'display_names.dart';
import 'display_text.dart';
import 'match_occupant_line.dart';
import 'session_app_view.dart';
import 'session_assist.dart';
import 'session_assist_controls.dart';
import 'session_clipboard.dart';
import 'session_codec.dart';
import 'session_control_switch.dart';
import 'session_displays.dart';
import 'session_elevation.dart';
import 'session_game_mode.dart';
import 'session_game_mode_menu.dart';
import 'session_input_method.dart';
import 'session_match_window.dart';
import 'session_second_screen_menu.dart';
import 'session_status.dart';
import 'session_streams.dart';
import 'session_view_state.dart';
import 'session_voice.dart';
import 'session_windows.dart';
import 'toolbar_dock.dart';
import 'toolbar_menu_button.dart';
import 'video_geometry.dart';
import 'virtual_display_sizes.dart';
import 'virtual_size_dialog.dart';

/// Floating toolbar of a session: display, quality, input, clipboard, panels,
/// full screen, information and disconnect.
class SessionToolbar extends StatefulWidget {
  const SessionToolbar({
    super.key,
    required this.session,
    required this.live,
    required this.view,
    required this.chat,
    required this.onDisconnect,
    required this.onMenuOpenChanged,
    required this.onActionDone,
    this.onCollapse,
    this.scopeNode,
    this.assist,
    this.elevation,
    this.onRequestElevation,
    this.voice,
    this.controlSwitch,
    this.onRequestControlSwitch,
    this.camera,
    this.onViewCamera,
    this.windows,
    this.annotation,
    this.collaboration,
    this.secondary = false,
    this.drag,
  });

  /// The toolbar of a window that shows one display next to the session's own
  /// tab: it keeps what belongs to this picture and leaves out the display
  /// choice, the panels and the features that live in the session's tab.
  final bool secondary;

  final RemoteSession session;
  final SessionLive live;
  final SessionViewState view;

  /// Live grants and assistance state; null for a session without the
  /// assistance interface, which keeps every control enabled.
  final SessionAssistLive? assist;

  /// The administrator-mode request of the session; null for a session that
  /// cannot have one. The entry in the "more" menu is there only while the
  /// other computer can switch to administrator mode.
  final ElevationLive? elevation;

  /// Asks the other side for administrator permission.
  final VoidCallback? onRequestElevation;

  /// The voice call of the session; null when there is no voice interface. The
  /// button is there only while the other side supports voice and this session
  /// is allowed to use it.
  final VoiceLive? voice;

  /// The request to swap who controls whom; null where the application cannot
  /// do it at all (the entry is then not there).
  final ControlSwitchLive? controlSwitch;

  /// Asks the other side to swap who controls whom.
  final VoidCallback? onRequestControlSwitch;

  /// The other computer's camera on this session; null where there is no camera
  /// interface. The entry is there only while the other side can show a camera
  /// and no rule forbids it.
  final CameraLive? camera;

  /// Opens the list of cameras (or the tab of the one that is open).
  final VoidCallback? onViewCamera;

  /// The Windows sessions of the other computer; null where the session has no
  /// such choice. The display menu lists them only while there is more than one.
  final WindowsSessionsLive? windows;

  /// The whiteboard of the session; null where there is none. The button is
  /// there only while the other side takes annotations and this session may use
  /// them.
  final AnnotationLive? annotation;

  /// The people in the session; null where there is no collaboration. While
  /// several are connected the toolbar shows who they are and who operates, and
  /// what changes the whole computer is left to whoever operates.
  final CollaborationLive? collaboration;

  /// The chat of the session: its unread count is shown on the chat button.
  final ChatFeed chat;
  final VoidCallback onDisconnect;

  /// Told when any menu of the toolbar opens or closes, so the page can keep
  /// the toolbar visible while one is open.
  final ValueChanged<bool> onMenuOpenChanged;

  /// Called after an action ran, to give keyboard focus back to the picture.
  final VoidCallback onActionDone;

  /// Puts the toolbar away behind its handle; without it the toolbar has no
  /// button for that.
  final VoidCallback? onCollapse;

  /// Focus scope of the toolbar, so the page can move keyboard focus into it.
  final FocusScopeNode? scopeNode;

  /// Moves the toolbar along the top edge; without it the toolbar has no grip.
  final ToolbarDrag? drag;

  @override
  State<SessionToolbar> createState() => _SessionToolbarState();
}

class _SessionToolbarState extends State<SessionToolbar> {
  int _openMenus = 0;
  bool _addingVirtual = false;

  /// The display menu, which the menu of one display closes once it was used.
  final MenuController _displaysController = MenuController();

  /// The display whose actions menu is open.
  int? _actionsOf;

  /// Why what changes the whole computer is not for this viewer now: several
  /// people are connected and somebody else (or nobody) is operating.
  String? _sharedWhy(AppLocalizations l) =>
      (widget.collaboration?.restricted ?? false) ? l.collabRestrictedWhy : null;

  SessionDisplayViews? get _views => SessionDisplayViews.of(widget.session);
  SessionMatchWindow? get _match => SessionMatchWindow.of(widget.session);
  SessionAppView? get _app => SessionAppView.of(widget.session);

  void _menuOpenChanged(bool open) {
    _openMenus += open ? 1 : -1;
    widget.onMenuOpenChanged(_openMenus > 0);
    // Keyboard focus goes back to the picture when the last menu is gone.
    if (!open && _openMenus <= 0) widget.onActionDone();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final session = widget.session;
    final view = widget.view;
    final window = WindowScope.of(context);

    final base = Theme.of(context);
    final text = base.textTheme;
    // Menus open from this toolbar: compact rows, flat sliders.
    final themed = base.copyWith(
      menuButtonTheme: MenuButtonThemeData(
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll(Size(0, 36)),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 12),
          ),
          textStyle: WidgetStatePropertyAll(
            text.bodyMedium!.copyWith(fontWeight: FontWeight.w500),
          ),
          foregroundColor: WidgetStatePropertyAll(t.textPrimary),
          iconColor: WidgetStatePropertyAll(t.textSecondary),
          overlayColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.hovered) || s.contains(WidgetState.focused)
                ? t.textPrimary.withValues(alpha: 0.07)
                : null,
          ),
        ),
      ),
      sliderTheme: SliderThemeData(
        trackHeight: 4,
        activeTrackColor: t.accent,
        inactiveTrackColor: t.outline,
        thumbColor: t.accent,
        overlayColor: t.accent.withValues(alpha: 0.12),
        tickMarkShape: SliderTickMarkShape.noTickMark,
        showValueIndicator: ShowValueIndicator.never,
      ),
    );

    return Theme(
      data: themed,
      child: Semantics(
        container: true,
        label: l.sessionToolbarLabel,
        child: FocusScope(
          node: widget.scopeNode,
          onKeyEvent: (node, event) {
            if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
              widget.onActionDone();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: Container(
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
              listenable: Listenable.merge([
                view,
                widget.live.viewOnly,
                widget.live.displays,
                widget.live.activeDisplay,
                widget.live.canAddVirtualDisplay,
                _views,
                _match,
                _app,
                window.fullscreen,
                widget.chat,
                widget.assist?.granted,
                widget.voice,
                widget.windows,
                widget.annotation,
                widget.collaboration,
                sessionGameMode(session),
              ]),
              builder: (context, _) {
                // The screen of a remote app is not one the tab can show: it has its
                // window, and the menu of displays leaves it out.
                final displays = SessionDisplayViews.normalDisplays(widget.live.displays.value);
                final viewOnly = widget.live.viewOnly.value;
                final assist = widget.assist;
                final canInput = assistAllows(assist, SessionPermission.input);
                final canFiles = assistAllowsAny(assist, const [
                  SessionPermission.fileRead,
                  SessionPermission.fileWrite,
                ]);
                final canChat = assistAllows(assist, SessionPermission.chat);
                final voice = widget.voice;
                // Nothing to offer without the other side's support or this
                // session's permission; a call that is on keeps its controls.
                final showVoice =
                    voice != null &&
                    voice.available &&
                    (assistAllows(assist, SessionPermission.voice) || !voice.idle);
                final voiceBlockedWhy = widget.windows?.voiceBlockedReason(l);
                String gated(String tip, bool allowed) => gatedTooltip(l, tip, allowed: allowed);
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.drag case final drag?) ToolbarGrip(drag: drag),
                    if (widget.collaboration case final collaboration?) ...[
                      CollaborationButton(
                        live: collaboration,
                        // The roster joins the call only where the toolbar does.
                        voice: showVoice && (voiceBlockedWhy == null || !voice.idle) ? voice : null,
                        onOpenChanged: _menuOpenChanged,
                      ),
                      if (collaboration.multi) _divider(t),
                    ],
                    if (!widget.secondary && widget.windows != null)
                      WindowsSessionChip(
                        live: widget.windows!,
                        onPressed: _offersDisplayMenu(displays) ? _displaysController.open : null,
                      ),
                    if (_offersDisplayMenu(displays)) _displayMenu(l, displays),
                    _scaleMenu(l),
                    _qualityMenu(l),
                    GameModeMenuButton(
                      session: session,
                      view: view,
                      canInput: canInput,
                      viewOnly: viewOnly,
                      onOpenChanged: _menuOpenChanged,
                    ),
                    PointerLockButton(
                      session: session,
                      canInput: canInput,
                      viewOnly: viewOnly,
                      onActionDone: widget.onActionDone,
                    ),
                    _divider(t),
                    _action(
                      KdIconButton(
                        icon: viewOnly ? Icons.visibility_rounded : Icons.visibility_outlined,
                        tooltip: gated(
                          '${l.sessionToolbarViewOnly}\n'
                          '${viewOnly ? l.sessionViewOnlyOnHint : l.sessionViewOnlyOffHint}',
                          canInput,
                        ),
                        selected: viewOnly,
                        onPressed: canInput
                            ? () => unawaited(session.setViewOnly(!viewOnly))
                            : null,
                      ),
                    ),
                    _inputSourceButton(l, canInput: canInput),
                    _clipboardButton(l),
                    if (assist != null && !widget.secondary) ...[
                      _divider(t),
                      AudioControl(assist: assist, onOpenChanged: _menuOpenChanged),
                      PrivacyControl(
                        assist: assist,
                        view: view,
                        onOpenChanged: _menuOpenChanged,
                      ),
                    ],
                    if (!widget.secondary) ...[
                      _divider(t),
                      // A panel that is open can always be closed.
                      _action(
                        KdIconButton(
                          icon: Icons.folder_open_rounded,
                          tooltip: gated(l.sessionFiles, canFiles || view.filesOpen),
                          selected: view.filesOpen,
                          onPressed: canFiles || view.filesOpen
                              ? () => view.filesOpen = !view.filesOpen
                              : null,
                        ),
                      ),
                      KdIconButton(
                        key: const ValueKey('session-chat-button'),
                        icon: widget.chat.grouped
                            ? Icons.forum_outlined
                            : Icons.chat_bubble_outline_rounded,
                        tooltip: gated(
                          widget.chat.grouped ? l.chatGroupTitle : l.sessionChat,
                          canChat || view.chatOpen,
                        ),
                        selected: view.chatOpen,
                        badge: widget.chat.unread > 0 && !view.chatOpen
                            ? KdCountBadge(widget.chat.unread)
                            : null,
                        onPressed: canChat || view.chatOpen
                            ? () => view.chatOpen = !view.chatOpen
                            : null,
                      ),
                    ],
                    if (showVoice)
                      VoiceToolbarControl(
                        live: voice,
                        collaboration: widget.collaboration,
                        onDone: widget.onActionDone,
                        blockedWhy: voiceBlockedWhy,
                      ),
                    if (widget.annotation case final annotation?)
                      AnnotationToolbarControl(
                        live: annotation,
                        onChanged: (_) => widget.onActionDone(),
                      ),
                    _divider(t),
                    ValueListenableBuilder<bool>(
                      valueListenable: window.fullscreen,
                      builder: (context, full, _) => _action(
                        KdIconButton(
                          icon: full ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
                          tooltip: full
                              ? '${l.sessionExitFullscreen}\n${l.sessionExitFullscreenHint}'
                              : l.sessionFullscreen,
                          selected: full,
                          onPressed: () => unawaited(window.setFullscreen(!full)),
                        ),
                      ),
                    ),
                    _infoMenu(l),
                    _moreMenu(l, canInput: canInput, viewOnly: viewOnly),
                    _divider(t),
                    // What the toolbar itself does: stay out, or go away.
                    KdIconButton(
                      key: const ValueKey('session-toolbar-pin'),
                      icon: view.toolbarPinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                      tooltip: view.toolbarPinned ? l.sessionUnpinToolbar : l.sessionPinToolbar,
                      selected: view.toolbarPinned,
                      onPressed: () => view.toolbarPinned = !view.toolbarPinned,
                    ),
                    if (widget.onCollapse case final collapse?)
                      KdIconButton(
                        key: const ValueKey('session-toolbar-collapse'),
                        icon: Icons.keyboard_arrow_up_rounded,
                        tooltip: '${l.sessionCollapseToolbar}\n${l.sessionCollapseToolbarHint}',
                        onPressed: collapse,
                      ),
                    _divider(t),
                    KdIconButton(
                      icon: Icons.power_settings_new_rounded,
                      tooltip: l.sessionDisconnect,
                      tone: KdTone.danger,
                      onPressed: widget.onDisconnect,
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  /// The Windows sessions to choose from, when the other computer has several.
  bool get _hasWindowSessions => widget.windows?.multiple ?? false;

  /// The display menu is there for displays, a virtual display or the screen
  /// that matches the window, and for the Windows sessions of the other computer.
  bool _offersDisplayMenu(List<RemoteDisplay> displays) =>
      !widget.secondary &&
      (displays.length > 1 ||
          widget.live.canAddVirtualDisplay.value ||
          (_match?.state.supported ?? false) ||
          offersPeerSecondScreen(widget.session) ||
          (_app?.supported ?? false) ||
          _hasWindowSessions);

  Widget _divider(KdTokens t) => Container(
    width: 1,
    height: 18,
    margin: const EdgeInsets.symmetric(horizontal: 4),
    color: t.outline,
  );

  /// Wraps a button so that keyboard focus returns to the picture after use.
  Widget _action(KdIconButton b) => KdIconButton(
    key: b.key,
    icon: b.icon,
    tooltip: b.tooltip,
    selected: b.selected,
    tone: b.tone,
    badge: b.badge,
    onPressed: b.onPressed == null
        ? null
        : () {
            b.onPressed!();
            widget.onActionDone();
          },
  );

  Widget _check(bool on) => SizedBox(
    width: 18,
    child: on ? const Icon(Icons.check_rounded, size: 18) : null,
  );

  Widget _displayMenu(AppLocalizations l, List<RemoteDisplay> displays) {
    final views = _views;
    final multi = views?.multi ?? false;
    final tiled = views?.tiled ?? false;
    final active = tiled ? null : widget.live.currentDisplay?.id;
    final canAdd = views != null && widget.live.canAddVirtualDisplay.value;
    final match = _match;
    final offersMatch = match != null && match.state.supported;
    final offersPeerSecond = offersPeerSecondScreen(widget.session);
    final app = _app;
    final offersApp = app != null && app.supported;
    // A host that cannot send several displays at once, or whose app is too old
    // to do it for a match, shows nothing but the screen of the match while it
    // is up.
    final onlyMatch = match?.showsOnlyScreen ?? false;
    // While the match is made, resized or put back, the other computer's
    // screens are in the middle of a change: choosing a display, tiling,
    // opening a display in a tab or window are discarded by the matching until
    // it is done, and a virtual display or a remote app would meet a layout
    // that is about to change. Those rows say so and wait.
    final busy = match?.blocksInput ?? false;
    final busyWhy = busy ? l.sessionMatchBusyWhy : null;
    final entries = displayEntries(l, displays, matchedId: match?.state.display?.id);
    // The sessions come first: they say whose desktop the displays are of. A
    // lone display of the only choice is not worth a row.
    final sessions = widget.windows;
    final withSessions = _hasWindowSessions;
    final withDisplays =
        displays.length > 1 || canAdd || offersMatch || offersPeerSecond || offersApp;
    return ToolbarMenuButton(
      controller: _displaysController,
      icon: Icons.desktop_windows_outlined,
      tooltip: withSessions
          ? (withDisplays ? l.sessionToolbarDisplaysAndSessions : l.winSessionSwitchTip)
          : l.sessionToolbarDisplays,
      active: tiled,
      onOpenChanged: _menuOpenChanged,
      children: [
        if (withSessions) ...[
          ...windowsSessionMenuEntries(
            context,
            sessions!,
            onChoose: (c) => unawaited(_selectWindowsSession(c)),
          ),
          if (withDisplays) ...[
            const Divider(height: 8),
            _menuHeader(l.sessionDisplaysSection),
          ],
        ],
        for (final entry in (withSessions && !withDisplays ? const <DisplayEntry>[] : entries))
          _displayEntry(
            l,
            entry,
            selected: entry.display.id == active,
            multi: multi,
            // Its own screen is what the host shows.
            waitsWhy: busyWhy ?? (onlyMatch && !entry.isMatch ? l.sessionMatchOldHost : null),
            windowWhy: busyWhy ?? (onlyMatch ? l.sessionMatchOldHost : null),
          ),
        if (multi && entries.length > 1) ...[
          const Divider(height: 8),
          _tiledEntry(
            l,
            tiled: tiled,
            waitsWhy: busyWhy ?? (onlyMatch ? l.sessionMatchOldHost : null),
          ),
        ],
        if (canAdd || offersMatch || offersPeerSecond) const Divider(height: 8),
        if (canAdd) _addVirtualEntry(l, sharedWhy: _sharedWhy(l) ?? busyWhy),
        if (offersMatch) ..._matchEntries(l, match, sharedWhy: _sharedWhy(l)),
        if (offersPeerSecond) ...[
          if (offersMatch) const Divider(height: 8),
          PeerSecondScreenMenu(
            key: const ValueKey('peer-second-screen'),
            session: widget.session,
            onDone: widget.onActionDone,
          ),
        ],
        if (offersApp) ...[
          const Divider(height: 8),
          ...appViewMenuEntries(
            context,
            app,
            AppViewMenuActions(
              onPick: () => unawaited(_pickApp()),
              onTakeOver: () => unawaited(_pickApp(takeOver: true)),
              onShowWindow: () => unawaited(_showAppWindow()),
              onEnd: () => unawaited(_endApp()),
            ),
            multiDisplay: multi,
            dimmedStyle: _dimmedStyle(),
            sharedWhy: _sharedWhy(l) ?? busyWhy,
          ),
        ],
      ],
    );
  }

  String _appWindowTitle(String name) => context.l10n.appViewWindowTitle(name);

  /// Lists the apps of the other computer and opens the one that is chosen in a
  /// window of its own. With [takeOver] it ends the remote app somebody else has
  /// first.
  Future<void> _pickApp({bool takeOver = false}) async {
    final app = _app;
    if (app == null) return;
    final controls = WindowScope.of(context);
    final view = View.maybeOf(context);
    final peerName = nameOrId(widget.session.peerName, widget.session.peerId);
    _displaysController.close();
    final chosen = await showAppViewPicker(
      context,
      appView: app,
      peerName: peerName,
      takeOver: takeOver,
    );
    if (chosen != null) {
      await app.open(
        chosen,
        controls: controls,
        title: _appWindowTitle,
        takeOver: takeOver,
        view: view,
        // Where the app has more than one window and nothing was chosen before, the
        // person is asked which to open here.
        chooseWindows: (plan) => mounted
            ? askWhichWindows(context, chosen, plan)
            : Future.value(frontWindowChoice(plan)),
      );
    }
    widget.onActionDone();
  }

  Future<void> _showAppWindow() async {
    await _app?.showWindow(WindowScope.of(context), _appWindowTitle);
  }

  Future<void> _endApp() async {
    await _app?.endAndClose(WindowScope.of(context));
    widget.onActionDone();
  }

  /// A small title over a part of the display menu that has a part before it.
  Widget _menuHeader(String title) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
    child: Text(
      title,
      style:
          Theme.of(
            context,
          ).textTheme.labelMedium!.copyWith(
            color: context.kd.textTertiary,
            fontWeight: FontWeight.w600,
          ),
    ),
  );

  /// Switches to another Windows session of the other computer. How the
  /// picture follows is told by the notice under the toolbar; a choice that did
  /// not work is told here.
  Future<void> _selectWindowsSession(WindowsSessionCandidate candidate) async {
    final windows = widget.windows;
    if (windows == null) return;
    final l = context.l10n;
    await windows.select(candidate);
    final error = windows.error;
    if (error != null) {
      windows.clearError();
      if (mounted) showKdToast(context, windowsSessionErrorText(l, error), tone: KdTone.danger);
    }
    widget.onActionDone();
  }

  /// "All displays side by side". Greyed where [waitsWhy] says why it cannot be
  /// used now: the host shows nothing but the screen of the match, or the match
  /// is being changed.
  Widget _tiledEntry(AppLocalizations l, {required bool tiled, required String? waitsWhy}) {
    final item = MenuItemButton(
      key: const ValueKey('display-menu-tiled'),
      leadingIcon: _check(tiled),
      trailingIcon: const Icon(Icons.grid_view_rounded, size: 18),
      onPressed: waitsWhy != null ? null : () => unawaited(_setTiled(!tiled)),
      style: waitsWhy != null ? _dimmedStyle() : null,
      child: Text(l.sessionDisplayTiled),
    );
    return waitsWhy != null ? Tooltip(message: waitsWhy, child: item) : item;
  }

  /// Greys a menu row that cannot be used now.
  ButtonStyle _dimmedStyle() {
    final t = context.kd;
    return ButtonStyle(
      foregroundColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.disabled) ? t.textTertiary : t.textPrimary,
      ),
      iconColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.disabled) ? t.textTertiary : t.textSecondary,
      ),
    );
  }

  /// One row of the display menu: the display, and next to it a "more" menu
  /// (also on a right click) with what can be done with it. [waitsWhy] is why
  /// the row cannot be used now, if it cannot, and is in its tooltip;
  /// [windowWhy] says the same of opening a display in a tab or window of its
  /// own.
  Widget _displayEntry(
    AppLocalizations l,
    DisplayEntry entry, {
    required bool selected,
    required bool multi,
    required String? waitsWhy,
    required String? windowWhy,
  }) {
    final d = entry.display;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final item = MenuItemButton(
      key: ValueKey('display-item-${d.id}'),
      leadingIcon: _check(selected),
      onPressed: waitsWhy != null ? null : () => unawaited(_selectDisplay(d.id)),
      style: waitsWhy != null ? _dimmedStyle() : null,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240),
            child: Text(entry.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          const SizedBox(width: 8),
          Text(
            '${d.width}×${d.height}',
            style: text.bodySmall!.copyWith(
              color: t.textTertiary,
              fontFeatures: KdTheme.tabularFigures,
            ),
          ),
          if (d.primary) ...[
            const SizedBox(width: 8),
            _DisplayTag(label: l.sessionDisplayPrimary, tone: _TagTone.neutral),
          ],
          if (entry.isMatch) ...[
            const SizedBox(width: 6),
            _DisplayTag(
              label: l.sessionDisplayMatchTag,
              icon: Icons.aspect_ratio_rounded,
              tone: _TagTone.accent,
            ),
          ] else if (entry.isVirtual) ...[
            const SizedBox(width: 6),
            _DisplayTag(
              label: l.sessionDisplayVirtualTag,
              icon: Icons.add_to_queue_rounded,
              tone: _TagTone.accent,
            ),
          ],
        ],
      ),
    );
    if (waitsWhy != null) return Tooltip(message: waitsWhy, child: item);
    if (!multi && !entry.removable) return item;
    return GestureDetector(
      onSecondaryTapUp: (details) => unawaited(
        _showDisplayActions(
          entry,
          multi: multi,
          windowWhy: windowWhy,
          anchor: details.globalPosition & Size.zero,
        ),
      ),
      child: Row(
        children: [
          Expanded(child: item),
          // The same menu, from a button next to the row.
          Builder(
            builder: (context) => KdIconButton(
              key: ValueKey('display-more-${d.id}'),
              icon: Icons.more_horiz_rounded,
              tooltip: l.sessionDisplayMore,
              selected: _actionsOf == d.id,
              onPressed: () {
                final box = context.findRenderObject()! as RenderBox;
                unawaited(
                  _showDisplayActions(
                    entry,
                    multi: multi,
                    windowWhy: windowWhy,
                    anchor: box.localToGlobal(Offset.zero) & box.size,
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Opens the menu of what can be done with display [d], at [anchor] (a point
  /// or the button's area, in window coordinates).
  ///
  /// It is a menu of its own, not one of the display menu: moving the pointer
  /// over the rows of the display menu does not close it. It closes on a click
  /// outside it or Esc, keeps the toolbar out while it is up, and is kept
  /// inside the window.
  Future<void> _showDisplayActions(
    DisplayEntry entry, {
    required bool multi,
    required String? windowWhy,
    required Rect anchor,
  }) async {
    final d = entry.display;
    final l = context.l10n;
    final t = context.kd;
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final local = overlay.globalToLocal(anchor.topLeft) & anchor.size;
    Widget label(IconData icon, String text, {Color? color}) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18, color: color ?? t.textSecondary),
        const SizedBox(width: 12),
        Flexible(
          child: Text(
            text,
            overflow: TextOverflow.ellipsis,
            style: color == null ? null : TextStyle(color: color),
          ),
        ),
      ],
    );
    final sharedWhy = _sharedWhy(l);
    setState(() => _actionsOf = d.id);
    _menuOpenChanged(true);
    final _DisplayAction? action;
    try {
      action = await showMenu<_DisplayAction>(
        context: context,
        position: RelativeRect.fromRect(local, Offset.zero & overlay.size),
        items: [
          if (multi)
            for (final (action, id, icon, text) in [
              (
                _DisplayAction.openWindow,
                'window',
                Icons.open_in_new_rounded,
                l.sessionDisplayOpenWindow,
              ),
              (_DisplayAction.openTab, 'tab', Icons.tab_rounded, l.sessionDisplayOpenTab),
            ])
              PopupMenuItem(
                key: ValueKey('display-open-$id-${d.id}'),
                value: action,
                height: 36,
                enabled: windowWhy == null,
                child: windowWhy != null
                    ? Tooltip(
                        message: windowWhy,
                        child: label(icon, text, color: t.textTertiary),
                      )
                    : label(icon, text),
              ),
          if (entry.removable)
            PopupMenuItem(
              key: ValueKey('display-remove-virtual-${d.id}'),
              value: _DisplayAction.removeVirtual,
              height: 36,
              enabled: sharedWhy == null,
              child: sharedWhy == null
                  ? label(
                      Icons.remove_circle_outline_rounded,
                      l.sessionDisplayRemoveVirtual,
                      color: t.danger,
                    )
                  : Tooltip(
                      message: sharedWhy,
                      child: label(
                        Icons.remove_circle_outline_rounded,
                        l.sessionDisplayRemoveVirtual,
                        color: t.textTertiary,
                      ),
                    ),
            ),
        ],
      );
    } finally {
      if (mounted) {
        setState(() => _actionsOf = null);
        _menuOpenChanged(false);
      }
    }
    if (!mounted) return;
    if (action != null) _displaysController.close();
    switch (action) {
      case _DisplayAction.openWindow:
      case _DisplayAction.openTab:
        await _openDisplay(entry, inTab: action == _DisplayAction.openTab);
      case _DisplayAction.removeVirtual:
        await _removeVirtual(d);
      case null:
        break;
    }
  }

  /// "Add virtual display": this screen's own resolution and the usual ones
  /// first, then groups of sizes by what they are for, then a size of one's own.
  Widget _addVirtualEntry(AppLocalizations l, {String? sharedWhy}) {
    if (sharedWhy != null) {
      // With several people connected, whoever operates changes the displays.
      return Tooltip(
        message: sharedWhy,
        child: MenuItemButton(
          key: const ValueKey('display-add-virtual'),
          leadingIcon: const Icon(Icons.add_to_queue_rounded),
          style: _dimmedStyle(),
          child: Text(l.sessionDisplayAddVirtual),
        ),
      );
    }
    if (_addingVirtual) {
      return MenuItemButton(
        leadingIcon: const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        child: Text(l.sessionDisplayAddingVirtual),
      );
    }
    final view = View.maybeOf(context);
    final screen = view == null ? Size.zero : screenSizeOf(view);
    final own = screen.isEmpty ? null : (screen.width.round(), screen.height.round());
    // The sizes of a group, without this screen's own (it is listed first).
    Iterable<VirtualSizePreset> presetsOf(VirtualSizeGroup group) => [
      for (final preset in kVirtualSizePresets[group]!)
        if ((preset.width, preset.height) != own && virtualSizeFits(preset.width, preset.height))
          preset,
    ];
    return SubmenuButton(
      key: const ValueKey('display-add-virtual'),
      leadingIcon: const Icon(Icons.add_to_queue_rounded),
      menuChildren: [
        _menuHeader(l.sessionVirtualGroupCommon),
        if (own != null && virtualSizeFits(own.$1, own.$2))
          _virtualSizeItem(l, own.$1, own.$2, isOwn: true),
        for (final preset in presetsOf(VirtualSizeGroup.common))
          _virtualSizeItem(l, preset.width, preset.height, tag: preset.tag),
        const Divider(height: 8),
        _menuHeader(l.sessionVirtualGroupMore),
        for (final group in VirtualSizeGroup.values.skip(1))
          if (presetsOf(group).isNotEmpty)
            SubmenuButton(
              key: ValueKey('display-add-virtual-group-${group.name}'),
              menuChildren: [
                for (final preset in presetsOf(group))
                  _virtualSizeItem(l, preset.width, preset.height, tag: preset.tag),
              ],
              child: Text(virtualSizeGroupText(l, group)),
            ),
        const Divider(height: 8),
        MenuItemButton(
          key: const ValueKey('display-add-virtual-custom'),
          leadingIcon: const Icon(Icons.straighten_rounded),
          onPressed: () => unawaited(_addCustomVirtual(own)),
          child: Text(l.sessionVirtualCustomEntry),
        ),
      ],
      child: Text(l.sessionDisplayAddVirtual),
    );
  }

  /// One size of the add menu: the size, then what it is for and its shape.
  Widget _virtualSizeItem(
    AppLocalizations l,
    int width,
    int height, {
    VirtualSizeTag? tag,
    bool isOwn = false,
  }) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final hint = isOwn ? aspectRatioLabel(width, height) : virtualSizeHint(l, width, height, tag);
    return MenuItemButton(
      key: ValueKey('display-add-virtual-${width}x$height'),
      onPressed: () => unawaited(_addVirtual(width, height)),
      child: SizedBox(
        width: 268,
        child: isOwn
            ? Row(
                children: [
                  Expanded(child: Text(l.sessionDisplayVirtualLocal(width, height))),
                  if (hint != null) ...[
                    const SizedBox(width: 12),
                    Text(hint, style: text.bodySmall!.copyWith(color: t.textTertiary)),
                  ],
                ],
              )
            : Row(
                children: [
                  Text(
                    '$width×$height',
                    style: const TextStyle(fontFeatures: KdTheme.tabularFigures),
                  ),
                  if (hint != null) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        hint,
                        textAlign: TextAlign.end,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall!.copyWith(color: t.textTertiary),
                      ),
                    ),
                  ],
                ],
              ),
      ),
    );
  }

  /// Asks for a size and adds a virtual display of it.
  Future<void> _addCustomVirtual((int, int)? own) async {
    final size = await showDialog<(int, int)>(
      context: context,
      builder: (_) => VirtualSizeDialog(
        initialWidth: own != null && virtualSizeFits(own.$1, own.$2) ? own.$1 : 1920,
        initialHeight: own != null && virtualSizeFits(own.$1, own.$2) ? own.$2 : 1080,
      ),
    );
    if (!mounted) return;
    if (size == null) {
      widget.onActionDone();
      return;
    }
    await _addVirtual(size.$1, size.$2);
  }

  /// The switch for matching the window, and its HiDPI option. A press closes
  /// the menu, so that the same place is not pressed again by a click that was
  /// meant for the picture; the card over the picture says what comes of it,
  /// and the menu, when it is opened again, says it in the subtitle: what size
  /// it made, why it cannot be used, or at which step it is. While the screen is
  /// being made the switch is on and a press cancels it. Where somebody else
  /// has the matching, it says who, and a row below offers to take it over.
  List<Widget> _matchEntries(
    AppLocalizations l,
    SessionMatchWindow match, {
    String? sharedWhy,
  }) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final state = match.state;
    final phase = match.phase;
    // The switch shows what is wanted: on while it is being turned on, also
    // where it is a takeover, which has a row of its own.
    final on = match.switchedOn || match.takingOver;
    final occupied = match.occupied;
    final holder = match.occupant;
    final holderName = holder == null ? null : participantName(l, holder);
    final restoring = phase == MatchWindowPhase.canceling || phase == MatchWindowPhase.closing;
    // With several people connected it is for whoever operates.
    final usable =
        match.canCancel || (state.available || match.switchedOn) && sharedWhy == null && !restoring;
    final display = state.display;
    final unavailable = l.sessionMatchUnavailable(matchWindowReasonText(l, state.unavailableCode));
    // Somebody having it is the reason that counts, also while several people
    // are connected: the row below says what that means for this viewer.
    final reason = occupied
        ? (holderName == null ? unavailable : l.sessionMatchOccupiedBy(holderName))
        : sharedWhy ?? unavailable;
    final pause = match.pause;
    final target = match.target;
    final subtitle = switch (phase) {
      MatchWindowPhase.canceling => l.sessionMatchCanceling,
      MatchWindowPhase.closing => l.sessionMatchClosing,
      MatchWindowPhase.opening =>
        match.takingOver ? l.sessionMatchTakingOverCancel : l.sessionMatchStartingCancel,
      MatchWindowPhase.adjusting when target != null => l.sessionMatchAdjustingTo(
        target.width,
        target.height,
      ),
      _ =>
        !usable
            ? reason
            : display == null
            ? l.sessionMatchHint
            : switch (pause) {
                MatchPause.tiled => l.sessionMatchPausedTiled(display.width, display.height),
                MatchPause.elsewhere => l.sessionMatchPausedOther(display.width, display.height),
                null =>
                  display.hiDpi
                      ? l.sessionMatchSizeHiDpi(display.width, display.height)
                      : l.sessionMatchSize(display.width, display.height),
              },
    };
    final subtitleStyle = text.bodySmall!.copyWith(
      // The screen keeps its size, and the switch stays on: not an alarm, but
      // not the colour of one that follows.
      color: pause != null
          ? t.textSecondary
          : match.blocksInput && !restoring || on && display != null
          ? t.accent
          : t.textTertiary,
      fontFeatures: KdTheme.tabularFigures,
    );
    final row = MenuItemButton(
      key: const ValueKey('match-window-switch'),
      leadingIcon: match.blocksInput ? _busyIcon(t) : const Icon(Icons.aspect_ratio_rounded),
      style: _dimmedStyle(),
      onPressed: usable
          ? () => unawaited(match.canCancel ? match.cancel() : match.setOn(!on))
          : null,
      child: Padding(
        // The row that takes it over hangs under this one: each gets some air.
        padding: EdgeInsets.symmetric(vertical: occupied ? 5 : 0),
        child: SizedBox(
          width: 264,
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      l.sessionMatchTitle,
                      style: text.bodyMedium!.copyWith(
                        fontWeight: FontWeight.w500,
                        color: usable ? t.textPrimary : t.textTertiary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    if (occupied && holder != null && holderName != null)
                      MatchOccupantLine(
                        key: const ValueKey('match-window-occupant'),
                        person: holder,
                        name: holderName,
                        text: reason,
                        style: subtitleStyle,
                      )
                    else
                      Text(
                        subtitle,
                        key: const ValueKey('match-window-subtitle'),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: subtitleStyle,
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              // The row takes the click; the switch only shows the state.
              ExcludeSemantics(
                child: IgnorePointer(
                  child: Switch(value: on, onChanged: usable ? (_) {} : null),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final hiDpi = {
      MatchHiDpi.auto: l.sessionMatchHiDpiAuto,
      MatchHiDpi.on: l.sessionMatchHiDpiOn,
      MatchHiDpi.off: l.sessionMatchHiDpiOff,
    };
    // A choice made while the screen is being made or resized is kept and
    // applied when the picture of the new size is there.
    final later = phase == MatchWindowPhase.opening || phase == MatchWindowPhase.adjusting;
    return [
      Semantics(
        toggled: on,
        child: usable || restoring ? row : Tooltip(message: reason, child: row),
      ),
      if (occupied) _takeOverEntry(l, match, holderName),
      SubmenuButton(
        key: const ValueKey('match-window-hidpi'),
        leadingIcon: const Icon(Icons.hd_outlined),
        style: _dimmedStyle(),
        menuChildren: [
          if (usable) ...[
            if (later)
              Padding(
                key: const ValueKey('match-window-hidpi-later'),
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                child: SizedBox(
                  width: 232,
                  child: Text(
                    l.sessionMatchHiDpiLater,
                    style: text.bodySmall!.copyWith(color: t.textTertiary),
                  ),
                ),
              ),
            for (final MapEntry(:key, :value) in hiDpi.entries)
              MenuItemButton(
                key: ValueKey('match-window-hidpi-${key.name}'),
                leadingIcon: _check(match.hiDpi == key),
                onPressed: () => unawaited(match.setHiDpi(key)),
                child: Text(value),
              ),
          ],
        ],
        child: Text(
          l.sessionMatchHiDpiMenu(switch (match.hiDpi) {
            MatchHiDpi.auto => l.sessionMatchHiDpiAutoShort,
            MatchHiDpi.on => l.sessionMatchHiDpiOn,
            MatchHiDpi.off => l.sessionMatchHiDpiOff,
          }),
        ),
      ),
    ];
  }

  /// A small spinner in the place of an icon, as wide as an icon so that the
  /// words stay where they were.
  Widget _busyIcon(KdTokens t) => SizedBox(
    width: 24,
    height: 24,
    child: Center(
      child: SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2, color: t.accent),
      ),
    ),
  );

  /// The row that takes the matching over from the one who has it. It is for
  /// whoever operates (or the only person connected); anybody else sees it
  /// greyed out and is told to take control first. A press closes the menu and
  /// the card over the picture says that it is under way: the other side puts
  /// its windows back before it opens the new screen, which takes a few
  /// seconds. Opened again meanwhile, the row shows the same, and another press
  /// cancels.
  Widget _takeOverEntry(AppLocalizations l, SessionMatchWindow match, String? holderName) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final busy = match.takingOver;
    final allowed = match.canTakeOver;
    // Under way, the row is where it was pressed, so another press cancels.
    final cancelable = busy && match.canCancel;
    final usable = allowed && !busy || cancelable;
    final subtitle = busy
        ? l.sessionMatchTakingOverHint
        : !allowed
        ? l.sessionMatchTakeOverNeedControl
        : holderName == null
        ? l.sessionMatchTakeOverHintUnknown
        : l.sessionMatchTakeOverHint(holderName);
    final row = MenuItemButton(
      key: const ValueKey('match-window-takeover'),
      leadingIcon: busy
          ? _busyIcon(t)
          : Icon(Icons.swap_horiz_rounded, color: allowed ? t.accent : null),
      style: _dimmedStyle(),
      onPressed: usable ? () => unawaited(cancelable ? match.cancel() : match.takeOver()) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: SizedBox(
          width: 264,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                busy
                    ? (cancelable ? l.sessionMatchTakingOverCancel : l.sessionMatchTakingOver)
                    : l.sessionMatchTakeOver,
                style: text.bodyMedium!.copyWith(
                  fontWeight: FontWeight.w600,
                  color: allowed ? t.accent : t.textTertiary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                key: const ValueKey('match-window-takeover-subtitle'),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall!.copyWith(color: t.textTertiary),
              ),
            ],
          ),
        ),
      ),
    );
    return allowed ? row : Tooltip(message: l.sessionMatchTakeOverNeedControl, child: row);
  }

  Future<void> _selectDisplay(int id) async {
    final l = context.l10n;
    try {
      final views = _views;
      if (views != null) {
        await views.selectMain(id);
      } else {
        await widget.session.selectDisplay(id);
      }
    } on Object {
      if (mounted) showKdToast(context, l.sessionDisplayActionFailed, tone: KdTone.danger);
    }
  }

  Future<void> _setTiled(bool on) async {
    final views = _views;
    if (views == null) return;
    final l = context.l10n;
    // The marks of annotation belong to one display.
    if (on) widget.annotation?.exit();
    try {
      await views.setTiled(on);
    } on DisplayLimitReached {
      if (mounted) showKdToast(context, l.sessionDisplayLimit, tone: KdTone.warning);
    } on Object {
      if (mounted) showKdToast(context, l.sessionDisplayActionFailed, tone: KdTone.danger);
    }
  }

  Future<void> _openDisplay(DisplayEntry entry, {required bool inTab}) async {
    final views = _views;
    if (views == null) return;
    final l = context.l10n;
    final controls = WindowScope.of(context);
    final title = displayWindowTitle(l, widget.session, entry.name);
    try {
      if (inTab) {
        await views.openTab(entry.display.id, controls: controls, title: title);
      } else {
        await views.openWindow(entry.display.id, controls: controls, title: title);
      }
    } on DisplayLimitReached {
      if (mounted) showKdToast(context, l.sessionDisplayLimit, tone: KdTone.warning);
    } on Object {
      if (mounted) showKdToast(context, l.sessionDisplayActionFailed, tone: KdTone.danger);
    }
  }

  /// Asks for the virtual display. It is not shown by itself: it comes up in
  /// the list of displays, and the viewer chooses what to do with it.
  Future<void> _addVirtual(int width, int height) async {
    final views = _views;
    if (views == null || _addingVirtual) return;
    final l = context.l10n;
    setState(() => _addingVirtual = true);
    try {
      await views.addVirtualDisplay(width, height);
      if (mounted) showKdToast(context, l.sessionDisplayAddedVirtual);
    } on Object catch (error) {
      if (mounted) await _tellVirtualFailure(virtualDisplayErrorText(l, error));
    } finally {
      if (mounted) setState(() => _addingVirtual = false);
    }
  }

  Future<void> _tellVirtualFailure(String message) async {
    final l = context.l10n;
    await showDialog<void>(
      context: context,
      builder: (context) => KdDialog(
        title: l.sessionDisplayAddVirtualFailedTitle,
        icon: Icons.add_to_queue_rounded,
        tone: KdTone.warning,
        maxWidth: 440,
        actions: [
          FilledButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: Text(l.actionOk),
          ),
        ],
        child: Text(message),
      ),
    );
    widget.onActionDone();
  }

  Future<void> _removeVirtual(RemoteDisplay d) async {
    final views = _views;
    if (views == null) return;
    final l = context.l10n;
    try {
      await views.removeVirtualDisplay(d.id, controls: WindowScope.of(context));
    } on Object catch (error) {
      if (mounted) showKdToast(context, virtualDisplayErrorText(l, error), tone: KdTone.danger);
    }
  }

  Widget _scaleMenu(AppLocalizations l) {
    // While the tab shows the screen that matches the window, the picture fits
    // it by itself.
    final matching = _match?.following ?? false;
    final mode = matching ? VideoScaleMode.fit : widget.view.scaleMode;
    final entries = [
      (VideoScaleMode.fit, l.sessionScaleFit, Icons.fit_screen_outlined),
      (
        VideoScaleMode.original,
        l.sessionScaleOriginal,
        Icons.crop_free_rounded,
      ),
      (
        VideoScaleMode.stretch,
        l.sessionScaleStretch,
        Icons.open_in_full_rounded,
      ),
    ];
    // The tiled picture always fits the window.
    final tiled = _views?.tiled ?? false;
    return ToolbarMenuButton(
      icon: entries.firstWhere((e) => e.$1 == mode).$3,
      tooltip: matching
          ? l.sessionMatchScaleHint
          : tiled
          ? l.sessionDisplayTiledScaleHint
          : l.sessionToolbarScaleMode,
      enabled: !tiled && !matching,
      onOpenChanged: _menuOpenChanged,
      children: [
        for (final e in entries)
          MenuItemButton(
            leadingIcon: _check(e.$1 == mode),
            onPressed: () => widget.view.scaleMode = e.$1,
            child: Text(e.$2),
          ),
        const Divider(height: 8),
        Tooltip(
          message: l.sessionPrefThisSessionOnly,
          child: MenuItemButton(
            leadingIcon: _check(widget.view.showRemoteCursor),
            onPressed: () => widget.view.showRemoteCursor = !widget.view.showRemoteCursor,
            child: Text(l.sessionPrefShowCursor),
          ),
        ),
      ],
    );
  }

  Widget _qualityMenu(AppLocalizations l) {
    final q = widget.session.quality;
    // Game mode decides the frame rate and the bitrate: the choices are shown
    // as they were, greyed out, and come back when it goes off.
    final game = widget.session.gameMode.value;
    final byGame = game.enabled;
    final entries = [
      (QualityPreset.auto, l.sessionQualityAuto),
      (QualityPreset.speed, l.sessionQualitySpeed),
      (QualityPreset.balanced, l.sessionQualityBalanced),
      (QualityPreset.quality, l.sessionQualityQuality),
    ];
    return ToolbarMenuButton(
      icon: Icons.speed_rounded,
      tooltip: l.sessionToolbarQuality,
      onOpenChanged: _menuOpenChanged,
      children: [
        if (byGame) ...[_gameQualityNote(l, game), const Divider(height: 8)],
        for (final e in entries)
          MenuItemButton(
            closeOnActivate: false,
            leadingIcon: _check(e.$1 == q),
            style: byGame ? _dimmedStyle() : null,
            onPressed: byGame
                ? null
                : () {
                    unawaited(widget.session.setQuality(e.$1));
                    setState(() {});
                  },
            child: Text(e.$2),
          ),
        const Divider(height: 8),
        _CustomQuality(
          initial: q.kind == QualityKind.custom
              ? q
              : const QualityPreset.custom(fps: 30, kbps: 4000),
          selected: q.kind == QualityKind.custom,
          enabled: !byGame,
          label: l.sessionQualityCustom,
          fpsLabel: (v) => l.sessionQualityFps(v),
          bitrateLabel: (v) => l.sessionQualityBitrate(v),
          onChanged: (preset) {
            unawaited(widget.session.setQuality(preset));
            setState(() {});
          },
        ),
        if (CodecMenuEntry.offeredBy(widget.session)) ...[
          const Divider(height: 8),
          CodecMenuEntry(
            session: widget.session,
            stats: widget.live.stats,
            toastContext: context,
          ),
        ],
      ],
    );
  }

  /// What the top of the quality menu says while game mode is on: why the
  /// choices below are greyed out, and what game mode asks for instead.
  Widget _gameQualityNote(AppLocalizations l, GameModeStatus game) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Padding(
      key: const ValueKey('quality-game-note'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
      child: SizedBox(
        width: 260,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(Icons.sports_esports_rounded, size: 18, color: t.accent),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l.gameModeQualityNote,
                    style: text.bodySmall!.copyWith(color: t.textSecondary),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    gameModeTargetText(l, game),
                    style: text.bodySmall!.copyWith(
                      color: t.accent,
                      fontWeight: FontWeight.w600,
                      fontFeatures: KdTheme.tabularFigures,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The things used rarely: keyboard mode, the Ctrl+Alt+Del combination,
  /// recording, remote power, and putting the toolbar away for good. A red dot
  /// on the button tells while a recording runs.
  Widget _moreMenu(AppLocalizations l, {required bool canInput, required bool viewOnly}) {
    final session = widget.session;
    final view = widget.view;
    final assist = widget.assist;
    return ListenableBuilder(
      listenable: Listenable.merge([
        assist?.state,
        assist?.granted,
        view,
        widget.elevation,
        widget.controlSwitch,
        widget.windows,
        widget.collaboration,
      ]),
      builder: (context, _) {
        final recording = assist?.state.value.recordingPath != null;
        final sharedWhy = _sharedWhy(l);
        return ToolbarMenuButton(
          icon: Icons.more_horiz_rounded,
          tooltip: l.sessionToolbarMore,
          onOpenChanged: (open) {
            // What can be swapped may have changed since the menu was last open.
            if (open) unawaited(widget.controlSwitch?.refresh());
            _menuOpenChanged(open);
          },
          badge: recording ? const KdStatusDot(tone: KdTone.danger, size: 7) : null,
          children: [
            _keyboardModeEntry(l, enabled: canInput),
            InputMethodMenuEntry(session: session, view: view, enabled: canInput),
            if (macShortcutMappingApplies(session))
              MacShortcutMenuEntry(session: session, enabled: canInput),
            _swapButtonsEntry(l, enabled: canInput),
            _gatedEntry(
              l,
              allowed: canInput,
              child: MenuItemButton(
                leadingIcon: const Icon(Icons.security_rounded),
                onPressed: canInput && !viewOnly
                    ? () {
                        unawaited(session.sendCtrlAltDel());
                        showKdToast(this.context, l.sessionCtrlAltDelSent);
                      }
                    : null,
                child: Text(l.sessionCtrlAltDel),
              ),
            ),
            if (widget.elevation case final elevation? when elevation.supported)
              ElevationMenuEntry(
                live: elevation,
                inputAllowed: canInput,
                onRequest: () => widget.onRequestElevation?.call(),
              ),
            if (widget.controlSwitch case final controlSwitch?)
              ControlSwitchMenuEntry(
                live: controlSwitch,
                toastContext: this.context,
                blockedWhy: sharedWhy ?? widget.windows?.swapBlockedReason(l),
                note: sharedWhy,
                onRequest: () => widget.onRequestControlSwitch?.call(),
              ),
            if (widget.camera case final camera?)
              CameraMenuEntry(live: camera, onPressed: () => widget.onViewCamera?.call()),
            if (RdpMenuItem.offeredFor(session.peerPlatform))
              RdpMenuItem(
                peerId: session.peerId,
                name: nameOrId(session.peerName, session.peerId),
                iconSize: 24,
                allowed: assistAllows(assist, SessionPermission.tunnel),
              ),
            if (assist != null && !widget.secondary) ...[
              const Divider(height: 8),
              RecordMenuEntry(
                session: session,
                assist: assist,
                view: view,
                dialogContext: this.context,
                onDialogClosed: widget.onActionDone,
              ),
              PowerMenuEntry(
                assist: assist,
                view: view,
                collaboration: widget.collaboration,
                dialogContext: this.context,
                onDialogClosed: widget.onActionDone,
              ),
            ],
            const Divider(height: 8),
            Tooltip(
              message: l.sessionHideToolbarHint,
              child: MenuItemButton(
                leadingIcon: const Icon(Icons.visibility_off_outlined),
                onPressed: () {
                  view.toolbarHidden = true;
                  showKdToast(this.context, l.sessionToolbarHiddenNote);
                },
                child: Text(l.sessionHideToolbar),
              ),
            ),
          ],
        );
      },
    );
  }

  /// Says why an entry that is off cannot be used.
  Widget _gatedEntry(AppLocalizations l, {required bool allowed, required Widget child}) =>
      allowed ? child : Tooltip(message: l.sessionAssistNotAllowed, child: child);

  Widget _swapButtonsEntry(AppLocalizations l, {required bool enabled}) {
    final view = widget.view;
    if (!enabled) {
      return _gatedEntry(
        l,
        allowed: false,
        child: MenuItemButton(
          leadingIcon: const Icon(Icons.mouse_outlined),
          child: Text(l.sessionPrefSwapButtons),
        ),
      );
    }
    return Tooltip(
      message: l.sessionPrefThisSessionOnly,
      // The rows around it lead with an icon, so the state goes at the end.
      child: MenuItemButton(
        leadingIcon: const Icon(Icons.swap_horiz_rounded),
        trailingIcon: view.swapMouseButtons ? const Icon(Icons.check_rounded, size: 18) : null,
        onPressed: () => view.swapMouseButtons = !view.swapMouseButtons,
        child: Text(l.sessionPrefSwapButtons),
      ),
    );
  }

  Widget _keyboardModeEntry(AppLocalizations l, {required bool enabled}) {
    final mode = widget.session.keyboardMode;
    Widget item(KeyboardMode m, String title, String hint) => MenuItemButton(
      closeOnActivate: false,
      leadingIcon: _check(mode == m),
      onPressed: () {
        unawaited(widget.session.setKeyboardMode(m));
        setState(() {});
      },
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 260),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title),
            Text(
              hint,
              style: Theme.of(
                context,
              ).textTheme.bodySmall!.copyWith(color: context.kd.textTertiary),
            ),
          ],
        ),
      ),
    );
    if (!enabled) {
      return _gatedEntry(
        l,
        allowed: false,
        child: MenuItemButton(
          leadingIcon: const Icon(Icons.keyboard_outlined),
          child: Text(l.sessionToolbarKeyboard),
        ),
      );
    }
    return SubmenuButton(
      leadingIcon: const Icon(Icons.keyboard_outlined),
      menuChildren: [
        item(KeyboardMode.mapped, l.sessionKeyboardMapped, l.sessionKeyboardMappedHint),
        item(KeyboardMode.translate, l.sessionKeyboardTranslate, l.sessionKeyboardTranslateHint),
      ],
      child: Text(l.sessionToolbarKeyboard),
    );
  }

  Widget _clipboardButton(AppLocalizations l) {
    final clip = widget.session.clipboard;
    final allowed = assistAllowsAny(widget.assist, const [
      SessionPermission.clipboardRead,
      SessionPermission.clipboardWrite,
    ]);
    return StreamBuilder<bool>(
      stream: clip.enabledChanges,
      initialData: clip.enabled,
      builder: (context, snap) {
        final on = snap.data ?? clip.enabled;
        return StreamBuilder<ClipboardEvent>(
          stream: clip.events,
          builder: (context, _) {
            final last = clip.last;
            final lines = [
              on ? l.sessionClipboardOn : l.sessionClipboardOff,
              if (last != null)
                last.direction == ClipboardDirection.sent
                    ? l.sessionClipboardSent(last.summary)
                    : l.sessionClipboardReceived(last.summary),
            ];
            return _action(
              KdIconButton(
                key: const ValueKey('session-clipboard'),
                // Crossed out while sync is off, so the state reads at a glance.
                icon: on || !allowed
                    ? Icons.content_paste_rounded
                    : Icons.content_paste_off_rounded,
                tooltip: gatedTooltip(l, lines.join('\n'), allowed: allowed),
                selected: on && allowed,
                onPressed: allowed ? () => unawaited(_setClipboard(!on)) : null,
              ),
            );
          },
        );
      },
    );
  }

  /// Switches clipboard sync on or off at the user's request; the session
  /// remembers it for this device.
  Future<void> _setClipboard(bool enabled) async {
    final l = context.l10n;
    try {
      await SessionClipboard.of(widget.session).setEnabled(enabled);
    } on Object {
      if (mounted) showKdToast(context, l.sessionClipboardFailed, tone: KdTone.danger);
    }
  }

  /// The input source of the other computer, while its input method composes
  /// the text. A click switches it to the next one. Nothing is shown where the
  /// other computer has no source to report.
  Widget _inputSourceButton(AppLocalizations l, {required bool canInput}) {
    final session = widget.session;
    if (widget.view.inputMethodMode != InputMethodMode.remote) return const SizedBox.shrink();
    return StreamBuilder<RemoteInputSource?>(
      stream: session.remoteInputSourceChanges,
      initialData: session.remoteInputSource,
      builder: (context, snap) {
        final source = snap.data;
        if (source == null) return const SizedBox.shrink();
        return RemoteInputSourceButton(
          key: const ValueKey('session-input-source'),
          source: source,
          onPressed: canInput ? () => unawaited(_switchInputSource()) : null,
        );
      },
    );
  }

  Future<void> _switchInputSource() async {
    final l = context.l10n;
    try {
      await widget.session.switchRemoteInputSource();
    } on Object {
      if (mounted) showKdToast(context, l.sessionInputSourceSwitchFailed, tone: KdTone.danger);
    }
    widget.onActionDone();
  }

  Widget _infoMenu(AppLocalizations l) => ToolbarMenuButton(
    icon: Icons.info_outline_rounded,
    tooltip: l.sessionInfo,
    onOpenChanged: _menuOpenChanged,
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: SizedBox(
          width: 268,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SessionStatsTable(
                stats: widget.live.stats,
                sas: widget.session.sas,
                pathHint: true,
                peer: hasDistinctName(widget.session.peerName, widget.session.peerId)
                    ? '${widget.session.peerName} (${widget.session.peerId})'
                    : widget.session.peerId,
              ),
              const SizedBox(height: 6),
              ListenableBuilder(
                listenable: widget.view,
                builder: (context, _) => Row(
                  children: [
                    Expanded(
                      child: Text(
                        l.sessionInfoStatsOverlay,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    Switch(
                      value: widget.view.statsOverlay,
                      onChanged: (v) => widget.view.statsOverlay = v,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ],
  );
}

/// What the menu of a display offers.
enum _DisplayAction { openWindow, openTab, removeVirtual }

enum _TagTone { neutral, accent }

/// A small mark after a display in the list: the main one, a virtual one, the
/// one that matches the window.
class _DisplayTag extends StatelessWidget {
  const _DisplayTag({required this.label, required this.tone, this.icon});

  final String label;
  final _TagTone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final color = tone == _TagTone.accent ? t.accent : t.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: tone == _TagTone.accent ? t.accentSoft : t.surfaceSunken,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.labelSmall!.copyWith(color: color, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

class _CustomQuality extends StatefulWidget {
  const _CustomQuality({
    required this.initial,
    required this.selected,
    required this.enabled,
    required this.label,
    required this.fpsLabel,
    required this.bitrateLabel,
    required this.onChanged,
  });

  final QualityPreset initial;
  final bool selected;

  /// The sliders can be moved; off while game mode decides the quality.
  final bool enabled;
  final String label;
  final String Function(int) fpsLabel;
  final String Function(int) bitrateLabel;
  final ValueChanged<QualityPreset> onChanged;

  @override
  State<_CustomQuality> createState() => _CustomQualityState();
}

class _CustomQualityState extends State<_CustomQuality> {
  late double _fps = (widget.initial.fps ?? 30).toDouble();
  late double _kbps = (widget.initial.kbps ?? 4000).toDouble();

  void _commit() => widget.onChanged(
    QualityPreset.custom(fps: _fps.round(), kbps: _kbps.round()),
  );

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: SizedBox(
        width: 260,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.label,
              style: text.labelMedium!.copyWith(
                color: !widget.enabled
                    ? t.textTertiary
                    : widget.selected
                    ? t.accent
                    : t.textSecondary,
              ),
            ),
            Text(
              widget.fpsLabel(_fps.round()),
              style: text.bodySmall!.copyWith(color: widget.enabled ? null : t.textTertiary),
            ),
            Slider(
              key: const ValueKey('quality-custom-fps'),
              value: _fps,
              min: 5,
              max: 60,
              divisions: 11,
              onChanged: widget.enabled ? (v) => setState(() => _fps = v) : null,
              onChangeEnd: widget.enabled ? (_) => _commit() : null,
            ),
            Text(
              widget.bitrateLabel(_kbps.round()),
              style: text.bodySmall!.copyWith(color: widget.enabled ? null : t.textTertiary),
            ),
            Slider(
              key: const ValueKey('quality-custom-bitrate'),
              value: _kbps,
              min: 500,
              max: 20000,
              divisions: 39,
              onChanged: widget.enabled ? (v) => setState(() => _kbps = v) : null,
              onChangeEnd: widget.enabled ? (_) => _commit() : null,
            ),
          ],
        ),
      ),
    );
  }
}
