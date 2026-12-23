import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart' show QualityKind, QualityPreset;
import 'package:kd_ui/kd_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../shell/app_view_memory.dart' show AppIslandDock, AppIslandStyle;
import 'app_window_choice.dart' show RemoteAppWindowChoice;
import 'app_window_island_bar.dart';
import 'app_window_link_watch.dart' show AppIslandLink;
import 'app_window_presence.dart';

export '../../../shell/app_view_memory.dart' show AppIslandDock, AppIslandStyle;
export 'app_window_link_watch.dart' show AppIslandLink;

/// How long the pointer has to rest on the collapsed island before it comes out.
const Duration kAppIslandHoverDelay = Duration(milliseconds: 300);

/// How long the island stays out after the pointer has left it (and the menu is closed).
const Duration kAppIslandCollapseDelay = Duration(milliseconds: 1500);

/// How long the island stays out when it is brought out to be seen (see
/// [AppWindowIslandController.peek]).
const Duration kAppIslandPeekTime = Duration(milliseconds: 3400);

/// How long it takes the island to come out and to go back.
const Duration kAppIslandMotion = Duration(milliseconds: 150);

/// A second press this soon after a click on the island, and this close to it, is
/// a double click.
const Duration kAppIslandDoubleClickTime = Duration(milliseconds: 400);
const double kAppIslandDoubleClickSlop = 8;

/// How far the pointer has to move with the button down before the window is taken
/// by the system to be dragged (a finger needs more room: [kTouchSlop]).
const double kAppIslandDragSlop = 4;

/// The capsule is this high while it is collapsed, and this high while it is out.
const double kAppIslandCollapsedHeight = 24;
const double kAppIslandExpandedHeight = 38;

/// How far below the top edge of the window the capsule is, and how far from the side
/// edge when it is docked there.
const double kAppIslandTop = 6;
const double kAppIslandEdgeGap = 12;

/// In the bar style the island keeps this far below the top edge: on Windows the pointer is
/// the system's in the strip above, to resize the window with, and never gets here. A window
/// that cannot be resized by its edge has no such strip, and the bar can be pressed right up
/// to the top of the screen.
const double kAppIslandBarTop = 8;

/// What can be pressed of the thin bar, which is much more than what is seen of it.
const Size kAppIslandBarReach = Size(96, 24);

/// How far from the left edge a capsule keeps where the window has something at its
/// top-left corner that it must not cover: the plate over the other computer's sharing
/// mark, which is about this wide where the window is drawn at its own size.
const double kAppIslandClearLeft = 96;

/// The collapsed capsule is never made to give way to [kAppIslandClearLeft] where that
/// would leave it less than this much room.
const double kAppIslandMinSpan = 132;

/// The frame rate each presence is capped at: what the capsule says. (The rate the pictures
/// really come in at is not said there: a window whose content does not move is sent a
/// picture only when it changes, and "1 fps" next to "Sharp" reads as a fault. It is in
/// the menu.)
const Map<AppWindowPresence, int> kAppIslandNominalFps = {
  AppWindowPresence.foreground: 60,
  AppWindowPresence.background: 15,
  AppWindowPresence.hidden: 1,
};

/// The width of the menu, where the window is wide enough.
const double kAppIslandMenuWidth = 244;

/// How tall the list of the other windows may be before it scrolls: about nine entries.
const double _otherWindowsMaxHeight = 320;

/// How wide the title of an entry of that list may be: the width of the menu less the
/// padding of the menu and of an entry (and a margin); and what the words "In front" after it
/// takes.
const double _otherWindowLabelWidth = kAppIslandMenuWidth - 12 - 20 - 8;
const double _otherWindowTagWidth = 52;

const double _buttonSize = 28;
const double _iconSize = 16;
const double _dotSize = 7;

/// Whether the window has a picture to show yet, for what the capsule says.
enum AppIslandPicture {
  /// The picture comes in; [AppWindowIsland.presence] says at which rate.
  ready,

  /// The first picture of the window has not come yet.
  waiting,

  /// The picture of the window failed, and has not come back.
  failed,
}

/// What the keyboard can ask of an [AppWindowIsland] from outside.
class AppWindowIslandController {
  _AppWindowIslandState? _state;

  /// Brings the island out and opens its menu, with the keyboard in the menu. Where the
  /// island has no menu to open, nothing happens.
  void openMenu() => _state?._openMenu();

  /// Closes the menu.
  void closeMenu() => _state?._menu.close();

  /// Brings the capsule out for [hold], so that a person who has not seen it sees where it
  /// is. It stays while the pointer is on it or the menu is open.
  void peek({Duration hold = kAppIslandPeekTime}) => _state?._peek(hold);

  /// The menu is open.
  bool get menuOpen => _state?._menuOpen ?? false;
}

/// The black capsule at the top of the window of a remote app: it says how the window's
/// picture comes in, and holds what used to be in the title bar and the toolbar.
///
/// - Collapsed it is a small status line, or in the bar style ([AppIslandStyle.bar]) a thin
///   translucent bar without words that tells the status by its colour and shape. A press
///   that moves [kAppIslandDragSlop] calls [onDragStart] once, and the window is the
///   system's to drag from then on; a click brings it out; a double click calls
///   [onToggleMaximize].
/// - Out, it has the buttons to minimize, maximize or restore, open the menu, and close
///   the window. It comes out after the pointer has rested on it for
///   [kAppIslandHoverDelay] (with [hoverExpand]), and goes back [kAppIslandCollapseDelay]
///   after the pointer has left, but not while the menu is open or the keyboard is in it.
/// - The menu has the rarer things: the picture quality, refreshing the picture, the full
///   desktop, the keys, where the capsule sits, ending the app's windows here, and quitting
///   the app over there. Where the app has windows that are not open here, or can make a new
///   one, the menu begins with the way to open them.
///
/// Closing, ending and quitting differ: the close button closes this window only; [onCloseAll]
/// closes every window of the app here; [onQuit] quits the app on the other computer.
///
/// It fills its parent, which is the window's view, and only the capsule and the menu take
/// pointer events. It does not know of the session: what it is told is in its properties,
/// and what the person does comes back through its callbacks.
class AppWindowIsland extends StatefulWidget {
  const AppWindowIsland({
    super.key,
    required this.presence,
    required this.appName,
    required this.onDragStart,
    required this.onMinimize,
    required this.onToggleMaximize,
    required this.onClose,
    this.framesPerSecond,
    this.picture = AppIslandPicture.ready,
    this.sizing = false,
    this.paused = false,
    this.link = AppIslandLink.good,
    this.maximized = false,
    this.style = AppIslandStyle.capsule,
    this.hoverExpand = true,
    this.dock = AppIslandDock.center,
    this.clearLeft = kAppIslandClearLeft,
    this.canQuit = false,
    this.deviceName,
    this.connectionDetail,
    this.keyMapping,
    this.fullscreen = false,
    this.quality,
    this.controller,
    this.extraMenuItems = const [],
    this.otherWindows = const [],
    this.canOpenNewWindow = false,
    this.onOpenWindow,
    this.onOpenNewWindow,
    this.onQuit,
    this.onCloseAll,
    this.onRefresh,
    this.onFullDesktop,
    this.onStyleChanged,
    this.onDockChanged,
    this.onKeyMappingChanged,
    this.onToggleFullscreen,
    this.onQualityChanged,
    this.onActionDone,
  });

  /// How much of the window is in front of the person: it sets the status and the colour.
  final AppWindowPresence presence;

  /// The rate the pictures really come in at, where it is known: told in the menu, with the
  /// connection. (The capsule says the rate [presence] is capped at.) Nothing is told where
  /// it is null, or not a number.
  final double? framesPerSecond;

  /// Whether the window has a picture. Until it has, the capsule says so and not at what rate
  /// the picture comes in, which is of no use to anybody yet.
  final AppIslandPicture picture;

  /// The window's picture is not of the size of the window: the user has just changed the
  /// size and the picture is the old one stretched, until the other computer has laid the
  /// window out and its picture of the new size has come.
  final bool sizing;

  /// The other computer has stopped sending this window's picture.
  final bool paused;

  /// How the connection is. A poor one is told in the window that is in front only: the
  /// others are sent few pictures anyway.
  final AppIslandLink link;

  /// The window is maximized: the button restores it.
  final bool maximized;

  /// How it looks while it is collapsed.
  final AppIslandStyle style;

  /// Resting the pointer on it brings it out; without it only a click does.
  final bool hoverExpand;

  /// Which side of the window the capsule sits on.
  final AppIslandDock dock;

  /// How far from the left edge the capsule keeps where it is not in the middle or at
  /// the right: the right edge of what is at the top-left corner of the window.
  final double clearLeft;

  /// The app's name, as the menu says it where it speaks of the app.
  final String appName;

  /// Where the app runs, and how the connection is (a path and a delay, say), for the
  /// top of the menu. Either may be missing.
  final String? deviceName;
  final String? connectionDetail;

  /// The menu may quit the app on the other computer.
  final bool canQuit;

  /// Whether Ctrl is sent as Command (and the Windows key as Ctrl); null where the app
  /// does not have the choice, and the menu has no entry for it.
  final bool? keyMapping;

  /// The window is in full screen mode.
  final bool fullscreen;

  /// The picture quality of the session; with [onQualityChanged] it makes the menu's
  /// quality entry.
  final QualityPreset? quality;

  /// Lets the keyboard bring the menu out.
  final AppWindowIslandController? controller;

  /// More entries of the menu, between the entries for the keys and the one for where
  /// the capsule sits. They are drawn in the capsule's menu style: [MenuItemButton]s and
  /// [SubmenuButton]s.
  final List<Widget> extraMenuItems;

  /// The windows the app has on the other computer that are not open here: the menu lists
  /// them under "Other windows", and has no such entry where there are none. With
  /// [onOpenWindow], which is told which one was chosen.
  final List<RemoteAppWindowChoice> otherWindows;

  /// The app can be asked for a new window: with [onOpenNewWindow] the menu has an entry
  /// for it.
  final bool canOpenNewWindow;
  final ValueChanged<int>? onOpenWindow;
  final VoidCallback? onOpenNewWindow;

  /// The press on the capsule moved far enough to drag the window. The system takes the
  /// drag from here, so no more pointer events of it are to be expected.
  final VoidCallback onDragStart;
  final VoidCallback onMinimize;

  /// The button, and the double click.
  final VoidCallback onToggleMaximize;

  /// Closes this window only: the app keeps running on the other computer.
  final VoidCallback onClose;

  /// Closes all the windows of the app on this computer. The app keeps running over there.
  /// Without it the menu has no such entry, which is right where there is only one window.
  final VoidCallback? onCloseAll;

  /// Quits the app on the other computer. Needs [canQuit] as well.
  final VoidCallback? onQuit;
  final VoidCallback? onRefresh;
  final VoidCallback? onFullDesktop;
  final ValueChanged<AppIslandStyle>? onStyleChanged;
  final ValueChanged<AppIslandDock>? onDockChanged;
  final ValueChanged<bool>? onKeyMappingChanged;
  final VoidCallback? onToggleFullscreen;
  final ValueChanged<QualityPreset>? onQualityChanged;

  /// Called after something was done in the capsule or its menu, and when the menu was
  /// closed: to give the keyboard back to the picture.
  final VoidCallback? onActionDone;

  @override
  State<AppWindowIsland> createState() => _AppWindowIslandState();
}

class _AppWindowIslandState extends State<AppWindowIsland> {
  final MenuController _menu = MenuController();
  final FocusNode _menuStart = FocusNode(debugLabel: 'remote app island menu start');
  final GlobalKey _buttons = GlobalKey();
  bool _expanded = false;
  bool _hovering = false;
  bool _menuOpen = false;
  bool _focusWithin = false;
  bool _grabbing = false;
  Timer? _hoverTimer;
  Timer? _collapseTimer;
  Timer? _openTimer;
  Timer? _doubleClickTimer;

  // The press that is being followed (on the capsule, not on a button), and the click
  // before it.
  int? _pointer;
  Offset _downAt = Offset.zero;
  Offset? _lastClickAt;
  bool _secondClick = false;
  bool _swallow = false;

  @override
  void initState() {
    super.initState();
    widget.controller?._state = this;
  }

  @override
  void didUpdateWidget(AppWindowIsland old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      if (old.controller?._state == this) old.controller?._state = null;
      widget.controller?._state = this;
    }
  }

  @override
  void dispose() {
    if (widget.controller?._state == this) widget.controller?._state = null;
    _hoverTimer?.cancel();
    _collapseTimer?.cancel();
    _openTimer?.cancel();
    _doubleClickTimer?.cancel();
    _menuStart.dispose();
    super.dispose();
  }

  // Coming out and going back ----------------------------------------------

  bool get _mustStay => _hovering || _menuOpen || _focusWithin;

  void _expand() {
    _hoverTimer?.cancel();
    _collapseTimer?.cancel();
    if (!_expanded) setState(() => _expanded = true);
    // A finger leaves no pointer over the capsule, so nothing would ever send it back.
    _scheduleCollapse();
  }

  void _collapse() {
    _hoverTimer?.cancel();
    _collapseTimer?.cancel();
    if (_expanded) setState(() => _expanded = false);
  }

  void _scheduleCollapse() {
    _collapseTimer?.cancel();
    if (!_expanded || _mustStay) return;
    _collapseTimer = Timer(kAppIslandCollapseDelay, () {
      if (mounted && !_mustStay) _collapse();
    });
  }

  void _enter() {
    setState(() => _hovering = true);
    _collapseTimer?.cancel();
    if (_expanded || _pointer != null || !widget.hoverExpand) return;
    _hoverTimer?.cancel();
    _hoverTimer = Timer(kAppIslandHoverDelay, () {
      if (mounted && _hovering && _pointer == null) _expand();
    });
  }

  void _exit() {
    setState(() => _hovering = false);
    _hoverTimer?.cancel();
    _scheduleCollapse();
  }

  void _focusChanged(bool focused) {
    _focusWithin = focused;
    if (focused) {
      _collapseTimer?.cancel();
      if (!_expanded) setState(() => _expanded = true);
    } else {
      _scheduleCollapse();
    }
  }

  void _menuChanged(bool open) {
    _menuOpen = open;
    if (open) {
      _collapseTimer?.cancel();
      // The keyboard is in the menu, so that Esc and the arrow keys are the menu's and not
      // the picture's (the pointer, over an entry, moves it on its own).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _menu.isOpen) _menuStart.requestFocus();
      });
    } else {
      _scheduleCollapse();
      // After the entry that closed the menu has done what it does.
      scheduleMicrotask(() {
        if (mounted) widget.onActionDone?.call();
      });
    }
    if (mounted) setState(() {});
  }

  void _openMenu() {
    if (!_hasMenu || !mounted) return;
    _openTimer?.cancel();
    if (_expanded) {
      _menu.open();
      return;
    }
    // The menu hangs from the capsule's lower edge, which moves while it comes out.
    _expand();
    _openTimer = Timer(kAppIslandMotion, () {
      if (mounted) _menu.open();
    });
  }

  void _peek(Duration hold) {
    if (!mounted) return;
    _expand();
    _collapseTimer?.cancel();
    if (_mustStay) return;
    _collapseTimer = Timer(hold, () {
      if (mounted && !_mustStay) _collapse();
    });
  }

  /// There is anything for the menu to hold.
  bool get _hasMenu =>
      _canOpenOthers ||
      _canOpenNew ||
      (widget.quality != null && widget.onQualityChanged != null) ||
      widget.onRefresh != null ||
      widget.onFullDesktop != null ||
      widget.onToggleFullscreen != null ||
      (widget.keyMapping != null && widget.onKeyMappingChanged != null) ||
      widget.extraMenuItems.isNotEmpty ||
      widget.onStyleChanged != null ||
      widget.onDockChanged != null ||
      widget.onCloseAll != null ||
      (widget.canQuit && widget.onQuit != null);

  bool get _canOpenOthers => widget.otherWindows.isNotEmpty && widget.onOpenWindow != null;

  bool get _canOpenNew => widget.canOpenNewWindow && widget.onOpenNewWindow != null;

  // The press ----------------------------------------------------------------

  bool _onButtons(Offset at) {
    final box = _buttons.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    return (box.localToGlobal(Offset.zero) & box.size).contains(at);
  }

  void _down(PointerDownEvent e) {
    if (e.buttons != kPrimaryButton) return;
    _hoverTimer?.cancel();
    final last = _lastClickAt;
    final second = last != null && (e.position - last).distance <= kAppIslandDoubleClickSlop;
    final onButtons = _onButtons(e.position);
    // The click that comes out again is on the capsule as it was a moment ago; where the
    // buttons then are under the pointer, the second click of a double click is not a press
    // on one of them.
    if (onButtons && !second) return;
    _swallow = second;
    _pointer = e.pointer;
    _downAt = e.position;
    _secondClick = second;
    setState(() => _grabbing = true);
  }

  void _move(PointerMoveEvent e) {
    if (e.pointer != _pointer) return;
    final slop = e.kind == PointerDeviceKind.mouse ? kAppIslandDragSlop : kTouchSlop;
    if ((e.position - _downAt).distance < slop) return;
    _endPress();
    _forgetClick();
    widget.onDragStart();
  }

  void _up(PointerUpEvent e) {
    if (e.pointer != _pointer) return;
    final second = _secondClick;
    final at = e.position;
    _endPress();
    // The buttons act when the pointer goes up, after this (the swallow is for them).
    scheduleMicrotask(() => _swallow = false);
    if (second) {
      _forgetClick();
      widget.onToggleMaximize();
      return;
    }
    _lastClickAt = at;
    _doubleClickTimer?.cancel();
    _doubleClickTimer = Timer(kAppIslandDoubleClickTime, _forgetClick);
    _expand();
  }

  void _cancel(PointerCancelEvent e) {
    if (e.pointer != _pointer) return;
    _endPress();
    _swallow = false;
  }

  void _endPress() {
    _pointer = null;
    _secondClick = false;
    if (mounted) setState(() => _grabbing = false);
  }

  void _forgetClick() {
    _doubleClickTimer?.cancel();
    _lastClickAt = null;
  }

  /// What a button does: not while its press was the second half of a double click on the
  /// capsule, and the keyboard goes back to the picture after it.
  VoidCallback _act(VoidCallback action) => () {
    if (_swallow) return;
    action();
    widget.onActionDone?.call();
  };

  // Build ----------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final motion = MediaQuery.disableAnimationsOf(context) ? Duration.zero : kAppIslandMotion;
    final status = _statusOf(context);
    return Semantics(
      container: true,
      label: l.appIslandLabel,
      onTap: _expand,
      child: LayoutBuilder(
        builder: (context, box) {
          final span = _Span.of(box.biggest, widget.clearLeft);
          return CustomSingleChildLayout(
            delegate: _IslandLayout(dock: widget.dock, span: span, top: _top - _reachAbove),
            child: Theme(
              data: _menuTheme(Theme.of(context)),
              child: MenuAnchor(
                controller: _menu,
                // The menu is as wide as its style says, and long names are cut short.
                crossAxisUnconstrained: false,
                onOpen: () => _menuChanged(true),
                onClose: () => _menuChanged(false),
                style: _menuStyle(span),
                alignmentOffset: _menuOffset(span),
                menuChildren: _menuChildren(context),
                child: _capsule(context, status, span, motion),
              ),
            ),
          );
        },
      ),
    );
  }

  bool get _bar => widget.style == AppIslandStyle.bar;

  double get _top => _bar ? kAppIslandBarTop : kAppIslandTop;

  /// How much of the room above the bar can be pressed as well: all of it where the window
  /// has no edge there to be resized by.
  double get _reachAbove => _bar && (widget.maximized || widget.fullscreen) ? _top : 0;

  /// The pointer says that what is under it can be moved (which it cannot in full screen).
  /// Windows has no hand for it, only the four arrows, and a Mac no arrows, only the hand.
  MouseCursor get _cursor => switch (defaultTargetPlatform) {
    _ when widget.fullscreen => SystemMouseCursors.click,
    TargetPlatform.windows => SystemMouseCursors.move,
    _ => _grabbing ? SystemMouseCursors.grabbing : SystemMouseCursors.grab,
  };

  /// What a click and a drag do, and before it the status where it is not there in words. (A
  /// window in full screen cannot be moved.)
  String _hint(AppLocalizations l, _Status status) {
    final fixed = widget.fullscreen;
    return [
      if (fixed || (_bar && !_expanded)) status.label,
      if (!_expanded)
        fixed ? l.appIslandHintClick : l.appIslandHintMove
      else if (!fixed)
        widget.maximized ? l.appIslandHintRestore : l.appIslandHintMaximize,
    ].join('\n');
  }

  Widget _capsule(BuildContext context, _Status status, _Span span, Duration motion) {
    final thin = _bar && !_expanded;
    final near = _hovering || _grabbing;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: _focusChanged,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
          _collapse();
          widget.onActionDone?.call();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: MouseRegion(
        onEnter: (_) => _enter(),
        onExit: (_) => _exit(),
        cursor: _cursor,
        child: Listener(
          key: const ValueKey('app-window-island'),
          behavior: HitTestBehavior.opaque,
          onPointerDown: _down,
          onPointerMove: _move,
          onPointerUp: _up,
          onPointerCancel: _cancel,
          child: Tooltip(
            message: _hint(context.l10n, status),
            excludeFromSemantics: true,
            triggerMode: TooltipTriggerMode.manual,
            // Where resting on it brings it out, it is not to say something at the same time.
            waitDuration: widget.hoverExpand ? _hintDelay : null,
            child: ConstrainedBox(
              constraints: _bar
                  ? BoxConstraints(
                      minWidth: math.min(kAppIslandBarReach.width, span.roomFor(widget.dock)),
                      minHeight: _reachAbove + kAppIslandBarReach.height,
                    )
                  : const BoxConstraints(),
              child: Padding(
                padding: EdgeInsets.only(top: _reachAbove),
                child: Align(
                  alignment: Alignment.topCenter,
                  widthFactor: 1,
                  heightFactor: 1,
                  child: TweenAnimationBuilder<Decoration>(
                    tween: DecorationTween(
                      end: _face(thin: thin, near: near),
                    ),
                    duration: motion,
                    curve: KdTokens.curve,
                    builder: (context, face, child) => DecoratedBox(decoration: face, child: child),
                    child: AnimatedSize(
                      duration: motion,
                      curve: KdTokens.curve,
                      alignment: _bar ? Alignment.center : Alignment.centerLeft,
                      child: thin
                          ? Semantics(
                              label: status.label,
                              child: Padding(
                                padding: const EdgeInsets.all(_barPad),
                                child: AppIslandBar(
                                  key: const ValueKey('app-island-bar'),
                                  shape: status.shape,
                                  color: status.barColor,
                                  near: near,
                                ),
                              ),
                            )
                          : _bar
                          ? _Reveal(motion: motion, child: _words(context, status, span, motion))
                          : _words(context, status, span, motion),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The black of the capsule; behind the thin bar only a shade, so that the bar is seen on a
  /// light picture as well.
  Decoration _face({required bool thin, required bool near}) => ShapeDecoration(
    color: Colors.black.withValues(alpha: !thin ? 1 : (near ? 0.7 : 0.48)),
    shape: StadiumBorder(
      side: BorderSide(color: Colors.white.withValues(alpha: thin ? 0.2 : 0.14), width: 0.5),
    ),
    shadows: [
      if (!thin)
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.38),
          blurRadius: 14,
          offset: const Offset(0, 4),
        ),
    ],
  );

  /// What is in the capsule: the status, and the buttons where it is out.
  Widget _words(BuildContext context, _Status status, _Span span, Duration motion) {
    const t = KdTokens.dark;
    final expanded = _expanded;
    final budget = span.roomFor(widget.dock) - (expanded ? _expandedFixed : _collapsedFixed);
    return SizedBox(
      height: expanded ? kAppIslandExpandedHeight : kAppIslandCollapsedHeight,
      child: Padding(
        padding: const EdgeInsets.only(left: _padStart),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _StatusMark(status: status, size: _dotSize),
              if (budget >= _minTextWidth) ...[
                const SizedBox(width: _markGap),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: budget),
                  child: Text(
                    status.label,
                    key: const ValueKey('app-island-status'),
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: _textStyle(context, status.color),
                  ),
                ),
              ],
              if (expanded)
                _Reveal(
                  motion: motion,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(width: 8),
                      Container(
                        width: 1,
                        height: 14,
                        color: t.textPrimary.withValues(alpha: 0.2),
                      ),
                      const SizedBox(width: 6),
                      Row(
                        key: _buttons,
                        mainAxisSize: MainAxisSize.min,
                        children: _buttonRow(context),
                      ),
                      const SizedBox(width: _padEndOut),
                    ],
                  ),
                )
              else
                const SizedBox(width: _padEnd),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buttonRow(BuildContext context) {
    final l = context.l10n;
    final maximized = widget.maximized;
    return [
      _IslandButton(
        key: const ValueKey('app-island-minimize'),
        icon: Icons.remove_rounded,
        label: l.appWindowButtonMinimize,
        onPressed: _act(widget.onMinimize),
      ),
      _IslandButton(
        key: const ValueKey('app-island-maximize'),
        icon: maximized ? Icons.filter_none_rounded : Icons.crop_square_rounded,
        iconSize: maximized ? 14 : _iconSize,
        label: maximized ? l.appWindowButtonRestore : l.appWindowButtonMaximize,
        onPressed: _act(widget.onToggleMaximize),
      ),
      if (_hasMenu)
        _IslandButton(
          key: const ValueKey('app-island-more'),
          icon: Icons.more_horiz_rounded,
          label: l.appIslandMore,
          hint: l.appIslandMoreHint,
          selected: _menuOpen,
          onPressed: () {
            if (_swallow) return;
            if (_menu.isOpen) {
              _menu.close();
            } else {
              _menu.open();
            }
          },
        ),
      _IslandButton(
        key: const ValueKey('app-island-close'),
        icon: Icons.close_rounded,
        label: l.appWindowButtonClose,
        hint: l.appIslandCloseHint,
        danger: true,
        onPressed: _act(widget.onClose),
      ),
    ];
  }

  // The status ------------------------------------------------------------------

  _Status _statusOf(BuildContext context) {
    final l = context.l10n;
    const t = KdTokens.dark;
    switch (widget.link) {
      case AppIslandLink.lost:
        return _Status(
          _Mark.ring,
          t.danger,
          t.textPrimary,
          l.appIslandStatusLost,
          AppIslandBarShape.broken,
        );
      case AppIslandLink.reconnecting:
        return _Status(
          _Mark.spinner,
          _poorColor,
          t.textPrimary,
          l.appIslandStatusReconnecting,
          AppIslandBarShape.busy,
        );
      case AppIslandLink.good || AppIslandLink.poor:
        break;
    }
    if (widget.paused) {
      return _Status(
        _Mark.ring,
        t.textTertiary,
        t.textSecondary,
        l.appWindowPaused,
        AppIslandBarShape.paused,
        barColor: _idleColor,
      );
    }
    switch (widget.picture) {
      case AppIslandPicture.waiting:
        return _Status(
          _Mark.spinner,
          t.accent,
          t.textPrimary,
          l.appIslandStatusWaiting,
          AppIslandBarShape.busy,
        );
      case AppIslandPicture.failed:
        return _Status(
          _Mark.ring,
          t.danger,
          t.textPrimary,
          l.appIslandStatusNoPicture,
          AppIslandBarShape.hollow,
        );
      case AppIslandPicture.ready:
        break;
    }
    if (widget.sizing) {
      return _Status(
        _Mark.spinner,
        t.accent,
        t.textPrimary,
        l.appViewResizing,
        AppIslandBarShape.busy,
      );
    }
    final presence = widget.presence;
    final fps = kAppIslandNominalFps[presence]!;
    return switch (presence) {
      AppWindowPresence.foreground when widget.link == AppIslandLink.poor => _Status(
        _Mark.dot,
        _poorColor,
        _poorColor,
        l.appIslandStatusPoor,
        AppIslandBarShape.weak,
      ),
      AppWindowPresence.foreground => _Status(
        _Mark.dot,
        t.success,
        t.textPrimary,
        l.appIslandStatusSharp(fps),
        AppIslandBarShape.full,
      ),
      AppWindowPresence.background => _Status(
        _Mark.dot,
        t.warning,
        t.warning,
        l.appIslandStatusBackground(fps),
        AppIslandBarShape.short,
      ),
      AppWindowPresence.hidden => _Status(
        _Mark.dot,
        t.textTertiary,
        t.textSecondary,
        l.appIslandStatusHidden(fps),
        AppIslandBarShape.brief,
        barColor: _idleColor,
      ),
    };
  }

  TextStyle _textStyle(BuildContext context, Color color) =>
      Theme.of(context).textTheme.labelSmall!.copyWith(
        color: color,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.2,
        fontFeatures: KdTheme.tabularFigures,
      );

  // The menu -----------------------------------------------------------------------

  ThemeData _menuTheme(ThemeData base) {
    const t = KdTokens.dark;
    Color? overlay(Set<WidgetState> s) {
      if (s.contains(WidgetState.pressed)) return Colors.white.withValues(alpha: 0.16);
      if (s.contains(WidgetState.hovered) || _focusShown(s)) {
        return Colors.white.withValues(alpha: 0.09);
      }
      return null;
    }

    return base.copyWith(
      dividerTheme: DividerThemeData(
        color: Colors.white.withValues(alpha: 0.1),
        thickness: 1,
        space: 9,
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(t.surfaceRaised),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          shadowColor: const WidgetStatePropertyAll(Colors.black),
          elevation: const WidgetStatePropertyAll(8),
          padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: 6, horizontal: 6)),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
              side: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
            ),
          ),
        ),
      ),
      menuButtonTheme: MenuButtonThemeData(
        style: MenuItemButton.styleFrom(
          foregroundColor: t.textPrimary,
          iconColor: t.textSecondary,
          disabledForegroundColor: t.textTertiary,
          disabledIconColor: t.textTertiary,
          minimumSize: const Size(0, 34),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          textStyle: base.textTheme.bodyMedium!.copyWith(fontSize: 13, fontWeight: FontWeight.w500),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ).copyWith(overlayColor: WidgetStateProperty.resolveWith(overlay)),
      ),
    );
  }

  MenuStyle _menuStyle(_Span span) {
    final width = math.min(kAppIslandMenuWidth, math.max(0.0, span.window.width - 2 * 6));
    return MenuStyle(
      alignment: switch (widget.dock) {
        AppIslandDock.left => AlignmentDirectional.bottomStart,
        AppIslandDock.center => AlignmentDirectional.bottomCenter,
        AppIslandDock.right => AlignmentDirectional.bottomEnd,
      },
      minimumSize: WidgetStatePropertyAll(Size(width, 0)),
      maximumSize: WidgetStatePropertyAll(Size(width, double.infinity)),
    );
  }

  /// The menu's top-left corner is put at the point of the capsule's lower edge the
  /// alignment names; to hang it from its middle or its right end it is moved back by half
  /// its width, or all of it.
  Offset _menuOffset(_Span span) {
    final width = math.min(kAppIslandMenuWidth, math.max(0.0, span.window.width - 2 * 6));
    final dx = switch (widget.dock) {
      AppIslandDock.left => 0.0,
      AppIslandDock.center => -width / 2,
      AppIslandDock.right => -width,
    };
    return Offset(dx, 6);
  }

  List<Widget> _menuChildren(BuildContext context) {
    final l = context.l10n;
    const t = KdTokens.dark;
    final app = widget.appName;
    Widget icon(IconData data) => Icon(data, size: 18);
    Widget check(bool on) => SizedBox(
      width: 18,
      height: 18,
      child: on ? const Icon(Icons.check_rounded, size: 18) : null,
    );
    Widget item({
      Key? key,
      Widget? leading,
      required String label,
      required VoidCallback onPressed,
      String? hint,
      bool danger = false,
      bool? checked,
      bool radio = false,
      Widget? trailing,
      double? maxLabelWidth,
    }) {
      final child = MenuItemButton(
        key: key,
        leadingIcon: leading,
        trailingIcon: trailing,
        style: danger
            ? MenuItemButton.styleFrom(
                foregroundColor: t.danger,
                iconColor: t.danger,
              ).copyWith(
                overlayColor: WidgetStateProperty.resolveWith(
                  (s) => s.contains(WidgetState.pressed)
                      ? t.danger.withValues(alpha: 0.28)
                      : (s.contains(WidgetState.hovered) || _focusShown(s)
                            ? t.danger.withValues(alpha: 0.16)
                            : null),
                ),
              )
            : null,
        onPressed: onPressed,
        // A submenu is as wide as its widest entry and then cut off, not cut short: where
        // the labels are the other computer's words, each is held to the room there is.
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxLabelWidth ?? double.infinity),
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      );
      final marked = checked == null
          ? child
          : MergeSemantics(
              child: Semantics(
                checked: checked,
                inMutuallyExclusiveGroup: radio,
                child: child,
              ),
            );
      return hint == null
          ? marked
          : Tooltip(message: hint, waitDuration: const Duration(milliseconds: 700), child: marked);
    }

    final quality = widget.quality;
    final onQuality = widget.onQualityChanged;
    final mapping = widget.keyMapping;
    final onMapping = widget.onKeyMappingChanged;
    final onStyle = widget.onStyleChanged;
    final onDock = widget.onDockChanged;
    final win = _winKeyName();

    final others = widget.otherWindows;
    final onOpenWindow = widget.onOpenWindow;
    final open = <Widget>[
      if (_canOpenNew)
        item(
          key: const ValueKey('app-island-new-window'),
          leading: icon(Icons.add_box_outlined),
          label: l.appIslandNewWindow,
          hint: l.appIslandNewWindowHint,
          onPressed: widget.onOpenNewWindow!,
        ),
      if (_canOpenOthers)
        SubmenuButton(
          key: const ValueKey('app-island-other-windows'),
          leadingIcon: icon(Icons.web_asset_rounded),
          menuStyle: _subMenuStyle(maxHeight: _otherWindowsMaxHeight),
          menuChildren: [
            for (final other in others)
              item(
                key: ValueKey('app-island-other-window-${other.windowId}'),
                maxLabelWidth: other.frontmost
                    ? _otherWindowLabelWidth - _otherWindowTagWidth
                    : _otherWindowLabelWidth,
                label: other.title.trim().isEmpty ? l.appWindowUntitled : other.title.trim(),
                // A title that is cut short is whole in the tooltip.
                hint: other.title.trim().isEmpty ? null : other.title.trim(),
                trailing: other.frontmost
                    ? Text(
                        l.appWindowFrontmost,
                        style: Theme.of(context).textTheme.labelSmall!.copyWith(
                          color: t.textTertiary,
                        ),
                      )
                    : null,
                onPressed: () => onOpenWindow!(other.windowId),
              ),
          ],
          child: Text(l.appIslandOtherWindows(others.length)),
        ),
    ];
    final view = <Widget>[
      if (quality != null && onQuality != null)
        SubmenuButton(
          key: const ValueKey('app-island-quality'),
          leadingIcon: icon(Icons.speed_rounded),
          menuStyle: _subMenuStyle(),
          menuChildren: [
            for (final (preset, label) in [
              (QualityPreset.auto, l.sessionQualityAuto),
              (QualityPreset.speed, l.sessionQualitySpeed),
              (QualityPreset.balanced, l.sessionQualityBalanced),
              (QualityPreset.quality, l.sessionQualityQuality),
            ])
              item(
                key: ValueKey('app-island-quality-${preset.kind.name}'),
                leading: check(quality == preset),
                label: label,
                checked: quality == preset,
                radio: true,
                onPressed: () => onQuality(preset),
              ),
            if (quality.kind == QualityKind.custom)
              MenuItemButton(
                key: const ValueKey('app-island-quality-custom'),
                leadingIcon: check(true),
                child: Text(l.sessionQualityCustom),
              ),
          ],
          child: Text(l.sessionToolbarQuality),
        ),
      if (widget.onRefresh case final onRefresh?)
        item(
          key: const ValueKey('app-island-refresh'),
          leading: icon(Icons.refresh_rounded),
          label: l.appIslandRefresh,
          hint: l.appIslandRefreshHint,
          onPressed: onRefresh,
        ),
      if (widget.onFullDesktop case final onFullDesktop?)
        item(
          key: const ValueKey('app-island-full-desktop'),
          leading: icon(Icons.desktop_windows_outlined),
          label: l.appViewFullDesktopAction,
          hint: l.appViewFullDesktopTip,
          onPressed: onFullDesktop,
        ),
      if (widget.onToggleFullscreen case final onFullscreen?)
        item(
          key: const ValueKey('app-island-fullscreen'),
          leading: icon(
            widget.fullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
          ),
          label: widget.fullscreen ? l.sessionExitFullscreen : l.sessionFullscreen,
          hint: widget.fullscreen ? l.sessionExitFullscreenHint : null,
          onPressed: onFullscreen,
        ),
    ];
    final input = <Widget>[
      if (mapping != null && onMapping != null)
        item(
          key: const ValueKey('app-island-key-mapping'),
          leading: Icon(
            Icons.keyboard_command_key_rounded,
            size: 18,
            color: mapping ? t.accent : null,
          ),
          label: l.appViewKeyMappingLabel(_commandKey),
          hint: mapping
              ? l.appViewKeyMappingOnTip(_commandKey, win)
              : l.appViewKeyMappingOffTip(_commandKey, win),
          checked: mapping,
          trailing: mapping ? Icon(Icons.check_rounded, size: 18, color: t.accent) : null,
          onPressed: () => onMapping(!mapping),
        ),
      ...widget.extraMenuItems,
    ];
    final window = <Widget>[
      if (onStyle != null)
        SubmenuButton(
          key: const ValueKey('app-island-style'),
          leadingIcon: icon(Icons.horizontal_rule_rounded),
          menuStyle: _subMenuStyle(),
          menuChildren: [
            for (final (style, label) in [
              (AppIslandStyle.capsule, l.appIslandStyleCapsule),
              (AppIslandStyle.bar, l.appIslandStyleBar),
            ])
              item(
                key: ValueKey('app-island-style-${style.name}'),
                leading: check(widget.style == style),
                label: label,
                checked: widget.style == style,
                radio: true,
                onPressed: () => onStyle(style),
              ),
          ],
          child: Text(l.appIslandStyle),
        ),
      if (onDock != null)
        SubmenuButton(
          key: const ValueKey('app-island-position'),
          leadingIcon: icon(Icons.swap_horiz_rounded),
          menuStyle: _subMenuStyle(),
          menuChildren: [
            for (final (dock, label) in [
              (AppIslandDock.left, l.appIslandDockLeft),
              (AppIslandDock.center, l.appIslandDockCenter),
              (AppIslandDock.right, l.appIslandDockRight),
            ])
              item(
                key: ValueKey('app-island-dock-${dock.name}'),
                leading: check(widget.dock == dock),
                label: label,
                checked: widget.dock == dock,
                radio: true,
                onPressed: () => onDock(dock),
              ),
          ],
          child: Text(l.appIslandPosition),
        ),
      if (widget.onCloseAll case final onCloseAll?)
        item(
          key: const ValueKey('app-island-close-all'),
          leading: icon(Icons.cancel_presentation_outlined),
          label: l.appIslandCloseAll(app),
          hint: l.appIslandCloseAllHint,
          onPressed: onCloseAll,
        ),
    ];
    final quit = <Widget>[
      if (widget.canQuit && widget.onQuit != null)
        item(
          key: const ValueKey('app-island-quit'),
          leading: icon(Icons.power_settings_new_rounded),
          label: l.appIslandQuit(app),
          hint: l.appIslandQuitHint,
          danger: true,
          onPressed: widget.onQuit!,
        ),
    ];

    final groups = [open, view, input, window, quit].where((g) => g.isNotEmpty).toList();
    final device = widget.deviceName?.trim() ?? '';
    final rate = widget.framesPerSecond;
    final measured = rate == null || !rate.isFinite || rate < 0
        ? ''
        : l.appIslandMeasuredFps(rate.round());
    // The connection, and what really comes in over it.
    final detail = [
      widget.connectionDetail?.trim() ?? '',
      measured,
    ].where((part) => part.isNotEmpty).join(' · ');
    return [
      // The keyboard goes here when the menu opens: it is in the menu, so Esc and the arrow
      // keys are the menu's, and no entry is chosen (a submenu would open on being reached).
      Focus(
        focusNode: _menuStart,
        skipTraversal: true,
        child: _MenuHeader(app: app, facts: [device, detail]),
      ),
      for (final group in groups) ...[const Divider(), ...group],
    ];
  }

  MenuStyle _subMenuStyle({double maxHeight = double.infinity}) => MenuStyle(
    minimumSize: const WidgetStatePropertyAll(Size(150, 0)),
    maximumSize: WidgetStatePropertyAll(Size(kAppIslandMenuWidth, maxHeight)),
  );
}

/// A control that has the keyboard is drawn as it where the person is using the keyboard,
/// not where a click left the focus on it.
bool _focusShown(Set<WidgetState> states) =>
    states.contains(WidgetState.focused) &&
    FocusManager.instance.highlightMode == FocusHighlightMode.traditional;

/// The Command key as it is written on a Mac.
const String _commandKey = '⌘';

/// What the key that Windows (and Linux) controllers have where a Mac has Command is
/// called in a sentence.
String _winKeyName() => defaultTargetPlatform == TargetPlatform.linux ? 'Super' : 'Win';

/// How the room for the capsule is set: the window, and the left edge the capsule keeps
/// clear of what is at the window's corner (where there is room to).
@immutable
class _Span {
  const _Span(this.window, this.left);

  factory _Span.of(Size window, double clearLeft) {
    final wanted = math.max(kAppIslandEdgeGap, clearLeft);
    final left = window.width - wanted - kAppIslandEdgeGap >= kAppIslandMinSpan
        ? wanted
        : kAppIslandEdgeGap;
    return _Span(window, left);
  }

  final Size window;
  final double left;

  double get right => window.width - kAppIslandEdgeGap;

  /// The most room the capsule has docked at [dock]: to the left it begins right of the
  /// corner; in the middle or at the right it may give the corner up where it has no
  /// other room, as it only has to stay off it as far as it can.
  double roomFor(AppIslandDock dock) => math.max(
    0,
    dock == AppIslandDock.left ? right - left : window.width - 2 * kAppIslandEdgeGap,
  );

  @override
  bool operator ==(Object other) => other is _Span && other.window == window && other.left == left;

  @override
  int get hashCode => Object.hash(window, left);
}

/// Where the capsule is: against the side its dock names, or in the middle of the window
/// (as near as the span lets it be).
class _IslandLayout extends SingleChildLayoutDelegate {
  const _IslandLayout({required this.dock, required this.span, required this.top});

  final AppIslandDock dock;
  final _Span span;
  final double top;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(maxWidth: span.roomFor(dock), maxHeight: constraints.maxHeight);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final middle = (size.width - childSize.width) / 2;
    final x = switch (dock) {
      AppIslandDock.left => span.left,
      AppIslandDock.right => span.right - childSize.width,
      // Not nearer the corner than the span lets it be, where it fits beside it.
      AppIslandDock.center =>
        childSize.width <= span.right - span.left
            ? math.min(math.max(middle, span.left), span.right - childSize.width)
            : middle,
    };
    return Offset(x, top);
  }

  @override
  bool shouldRelayout(_IslandLayout old) => old.dock != dock || old.span != span || old.top != top;
}

// What the capsule says ----------------------------------------------------------

enum _Mark { dot, ring, spinner }

@immutable
class _Status {
  const _Status(this.mark, this.markColor, this.color, this.label, this.shape, {Color? barColor})
    : barColor = barColor ?? markColor;

  final _Mark mark;
  final Color markColor;
  final Color color;
  final String label;

  /// What it looks like as a thin bar.
  final AppIslandBarShape shape;
  final Color barColor;
}

/// The thin bar of a window that is sent no pictures: a colour that is none, and is seen on
/// the shade behind it.
const Color _idleColor = Color(0xFFCDD3DD);

/// A poor connection: between the amber of a window in the background and the red of a
/// fault.
const Color _poorColor = Color(0xFFFF9A52);

// The room the parts of the capsule need besides its words.
const double _padStart = 12;
const double _padEnd = 12;
const double _padEndOut = 6;
const double _markGap = 8;
const double _collapsedFixed = _padStart + _dotSize + _markGap + _padEnd;
const double _expandedFixed =
    _padStart + _dotSize + _markGap + 8 + 1 + 6 + 4 * _buttonSize + _padEndOut;

/// The rim of the translucent pill around the thin bar.
const double _barPad = 1.5;

/// How long the pointer rests on the island before it says what a press does, where resting
/// on it brings it out as well.
const Duration _hintDelay = Duration(milliseconds: 1200);

/// The least room for the words to be worth drawing.
const double _minTextWidth = 36;

/// The mark before the words: a dot where the picture comes in, a ring where it does not
/// come at all, a small turning arc while the other computer is laying the window out.
class _StatusMark extends StatelessWidget {
  const _StatusMark({required this.status, required this.size});

  final _Status status;
  final double size;

  @override
  Widget build(BuildContext context) {
    final color = status.markColor;
    final still = MediaQuery.disableAnimationsOf(context);
    return SizedBox(
      width: size,
      height: size,
      child: switch (status.mark) {
        _Mark.dot => AnimatedContainer(
          duration: KdTokens.fast,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color,
            boxShadow: [BoxShadow(color: color.withValues(alpha: 0.55), blurRadius: 6)],
          ),
        ),
        _Mark.ring => DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: color, width: 1.5),
          ),
        ),
        _Mark.spinner => OverflowBox(
          maxWidth: size + 3,
          maxHeight: size + 3,
          child: SizedBox(
            width: size + 3,
            height: size + 3,
            child: CircularProgressIndicator(
              strokeWidth: 1.6,
              value: still ? 0.72 : null,
              valueColor: AlwaysStoppedAnimation(color),
              backgroundColor: color.withValues(alpha: 0.25),
              strokeCap: StrokeCap.round,
            ),
          ),
        ),
      },
    );
  }
}

/// Fades [child] in when it comes into being.
class _Reveal extends StatelessWidget {
  const _Reveal({required this.motion, required this.child});

  final Duration motion;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: motion == Duration.zero ? 1 : 0, end: 1),
    duration: motion,
    curve: Curves.easeOut,
    builder: (context, value, child) => Opacity(opacity: value, child: child),
    child: child,
  );
}

/// One round button of the capsule. White on black; the one that closes goes red under
/// the pointer.
class _IslandButton extends StatelessWidget {
  const _IslandButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.hint,
    this.iconSize = _iconSize,
    this.danger = false,
    this.selected = false,
  });

  final IconData icon;

  /// What assistive technology calls it, and the first line of its tooltip.
  final String label;

  /// What else is worth saying about it: the second line of the tooltip.
  final String? hint;
  final VoidCallback onPressed;
  final double iconSize;
  final bool danger;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    const t = KdTokens.dark;
    final hot = danger ? const Color(0xFFE5484D) : Colors.white;
    return Tooltip(
      message: hint == null ? label : '$label\n$hint',
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        label: label,
        hint: hint,
        excludeSemantics: true,
        onTap: onPressed,
        child: IconButton(
          onPressed: onPressed,
          icon: Icon(icon, size: iconSize),
          style: ButtonStyle(
            fixedSize: const WidgetStatePropertyAll(Size.square(_buttonSize)),
            minimumSize: const WidgetStatePropertyAll(Size.square(_buttonSize)),
            maximumSize: const WidgetStatePropertyAll(Size.square(_buttonSize)),
            padding: const WidgetStatePropertyAll(EdgeInsets.zero),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: const WidgetStatePropertyAll(CircleBorder()),
            foregroundColor: WidgetStatePropertyAll(
              t.textPrimary.withValues(alpha: selected ? 1 : 0.86),
            ),
            overlayColor: const WidgetStatePropertyAll(Colors.transparent),
            backgroundColor: WidgetStateProperty.resolveWith((s) {
              if (s.contains(WidgetState.pressed)) {
                return hot.withValues(alpha: danger ? 0.8 : 0.28);
              }
              if (s.contains(WidgetState.hovered)) return hot.withValues(alpha: danger ? 1 : 0.18);
              if (_focusShown(s)) return Colors.white.withValues(alpha: 0.2);
              if (selected) return Colors.white.withValues(alpha: 0.14);
              return Colors.transparent;
            }),
            side: WidgetStateProperty.resolveWith(
              (s) => _focusShown(s)
                  ? BorderSide(color: Colors.white.withValues(alpha: 0.7), width: 1.5)
                  : BorderSide.none,
            ),
          ),
        ),
      ),
    );
  }
}

/// The top of the menu: the app, where it runs and how the connection is. It only tells.
class _MenuHeader extends StatelessWidget {
  const _MenuHeader({required this.app, required this.facts});

  final String app;

  /// What is said under the app, a line each: where it runs, how the connection is.
  final List<String> facts;

  @override
  Widget build(BuildContext context) {
    const t = KdTokens.dark;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            app,
            key: const ValueKey('app-island-menu-app'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.titleSmall!.copyWith(color: t.textPrimary),
          ),
          for (final (i, fact) in facts.where((f) => f.isNotEmpty).indexed)
            Text(
              fact,
              key: ValueKey('app-island-menu-fact-$i'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.bodySmall!.copyWith(
                color: t.textTertiary,
                fontFeatures: KdTheme.tabularFigures,
              ),
            ),
        ],
      ),
    );
  }
}
