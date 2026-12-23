import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../brand.dart';
import '../l10n/l10n.dart';
import 'drop_target.dart';
import 'exit_fullscreen_key.dart';
import 'tab_strip.dart';
import 'title_bar.dart';
import 'window_chrome.dart';
import 'window_controls.dart';
import 'workspace.dart';

typedef TabContentBuilder = Widget Function(BuildContext context, TabState tab);

/// Everything inside one tabbed window: the tab strip, the optional banner,
/// the content of every tab, the drag feedback and the close confirmation.
class WindowShell extends StatefulWidget {
  const WindowShell({
    super.key,
    required this.workspace,
    required this.window,
    required this.tabBarPosition,
    required this.tabBuilder,
    this.bannerBuilder,
    this.controlNoteBuilder,
  });

  final Workspace workspace;
  final WindowState window;
  final TabBarPosition tabBarPosition;
  final TabContentBuilder tabBuilder;

  /// Optional bar shown above the content (for example why a session ended).
  final WidgetBuilder? bannerBuilder;

  /// Tells that somebody controls this computer. It is in every window, in full
  /// screen too.
  final ControlNoteBuilder? controlNoteBuilder;

  @override
  State<WindowShell> createState() => _WindowShellState();
}

class _WindowShellState extends State<WindowShell> {
  bool _dialogOpen = false;
  String _lastTitle = '';

  // Full screen: the note about leaving it, and the first Esc of "Esc twice".
  bool _hintShown = false;
  Timer? _hintTimer;
  Timer? _escapeTimer;

  @override
  void initState() {
    super.initState();
    widget.window.addListener(_onWindowChanged);
    widget.window.fullscreen.addListener(_onFullscreenChanged);
    widget.workspace.newWindowUnsupported.addListener(_onUnsupported);
    HardwareKeyboard.instance.addHandler(_onKey);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onWindowChanged());
  }

  @override
  void didUpdateWidget(WindowShell old) {
    super.didUpdateWidget(old);
    if (old.window != widget.window) {
      old.window.removeListener(_onWindowChanged);
      old.window.fullscreen.removeListener(_onFullscreenChanged);
      widget.window.addListener(_onWindowChanged);
      widget.window.fullscreen.addListener(_onFullscreenChanged);
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _hintTimer?.cancel();
    _escapeTimer?.cancel();
    widget.window.removeListener(_onWindowChanged);
    widget.window.fullscreen.removeListener(_onFullscreenChanged);
    widget.workspace.newWindowUnsupported.removeListener(_onUnsupported);
    super.dispose();
  }

  /// Entering full screen says how to leave it, for a few seconds.
  void _onFullscreenChanged() {
    _hintTimer?.cancel();
    _escapeTimer?.cancel();
    final entered = widget.window.fullscreen.value;
    setState(() => _hintShown = entered);
    if (entered) {
      _hintTimer = Timer(kFullscreenHintTime, () {
        if (mounted) setState(() => _hintShown = false);
      });
    }
  }

  /// Esc twice within [kExitFullscreenWindow] leaves full screen. The first
  /// Esc is not touched: it goes to the other computer like any key. The
  /// second is taken here (see [ExitFullscreenKey]), so that the pair reaches
  /// the other computer as one press.
  bool _onKey(KeyEvent event) {
    final window = widget.window;
    if (!window.fullscreen.value) return false;
    // Only the window that has the keyboard; where no window is known to have
    // it, this one does.
    if (!window.focused.value && widget.workspace.windows.any((w) => w.focused.value)) {
      return false;
    }
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.escape) return false;
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isAltPressed || keys.isShiftPressed || keys.isMetaPressed) {
      return false;
    }
    if (_escapeTimer?.isActive ?? false) {
      _escapeTimer!.cancel();
      ExitFullscreenKey.take(event);
      unawaited(window.controls.setFullscreen(false));
      return true;
    }
    _escapeTimer = Timer(kExitFullscreenWindow, () {});
    return false;
  }

  void _onUnsupported() {
    // Only the window the user is working in tells them.
    if (!mounted || !widget.window.focused.value) return;
    showKdToast(context, context.l10n.newWindowUnsupported);
  }

  void _onWindowChanged() {
    if (!mounted) return;
    final w = widget.window;
    final tab = w.activeTab;
    final title = tab == null || tab.kind == TabKind.home ? Brand.productName : tab.title;
    if (title != _lastTitle) {
      _lastTitle = title;
      unawaited(widget.workspace.host.setTitle(w.viewId, title));
    }
    if (w.closeRequested && !_dialogOpen) {
      _dialogOpen = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _askToClose());
    }
  }

  Future<void> _askToClose() async {
    if (!mounted) return;
    final ws = widget.workspace;
    final w = widget.window;
    final l10n = context.l10n;
    final count = ws.sessionsAffectedByClosing(w);
    final hosted = ws.hostSessionsAffectedByClosing(w);
    final quit = w.isMain;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => KdDialog(
        title: quit ? l10n.quitTitle(Brand.productName) : l10n.windowCloseTitle,
        icon: Icons.power_settings_new_rounded,
        tone: KdTone.warning,
        maxWidth: 520,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.actionCancel),
          ),
          FilledButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, true),
            child: Text(quit ? l10n.quitConfirm : l10n.windowCloseConfirm),
          ),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final line in [
              if (count > 0 || hosted == 0)
                quit ? l10n.quitBody(count) : l10n.windowCloseBody(count),
              if (hosted > 0) l10n.quitHostedBody(hosted),
            ])
              Padding(
                padding: const EdgeInsets.only(bottom: KdTokens.s8),
                child: Text(
                  line,
                  style: Theme.of(
                    context,
                  ).textTheme.bodyMedium!.copyWith(color: context.kd.textSecondary),
                ),
              ),
          ],
        ),
      ),
    );
    _dialogOpen = false;
    if (confirmed ?? false) {
      await ws.closeWindowNow(w.viewId);
    } else {
      ws.cancelCloseRequest(w.viewId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ws = widget.workspace;
    final window = widget.window;
    final vertical = widget.tabBarPosition == TabBarPosition.left;

    return ListenableBuilder(
      listenable: Listenable.merge([window, window.fullscreen]),
      builder: (context, _) {
        final full = window.fullscreen.value;
        final chrome = WindowChrome(capabilities: ws.capabilities, fullscreen: full);
        // A window that is one remote app is a window of that app: no tab strip,
        // so that the app has the whole window, and no merging with others.
        final immersive = window.immersive;
        final banner = widget.bannerBuilder?.call(context);
        final content = _TabPages(window: window, builder: widget.tabBuilder);
        final main = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ?banner,
            Expanded(child: content),
          ],
        );
        // The strip has its own room, except in full screen: there the picture
        // fills the window and the strip slides over it when asked for. Where
        // the title bar is drawn by the application (macOS and Windows), a window
        // without a strip keeps a slim title there, in place of the strip, and in
        // full screen not even that. On Windows a vertical strip has one next to
        // it, for the window buttons.
        final titled = !full && (immersive ? chrome.integrated : vertical && chrome.drawsButtons);
        final EdgeInsets room;
        if (immersive) {
          room = EdgeInsets.only(top: titled ? chrome.titleHeight : 0);
        } else if (full) {
          room = EdgeInsets.zero;
        } else if (vertical) {
          room = EdgeInsets.only(
            left: TabStrip.verticalWidth,
            top: titled ? chrome.titleHeight : 0,
          );
        } else {
          room = EdgeInsets.only(top: chrome.stripHeight);
        }
        final tab = window.activeTab;
        final note = widget.controlNoteBuilder;
        return Scaffold(
          backgroundColor: context.kd.canvas,
          resizeToAvoidBottomInset: false,
          body: TitleBarScope(
            host: ws.host,
            viewId: window.viewId,
            enabled: chrome.drawsButtons,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Padding(padding: room, child: main),
                if (!immersive)
                  _StripLayer(
                    workspace: ws,
                    fullscreen: full,
                    vertical: vertical,
                    strip: TabStrip(
                      workspace: ws,
                      window: window,
                      chrome: chrome,
                      vertical: vertical,
                      controlNoteBuilder: note,
                    ),
                    floatingNote: note?.call(context, ControlNotePlace.floating),
                  ),
                if (titled && tab != null)
                  Positioned(
                    top: 0,
                    left: immersive ? 0 : TabStrip.verticalWidth,
                    right: 0,
                    height: chrome.titleHeight,
                    child: SlimTitleBar(
                      tab: tab,
                      chrome: chrome,
                      controlNote: immersive
                          ? note?.call(context, ControlNotePlace.titleBar)
                          : null,
                      onDrag: () => unawaited(ws.host.startWindowDrag(window.viewId)),
                      onZoom: () => unawaited(ws.host.zoomWindow(window.viewId)),
                    ),
                  )
                else if (immersive && note != null)
                  _FloatingNote(child: note(context, ControlNotePlace.floating)),
                DragFeedback(workspace: ws, viewId: window.viewId),
                if (full)
                  _FullscreenHint(
                    shown: _hintShown,
                    withToolbar:
                        tab != null &&
                        tab.cast == null &&
                        tab.secondScreen == null &&
                        (tab.kind == TabKind.session || tab.kind == TabKind.display),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Where the note about being controlled is when there is neither a strip nor a
/// title bar: at the top, clear of the toolbar in the middle and of where the
/// window buttons of the other computer are.
class _FloatingNote extends StatelessWidget {
  const _FloatingNote({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Positioned(top: 6, right: 152, child: child);
}

/// A title bar without tabs, where the application draws the title bar itself
/// (macOS and Windows): the picture and the name of [tab], and a place to move
/// the window by. It is the title of a window that is one remote app.
class SlimTitleBar extends StatelessWidget {
  const SlimTitleBar({
    super.key,
    required this.tab,
    required this.chrome,
    required this.onDrag,
    required this.onZoom,
    this.controlNote,
  });

  final TabState tab;
  final WindowChrome chrome;
  final Widget? controlNote;
  final VoidCallback onDrag;
  final VoidCallback onZoom;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final title = ListenableBuilder(
      listenable: tab,
      builder: (context, _) {
        final icon = tab.icon;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: Image.memory(
                  icon,
                  width: 16,
                  height: 16,
                  fit: BoxFit.cover,
                  filterQuality: FilterQuality.medium,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Text(
                tab.isHome ? Brand.productName : tab.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelLarge!.copyWith(
                  color: t.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    );
    return TitleBarPart.caption(
      child: DecoratedBox(
        key: const ValueKey('window-slim-title'),
        decoration: BoxDecoration(
          color: t.surfaceSunken,
          border: Border(bottom: BorderSide(color: t.outline)),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // On Windows the system moves the window by itself.
            if (!chrome.drawsButtons)
              GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanStart: (_) => onDrag(),
                onDoubleTap: onZoom,
              ),
            // The title is in the middle of the window on macOS, and at the start
            // of it on Windows, as the system does it.
            NavigationToolbar(
              leading: SizedBox(width: chrome.leadingInset),
              middle: IgnorePointer(child: title),
              centerMiddle: !chrome.drawsButtons,
              middleSpacing: KdTokens.s12,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (controlNote case final note?) TitleBarPart.hole(child: note),
                  if (chrome.drawsButtons) const WindowButtons(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The tab strip, and in full screen the way to bring it out: it is put away
/// outside the window, and slides in over the picture when the pointer rests at
/// the edge it belongs to (the top, or the left of a vertical strip). It goes
/// back a moment after the pointer left it.
class _StripLayer extends StatefulWidget {
  const _StripLayer({
    required this.workspace,
    required this.fullscreen,
    required this.vertical,
    required this.strip,
    this.floatingNote,
  });

  final Workspace workspace;
  final bool fullscreen;
  final bool vertical;
  final Widget strip;

  /// Shown in full screen while the strip is put away.
  final Widget? floatingNote;

  @override
  State<_StripLayer> createState() => _StripLayerState();
}

class _StripLayerState extends State<_StripLayer> {
  bool _out = false;
  bool _overEdge = false;
  bool _overStrip = false;
  Timer? _dwell;
  Timer? _hide;

  @override
  void didUpdateWidget(_StripLayer old) {
    super.didUpdateWidget(old);
    if (old.fullscreen != widget.fullscreen) _reset();
  }

  @override
  void dispose() {
    _dwell?.cancel();
    _hide?.cancel();
    super.dispose();
  }

  void _reset() {
    _dwell?.cancel();
    _hide?.cancel();
    _out = _overEdge = _overStrip = false;
  }

  void _enterEdge() {
    _overEdge = true;
    _hide?.cancel();
    if (_out) return;
    _dwell?.cancel();
    _dwell = Timer(kStripRevealDwell, () {
      if (mounted && _overEdge) setState(() => _out = true);
    });
  }

  void _exitEdge() {
    _overEdge = false;
    _dwell?.cancel();
    _scheduleHide();
  }

  void _enterStrip() {
    _overStrip = true;
    _hide?.cancel();
  }

  void _exitStrip() {
    _overStrip = false;
    _scheduleHide();
  }

  void _scheduleHide() {
    if (!_out || _overEdge || _overStrip) return;
    _hide?.cancel();
    _hide = Timer(kStripHideDelay, () {
      if (mounted && !_overEdge && !_overStrip) setState(() => _out = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final vertical = widget.vertical;
    final full = widget.fullscreen;
    // A tab being dragged keeps the strip out, so that it can be dropped on it.
    final drag = widget.workspace.drag;
    bool putAway() => full && !_out && !drag.active;
    final strip = ListenableBuilder(
      listenable: drag,
      builder: (context, child) {
        final hidden = putAway();
        return IgnorePointer(
          ignoring: hidden,
          child: ExcludeFocus(
            excluding: hidden,
            child: AnimatedSlide(
              duration: KdTokens.medium,
              curve: KdTokens.curve,
              offset: hidden ? (vertical ? const Offset(-1, 0) : const Offset(0, -1)) : Offset.zero,
              child: child,
            ),
          ),
        );
      },
      child: MouseRegion(
        hitTestBehavior: HitTestBehavior.opaque,
        onEnter: (_) => _enterStrip(),
        onExit: (_) => _exitStrip(),
        child: widget.strip,
      ),
    );
    return Positioned.fill(
      child: Stack(
        children: [
          if (full)
            Positioned(
              key: const ValueKey('window-strip-edge'),
              top: 0,
              left: 0,
              right: vertical ? null : 0,
              bottom: vertical ? 0 : null,
              width: vertical ? kStripRevealEdge : null,
              height: vertical ? null : kStripRevealEdge,
              // Only watches the pointer: clicks go on to the picture.
              child: MouseRegion(
                opaque: false,
                hitTestBehavior: HitTestBehavior.translucent,
                onEnter: (_) => _enterEdge(),
                onExit: (_) => _exitEdge(),
              ),
            ),
          if (full && widget.floatingNote != null)
            _FloatingNote(
              child: ListenableBuilder(
                listenable: drag,
                builder: (context, child) => Visibility(
                  visible: putAway(),
                  maintainState: true,
                  child: child!,
                ),
                child: widget.floatingNote,
              ),
            ),
          Positioned(
            top: 0,
            left: 0,
            right: vertical ? null : 0,
            bottom: vertical ? 0 : null,
            child: strip,
          ),
        ],
      ),
    );
  }
}

/// A short note over the bottom of the window in full screen: how to leave it.
class _FullscreenHint extends StatelessWidget {
  const _FullscreenHint({required this.shown, required this.withToolbar});

  final bool shown;

  /// The window shows a session, whose toolbar has a button for it.
  final bool withToolbar;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final text = withToolbar ? l.windowFullscreenHintToolbar : l.windowFullscreenHint;
    return Positioned(
      left: 16,
      right: 16,
      bottom: 28,
      child: IgnorePointer(
        child: Center(
          child: AnimatedSlide(
            duration: KdTokens.medium,
            curve: KdTokens.curve,
            offset: shown ? Offset.zero : const Offset(0, 0.6),
            child: AnimatedOpacity(
              duration: KdTokens.medium,
              opacity: shown ? 1 : 0,
              child: Semantics(
                liveRegion: true,
                label: text,
                child: Container(
                  key: const ValueKey('window-fullscreen-hint'),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  decoration: BoxDecoration(
                    color: t.surfaceRaised.withValues(alpha: 0.96),
                    borderRadius: BorderRadius.circular(99),
                    border: Border.all(color: t.outline),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: t.isDark ? 0.5 : 0.16),
                        blurRadius: 14,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.fullscreen_exit_rounded, size: 18, color: t.accent),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(text, style: Theme.of(context).textTheme.labelLarge),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Content of all tabs of a window. Inactive tabs stay alive (their sessions
/// keep running) but are not painted and do not tick.
class _TabPages extends StatelessWidget {
  const _TabPages({required this.window, required this.builder});

  final WindowState window;
  final TabContentBuilder builder;

  @override
  Widget build(BuildContext context) {
    final active = window.activeTab;
    return Stack(
      fit: StackFit.expand,
      children: [
        for (final tab in window.tabs)
          Offstage(
            key: ValueKey(tab.id),
            offstage: tab != active,
            child: TickerMode(
              enabled: tab == active,
              child: ExcludeFocus(
                excluding: tab != active,
                child: TabScope(
                  tab: tab,
                  active: tab == active,
                  child: builder(context, tab),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Overlay drawn above a window while a tab is being dragged: the card that
/// follows the pointer, the highlight of a window that would take the tab and
/// the hint for opening a new window.
class DragFeedback extends StatelessWidget {
  const DragFeedback({
    super.key,
    required this.workspace,
    required this.viewId,
  });

  final Workspace workspace;
  final int viewId;

  @override
  Widget build(BuildContext context) {
    final drag = workspace.drag;
    return ListenableBuilder(
      listenable: drag,
      builder: (context, _) {
        if (!drag.active) return const SizedBox.shrink();
        final tab = drag.tab!;
        final isMergeTarget = drag.mergeTargetViewId == viewId;
        final hoverHere = drag.hoverViewId == viewId;
        final local = drag.hoverLocal;
        final isSource = drag.sourceViewId == viewId;
        final showNewHint = isSource && drag.resolution.kind == DropKind.newWindow;
        return IgnorePointer(
          child: Stack(
            fit: StackFit.expand,
            children: [
              _MergeHighlight(visible: isMergeTarget, title: tab.title),
              if (hoverHere && local != null && !isMergeTarget)
                Positioned(
                  left: local.dx - 70,
                  top: local.dy - 15,
                  width: 140,
                  height: 30,
                  child: DragCard(tab: tab),
                ),
              if (isMergeTarget && local != null)
                Positioned(
                  left: local.dx - 70,
                  top: local.dy - 15,
                  width: 140,
                  height: 30,
                  child: DragCard(tab: tab),
                ),
              Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 20),
                  child: AnimatedOpacity(
                    duration: KdTokens.fast,
                    opacity: showNewHint ? 1 : 0,
                    child: KdStatusPill(
                      label: context.l10n.dropNewWindow,
                      tone: KdTone.accent,
                      icon: Icons.open_in_new_rounded,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _MergeHighlight extends StatelessWidget {
  const _MergeHighlight({required this.visible, required this.title});

  final bool visible;
  final String title;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return AnimatedOpacity(
      duration: KdTokens.fast,
      opacity: visible ? 1 : 0,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: t.accent.withValues(alpha: 0.10),
          border: Border.all(color: t.accent, width: 3),
        ),
        child: Align(
          alignment: const Alignment(0, -0.35),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: t.surfaceRaised,
              borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
              border: Border.all(color: t.accent.withValues(alpha: 0.5)),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x33000000),
                  blurRadius: 16,
                  offset: Offset(0, 4),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.move_down_rounded, size: 18, color: t.accent),
                const SizedBox(width: 10),
                Text(
                  context.l10n.dropMoveHere,
                  style: Theme.of(
                    context,
                  ).textTheme.titleSmall!.copyWith(color: t.textPrimary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A tab that follows the pointer while dragging.
class DragCard extends StatelessWidget {
  const DragCard({super.key, required this.tab});

  final TabState tab;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final theme = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: t.surfaceRaised,
        borderRadius: BorderRadius.circular(KdTokens.rControl - 2),
        border: Border.all(color: t.accent.withValues(alpha: 0.6)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x40000000),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          TabVisual.leading(context, tab, true),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              tab.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TabVisual.titleStyle(theme, t, true),
            ),
          ),
        ],
      ),
    );
  }
}
