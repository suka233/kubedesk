import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../features/camera/camera_live.dart';
import '../features/chat/chat_feed.dart';
import '../features/session/session_view_state.dart';
import '../l10n/l10n.dart';
import 'drag_controller.dart';
import 'tab_menu.dart';
import 'title_bar.dart';
import 'window_chrome.dart';
import 'workspace.dart';

/// Tab strip of one window, horizontal (top) or vertical (left).
///
/// Tabs can be selected, renamed (double click or context menu), closed,
/// reordered by dragging inside the strip, and dragged out to another window
/// or to a new one; see [DragController].
class TabStrip extends StatefulWidget {
  const TabStrip({
    super.key,
    required this.workspace,
    required this.window,
    required this.chrome,
    this.vertical = false,
    this.controlNoteBuilder,
  });

  final Workspace workspace;
  final WindowState window;
  final WindowChrome chrome;
  final bool vertical;
  final ControlNoteBuilder? controlNoteBuilder;

  static const double verticalWidth = 224;
  static const double _itemGap = 4;

  /// Room that is left to move the window by when the tabs fill the strip.
  static const double _grip = 40;

  @override
  State<TabStrip> createState() => _TabStripState();
}

class _TabStripState extends State<TabStrip> implements StripGeometry {
  final _stripKey = GlobalKey();
  final _contentKey = GlobalKey();
  _Slots _slots = const _Slots([], []);

  DragController get _drag => widget.workspace.drag;

  @override
  void initState() {
    super.initState();
    _drag.registerStrip(widget.window.viewId, this);
  }

  @override
  void didUpdateWidget(TabStrip old) {
    super.didUpdateWidget(old);
    if (old.window.viewId != widget.window.viewId) {
      _drag.unregisterStrip(old.window.viewId, this);
      _drag.registerStrip(widget.window.viewId, this);
    }
  }

  @override
  void dispose() {
    _drag.unregisterStrip(widget.window.viewId, this);
    super.dispose();
  }

  @override
  int? indexAt(Offset local) {
    final strip = _stripKey.currentContext?.findRenderObject() as RenderBox?;
    final content = _contentKey.currentContext?.findRenderObject() as RenderBox?;
    if (strip == null || content == null || !strip.hasSize || _slots.count == 0) {
      return null;
    }
    final inStrip = strip.globalToLocal(local);
    if (!(Offset.zero & strip.size).contains(inStrip)) return null;
    final c = content.globalToLocal(local);
    return _slots.indexAt(widget.vertical ? c.dy : c.dx);
  }

  @override
  Offset? tabCenter(String tabId) {
    final content = _contentKey.currentContext?.findRenderObject() as RenderBox?;
    final i = widget.window.indexOf(tabId);
    if (content == null || !content.hasSize || i < 0 || i >= _slots.count) {
      return null;
    }
    final main = _slots.offsets[i] + _slots.sizes[i] / 2;
    final local = widget.vertical
        ? Offset(content.size.width / 2, main)
        : Offset(main, content.size.height / 2);
    return content.localToGlobal(local);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final window = widget.window;
    final chrome = widget.chrome;
    final host = widget.workspace.host;

    return ListenableBuilder(
      listenable: Listenable.merge([window, window.fullscreen]),
      builder: (context, _) {
        final tabs = window.tabs;
        final vertical = widget.vertical;
        final inset = vertical ? chrome.verticalTopInset : chrome.leadingInset;

        // The strip moves the window like a title bar does, except in full
        // screen, where there is no window to move. On Windows the system does
        // that by itself, by the parts marked here.
        final dragArea = chrome.integrated && !chrome.fullscreen && !chrome.drawsButtons
            ? GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanStart: (_) => unawaited(host.startWindowDrag(window.viewId)),
                onDoubleTap: () => unawaited(host.zoomWindow(window.viewId)),
              )
            : const SizedBox.expand();

        Widget body(double available) {
          _slots = vertical ? _Slots.vertical(tabs.length) : _Slots.horizontal(tabs, available);
          final extent = _slots.extent;
          final contentChildren = <Widget>[
            for (var i = 0; i < tabs.length; i++)
              AnimatedPositioned(
                key: ValueKey(tabs[i].id),
                duration: KdTokens.medium,
                curve: KdTokens.curve,
                left: vertical ? 8 : _slots.offsets[i],
                right: vertical ? 8 : null,
                top: vertical ? _slots.offsets[i] : (chrome.stripHeight - _itemHeight) / 2,
                width: vertical ? null : _slots.sizes[i],
                height: vertical ? _slots.sizes[i] : _itemHeight,
                child: _TabItem(
                  workspace: widget.workspace,
                  window: window,
                  tab: tabs[i],
                  selected: window.activeTab?.id == tabs[i].id,
                  vertical: vertical,
                ),
              ),
            _DropMarker(
              workspace: widget.workspace,
              window: window,
              strip: this,
              slots: _slots,
              vertical: vertical,
            ),
          ];
          final content = SizedBox(
            key: _contentKey,
            width: vertical ? null : extent,
            height: vertical ? extent : null,
            child: Stack(clipBehavior: Clip.none, children: contentChildren),
          );
          final viewportExtent = math.min(extent, available);
          return TitleBarPart.hole(
            margin: vertical
                ? EdgeInsets.zero
                : EdgeInsets.symmetric(vertical: (chrome.stripHeight - _itemHeight) / 2),
            child: SizedBox(
              width: vertical ? null : viewportExtent,
              height: vertical ? viewportExtent : null,
              child: SingleChildScrollView(
                scrollDirection: vertical ? Axis.vertical : Axis.horizontal,
                physics: const ClampingScrollPhysics(),
                child: content,
              ),
            ),
          );
        }

        final note = widget.controlNoteBuilder?.call(
          context,
          vertical ? ControlNotePlace.sidebar : ControlNotePlace.titleBar,
        );
        final tabArea = LayoutBuilder(
          builder: (context, c) {
            if (vertical) {
              final avail = math.max(0.0, c.maxHeight - inset - 8);
              return Padding(
                padding: EdgeInsets.only(top: inset),
                child: Align(
                  alignment: Alignment.topCenter,
                  child: body(avail),
                ),
              );
            }
            final grip = chrome.drawsButtons ? TabStrip._grip : 0;
            final avail = math.max(0.0, c.maxWidth - inset - 10 - grip);
            return Padding(
              padding: EdgeInsets.only(left: inset),
              child: Align(
                alignment: Alignment.centerLeft,
                child: body(avail),
              ),
            );
          },
        );

        final strip = Container(
          key: _stripKey,
          width: vertical ? TabStrip.verticalWidth : null,
          height: vertical ? null : chrome.stripHeight,
          decoration: BoxDecoration(
            color: t.surfaceSunken,
            border: Border(
              bottom: vertical ? BorderSide.none : BorderSide(color: t.outline),
              right: vertical ? BorderSide(color: t.outline) : BorderSide.none,
            ),
          ),
          child: Stack(
            children: [
              Positioned.fill(child: dragArea),
              Positioned.fill(
                child: Flex(
                  direction: vertical ? Axis.vertical : Axis.horizontal,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: tabArea),
                    if (note != null)
                      Align(
                        alignment: Alignment.centerLeft,
                        widthFactor: vertical ? null : 1,
                        heightFactor: vertical ? 1 : null,
                        child: TitleBarPart.hole(child: note),
                      ),
                    if (chrome.drawsButtons && !vertical) const WindowButtons(),
                  ],
                ),
              ),
            ],
          ),
        );
        return TitleBarPart.caption(child: strip);
      },
    );
  }

  static const double _itemHeight = 30;
}

/// Positions of the tab slots along the strip's main axis.
class _Slots {
  const _Slots(this.offsets, this.sizes);

  static const homeWidth = 108.0;

  /// A pinned tab is a little narrower than the others usually are.
  static const pinnedWidth = 132.0;

  factory _Slots.vertical(int count) {
    const h = 38.0;
    return _Slots([
      for (var i = 0; i < count; i++) i * (h + 2),
    ], List.filled(count, h));
  }

  factory _Slots.horizontal(List<TabState> tabs, double available) {
    // The home tab and the pinned ones keep one width; the others share the rest.
    double fixed(TabState tab) => tab.isHome ? homeWidth : pinnedWidth;
    const gap = TabStrip._itemGap;
    final kept = tabs.where((t) => t.isHome || t.pinned).toList();
    final flexible = tabs.length - kept.length;
    final room = available - kept.fold(0.0, (sum, t) => sum + fixed(t) + gap) - flexible * gap;
    final w = flexible == 0 ? 0.0 : (room / flexible).clamp(112.0, 220.0);
    final offsets = <double>[];
    final sizes = <double>[];
    var x = 4.0;
    for (final tab in tabs) {
      final size = tab.isHome || tab.pinned ? fixed(tab) : w;
      offsets.add(x);
      sizes.add(size);
      x += size + gap;
    }
    return _Slots(offsets, sizes);
  }

  final List<double> offsets;
  final List<double> sizes;

  int get count => offsets.length;
  double get extent => count == 0 ? 0 : offsets.last + sizes.last + 6;

  /// Index of the slot containing [p] on the main axis, clamped to the ends.
  int indexAt(double p) {
    for (var i = 0; i < count; i++) {
      if (p < offsets[i] + sizes[i] + TabStrip._itemGap / 2) return i;
    }
    return count - 1;
  }
}

/// Insertion line shown where a tab dragged in from another window would land.
class _DropMarker extends StatelessWidget {
  const _DropMarker({
    required this.workspace,
    required this.window,
    required this.strip,
    required this.slots,
    required this.vertical,
  });

  final Workspace workspace;
  final WindowState window;
  final _TabStripState strip;
  final _Slots slots;
  final bool vertical;

  @override
  Widget build(BuildContext context) {
    final drag = workspace.drag;
    return ListenableBuilder(
      listenable: drag,
      builder: (context, _) {
        // Always a positioned child so the surrounding Stack keeps its size.
        const hidden = Positioned(
          width: 0,
          height: 0,
          child: SizedBox.shrink(),
        );
        if (drag.mergeTargetViewId != window.viewId || slots.count == 0) {
          return hidden;
        }
        final local = drag.hoverLocal;
        final index = local == null ? null : strip.indexAt(local);
        if (index == null) return hidden;
        final lead = slots.offsets[index] - 3;
        final color = context.kd.accent;
        return Positioned(
          left: vertical ? 8 : lead,
          right: vertical ? 8 : null,
          top: vertical ? lead : 4,
          bottom: vertical ? null : 4,
          width: vertical ? null : 3,
          height: vertical ? 3 : null,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        );
      },
    );
  }
}

class _TabItem extends StatefulWidget {
  const _TabItem({
    required this.workspace,
    required this.window,
    required this.tab,
    required this.selected,
    required this.vertical,
  });

  final Workspace workspace;
  final WindowState window;
  final TabState tab;
  final bool selected;
  final bool vertical;

  @override
  State<_TabItem> createState() => _TabItemState();
}

class _TabItemState extends State<_TabItem> {
  static const _dragSlop = 6.0;

  final _controller = TextEditingController();
  final _focus = FocusNode();
  bool _editing = false;
  bool _hovered = false;
  Offset? _downAt;
  bool _middle = false;
  bool _secondary = false;
  bool _dragging = false;
  Duration _lastDownTime = Duration.zero;
  Offset _lastDownAt = Offset.zero;

  Workspace get _ws => widget.workspace;
  TabState get _tab => widget.tab;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus && _editing) _commitRename();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _startRename() {
    if (_tab.isHome) return;
    setState(() {
      _editing = true;
      _controller.text = _tab.title;
      _controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _tab.title.length,
      );
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  void _commitRename() {
    if (!_editing) return;
    final text = _controller.text;
    setState(() => _editing = false);
    _ws.renameTab(_tab.id, text);
  }

  void _cancelRename() {
    if (!_editing) return;
    setState(() => _editing = false);
  }

  // Pointer handling -----------------------------------------------------------

  void _onDown(PointerDownEvent e) {
    _downAt = e.position;
    _middle = e.buttons == kMiddleMouseButton;
    _secondary = e.buttons == kSecondaryButton;
    _dragging = false;
    if (e.buttons != kPrimaryButton) return;
    _ws.activateTab(_tab.id);
    // Double click (detected here so single clicks are not delayed).
    final again =
        e.timeStamp - _lastDownTime < kDoubleTapTimeout &&
        (e.position - _lastDownAt).distance < kDoubleTapSlop;
    _lastDownTime = e.timeStamp;
    _lastDownAt = e.position;
    if (again && !_editing) {
      _lastDownTime = Duration.zero;
      _startRename();
    }
  }

  void _onMove(PointerMoveEvent e) {
    final down = _downAt;
    if (down == null || _editing || _tab.isHome || _middle) return;
    if (e.buttons != kPrimaryButton) return;
    if (!_dragging) {
      if ((e.position - down).distance < _dragSlop) return;
      _dragging = true;
      unawaited(_ws.drag.begin(_tab, widget.window.viewId, local: e.position));
    } else {
      unawaited(_ws.drag.update(local: e.position));
    }
  }

  void _onUp(PointerUpEvent e) {
    final wasDragging = _dragging;
    final wasMiddle = _middle;
    final wasSecondary = _secondary;
    _downAt = null;
    _dragging = false;
    _middle = false;
    _secondary = false;
    if (wasDragging) {
      unawaited(_ws.drag.end(local: e.position));
    } else if (wasMiddle && !_tab.isHome && !_tab.pinned) {
      // A pinned tab does not close by a stray click.
      unawaited(_ws.closeTab(_tab.id));
    } else if (wasSecondary) {
      unawaited(_showMenu(e.position));
    }
  }

  void _onCancel(PointerCancelEvent e) {
    if (_dragging) _ws.drag.cancel();
    _downAt = null;
    _dragging = false;
    _middle = false;
    _secondary = false;
  }

  Future<void> _showMenu(Offset at) => showTabMenu(
    context,
    workspace: _ws,
    window: widget.window,
    tab: _tab,
    at: at,
    onRename: _startRename,
  );

  // Build ------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final theme = Theme.of(context).textTheme;
    final selected = widget.selected;
    final drag = _ws.drag;

    return ListenableBuilder(
      listenable: Listenable.merge([_tab, drag]),
      builder: (context, _) {
        final lifted = drag.active && drag.tab == _tab;
        final showClose = !_tab.isHome && !_tab.pinned && (_hovered || selected) && !_editing;
        final title = _tab.kind == TabKind.home ? context.l10n.tabHome : _tab.title;
        final bg = selected
            ? t.surface
            : (_hovered ? t.textPrimary.withValues(alpha: 0.06) : Colors.transparent);

        return Opacity(
          opacity: lifted ? 0.35 : 1,
          child: MouseRegion(
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: _onDown,
              onPointerMove: _onMove,
              onPointerUp: _onUp,
              onPointerCancel: _onCancel,
              child: Semantics(
                button: true,
                selected: selected,
                label: title,
                value: _tab.pinned ? context.l10n.tabPinned : null,
                child: AnimatedContainer(
                  duration: KdTokens.fast,
                  padding: EdgeInsets.only(
                    left: widget.vertical ? 12 : 10,
                    right: 4,
                  ),
                  decoration: TabVisual.decoration(t, selected, bg),
                  child: Row(
                    children: [
                      TabVisual.leading(context, _tab, selected),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _editing
                            ? _renameField(theme, t)
                            : Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TabVisual.titleStyle(theme, t, selected),
                              ),
                      ),
                      if (_tab.pinned)
                        // Where the close button would be: a pin that says the
                        // tab is kept, and lets it go on a click.
                        KdIconButton(
                          key: const ValueKey('tab-unpin'),
                          icon: Icons.push_pin_rounded,
                          tooltip: context.l10n.tabUnpin,
                          size: 22,
                          iconSize: 14,
                          selected: selected,
                          onPressed: () => _ws.setPinned(_tab.id, false),
                        )
                      else if (showClose)
                        KdIconButton(
                          icon: Icons.close_rounded,
                          tooltip: context.l10n.actionClose,
                          size: 22,
                          iconSize: 14,
                          onPressed: () => unawaited(_ws.closeTab(_tab.id)),
                        )
                      else
                        const SizedBox(width: 22),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _renameField(TextTheme theme, KdTokens t) => Focus(
    onKeyEvent: (node, e) {
      if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
        _cancelRename();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
    child: TextField(
      controller: _controller,
      focusNode: _focus,
      autofocus: true,
      maxLines: 1,
      style: TabVisual.titleStyle(theme, t, true),
      cursorColor: t.accent,
      decoration: InputDecoration(
        isCollapsed: true,
        filled: false,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        hintText: context.l10n.tabRenameHint,
        contentPadding: const EdgeInsets.symmetric(vertical: 6),
      ),
      onSubmitted: (_) => _commitRename(),
    ),
  );
}

/// Shared look of a tab, also used for the card that follows the pointer.
abstract final class TabVisual {
  static Decoration decoration(KdTokens t, bool selected, Color bg) => BoxDecoration(
    color: bg,
    borderRadius: BorderRadius.circular(KdTokens.rControl - 2),
    border: Border.all(color: selected ? t.outline : Colors.transparent),
    boxShadow: selected && !t.isDark
        ? const [
            BoxShadow(
              color: Color(0x12000000),
              blurRadius: 3,
              offset: Offset(0, 1),
            ),
          ]
        : null,
  );

  static TextStyle titleStyle(TextTheme theme, KdTokens t, bool selected) =>
      theme.bodyMedium!.copyWith(
        fontSize: 13,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
        color: selected ? t.textPrimary : t.textSecondary,
      );

  /// Icon at the start of a tab; sessions show their connection state.
  static Widget leading(BuildContext context, TabState tab, bool selected) {
    final t = context.kd;
    if (tab.kind == TabKind.home) {
      return Icon(
        Icons.home_rounded,
        size: 17,
        color: selected ? t.accent : t.textSecondary,
      );
    }
    if (tab.kind == TabKind.connecting) {
      return Icon(
        Icons.desktop_windows_outlined,
        size: 17,
        color: selected ? t.accent : t.textSecondary,
      );
    }
    if (tab.kind == TabKind.camera) return _CameraTabIcon(tab: tab, selected: selected);
    if (tab.appView) return _AppViewTabIcon(tab: tab, selected: selected);
    final session = tab.session!;
    return SizedBox(
      width: 20,
      height: 20,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          Icon(
            Icons.desktop_windows_outlined,
            size: 17,
            color: selected ? t.accent : t.textSecondary,
          ),
          if (session is SessionAssistance)
            Positioned(
              right: -3,
              top: -3,
              child: _RecordingDot(session: session as SessionAssistance),
            ),
          Positioned(
            left: -3,
            top: -3,
            child: _UnreadChatDot(session: session, selected: selected),
          ),
          Positioned(
            right: -2,
            bottom: -2,
            child: StreamBuilder<SessionState>(
              stream: session.state,
              initialData: session.currentState,
              builder: (context, snap) {
                final state = snap.data ?? session.currentState;
                final (tone, pulse) = switch (state.kind) {
                  SessionStateKind.connected => (KdTone.success, false),
                  SessionStateKind.closed => (KdTone.neutral, false),
                  _ => (KdTone.warning, true),
                };
                return DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: t.surfaceSunken, width: 1.5),
                  ),
                  child: KdStatusDot(tone: tone, pulse: pulse, size: 8),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Icon of a tab that shows one application of the other computer: the
/// application's own picture (a window where it sent none), and the dot that
/// says whether the connection is up.
class _AppViewTabIcon extends StatelessWidget {
  const _AppViewTabIcon({required this.tab, required this.selected});

  final TabState tab;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final session = tab.session!;
    final icon = tab.icon;
    return SizedBox(
      width: 20,
      height: 20,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          if (icon != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: Image.memory(
                icon,
                width: 17,
                height: 17,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.medium,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => Icon(
                  Icons.web_asset_rounded,
                  size: 17,
                  color: selected ? t.accent : t.textSecondary,
                ),
              ),
            )
          else
            Icon(Icons.web_asset_rounded, size: 17, color: selected ? t.accent : t.textSecondary),
          Positioned(
            right: -2,
            bottom: -2,
            child: StreamBuilder<SessionState>(
              stream: session.state,
              initialData: session.currentState,
              builder: (context, snap) {
                final state = snap.data ?? session.currentState;
                final (tone, pulse) = switch (state.kind) {
                  SessionStateKind.connected => (KdTone.success, false),
                  SessionStateKind.closed => (KdTone.neutral, false),
                  _ => (KdTone.warning, true),
                };
                return DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: t.surfaceSunken, width: 1.5),
                  ),
                  child: KdStatusDot(tone: tone, pulse: pulse, size: 8),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Icon of a camera tab: a camera, and a dot that says whether a picture is on
/// (green) or one is being asked for (amber, pulsing).
class _CameraTabIcon extends StatelessWidget {
  const _CameraTabIcon({required this.tab, required this.selected});

  final TabState tab;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final live = CameraLive.existing(tab.session!);
    return SizedBox(
      width: 20,
      height: 20,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          Icon(
            Icons.videocam_outlined,
            size: 17,
            color: selected ? t.accent : t.textSecondary,
          ),
          if (live != null)
            Positioned(
              right: -2,
              bottom: -2,
              child: ListenableBuilder(
                listenable: live,
                builder: (context, _) {
                  if (!live.inUse) return const SizedBox.shrink();
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: t.surfaceSunken, width: 1.5),
                    ),
                    child: KdStatusDot(
                      tone: live.viewing ? KdTone.success : KdTone.warning,
                      pulse: !live.viewing,
                      size: 8,
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

/// Small dot on a session's tab while chat messages from the other side wait
/// to be read, so they are noticed from another tab or window too. It is gone
/// while the chat panel of the tab in front is open.
class _UnreadChatDot extends StatelessWidget {
  const _UnreadChatDot({required this.session, required this.selected});

  final RemoteSession session;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final view = SessionViewState.of(session);
    final chat = SessionChatFeed.of(session);
    return ListenableBuilder(
      listenable: Listenable.merge([chat, view]),
      builder: (context, _) {
        if (chat.unread == 0 || (selected && view.chatOpen)) return const SizedBox.shrink();
        return Semantics(
          label: context.l10n.chatNewMessages,
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: t.surfaceSunken, width: 1.5),
            ),
            child: const KdStatusDot(tone: KdTone.accent, size: 8),
          ),
        );
      },
    );
  }
}

/// Small red dot while the session is being recorded.
class _RecordingDot extends StatelessWidget {
  const _RecordingDot({required this.session});

  final SessionAssistance session;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return StreamBuilder<AssistanceState>(
      stream: session.assistanceChanges,
      initialData: session.assistanceState,
      builder: (context, snap) {
        final recording = (snap.data ?? session.assistanceState).recordingPath != null;
        if (!recording) return const SizedBox.shrink();
        return Semantics(
          label: context.l10n.sessionAssistRecordingBadge,
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: t.surfaceSunken, width: 1.5),
            ),
            child: const KdStatusDot(tone: KdTone.danger, size: 8),
          ),
        );
      },
    );
  }
}
