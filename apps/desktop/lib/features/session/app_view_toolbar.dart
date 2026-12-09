import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../../util/line_separator.dart';
import '../../windowing/window_controls.dart';
import 'app_shell/app_shortcut_button.dart';
import 'app_shell/app_target.dart';
import 'session_app_view.dart';
import 'session_status.dart';
import 'toolbar_dock.dart';

/// The Command key as it is written on a Mac.
const String kCommandKey = '⌘';

/// What the key that Windows (and Linux) controllers have where a Mac has
/// Command is called in a sentence.
String appViewWinKeyName() => defaultTargetPlatform == TargetPlatform.linux ? 'Super' : 'Win';

/// The pointer has to rest in this strip at the top edge of the window, in its
/// middle, to bring the toolbar out. It is thin, so that the app's own title or
/// tab bar below it keeps the pointer, and the pointer has to rest in it (see
/// [kToolbarRevealDwell]), not just pass.
const Size kAppViewRevealZone = Size(240, 6);

/// The same for a window of its own. There the top of the window can belong to
/// the system: on Windows the first few pixels are the frame the window is
/// resized by, and the pointer over it never reaches the picture, so a strip at
/// the very edge cannot be rested in. The strip lies below that, in what is the
/// middle of the title bar, which has nothing to click there.
const Size kAppWindowRevealZone = Size(240, 12);

/// How far down from the top edge of a window of its own the strip begins: a
/// little more than the thickest frame the system draws over the top of it
/// (eight logical pixels on Windows).
const double kAppWindowEdgeGuard = 10;

/// How long the pointer has to rest in the strip of a window of its own. A
/// little longer than at the edge of a picture, as the strip is no longer at
/// the very edge.
const Duration kAppWindowRevealDwell = Duration(milliseconds: 400);

/// How far the pointer may move and still be at rest.
const double kAppViewRestSlop = 4;

/// About how wide the toolbar is. A window that is narrower than this and has buttons
/// of its own at its left corner gives the toolbar the room that is left of them, so that
/// it is not laid over them.
const double kAppViewToolbarSpan = 700;

/// How long the toolbar stays out when it is shown to a person for the first
/// time.
const Duration kAppViewIntroTime = Duration(milliseconds: 3400);

/// When the floating toolbar of a remote app is out. It is away by default, so
/// that the window is the app and nothing else, and comes out
///
/// - when the pointer rests in the middle of the top edge,
/// - at the shortcut (Ctrl+Alt+Shift+T), which also moves the keyboard to it,
/// - for a moment, once, when the window has the toolbar for the first time.
///
/// It goes back a moment after the pointer left it, and at once at Esc.
///
/// The pointer has to be at rest: every time it moves further than
/// [kAppViewRestSlop] in the strip, the wait begins again. A press in the strip
/// (the title bar is being dragged, or clicked) puts the toolbar off until the
/// pointer has been out of the strip and back, so that it does not come out over
/// a title bar that has just been let go of.
class AppViewToolbarReveal extends ChangeNotifier {
  AppViewToolbarReveal({this.dwell = kToolbarRevealDwell});

  /// How long the pointer has to rest in the strip.
  final Duration dwell;

  bool _overZone = false;
  bool _pressed = false;
  Offset _restAt = Offset.zero;
  bool _overToolbar = false;
  bool _revealed = false;
  bool _focused = false;
  bool _forced = false;
  bool _intro = false;
  bool _menuOpen = false;
  Timer? _dwell;
  Timer? _hide;
  Timer? _introTimer;

  /// The toolbar is out.
  bool get visible => _revealed || _overToolbar || _focused || _forced || _intro || _menuOpen;

  /// The pointer came onto the strip at the top edge, at [at].
  void zoneEntered([Offset at = Offset.zero]) {
    _overZone = true;
    _restAt = at;
    _hide?.cancel();
    if (_revealed || _pressed) return;
    _wait();
  }

  /// The pointer moved in the strip: it has to rest again.
  void zoneMoved(Offset at) {
    if (!_overZone || _revealed || _pressed || (at - _restAt).distance < kAppViewRestSlop) return;
    _restAt = at;
    _wait();
  }

  /// A button went down in the strip.
  void zonePressed() {
    _pressed = true;
    _dwell?.cancel();
  }

  void zoneExited() {
    _overZone = false;
    _pressed = false;
    _dwell?.cancel();
    _scheduleHide();
  }

  void _wait() {
    _dwell?.cancel();
    _dwell = Timer(dwell, () {
      if (!_overZone) return;
      _revealed = true;
      notifyListeners();
    });
  }

  void toolbarEntered() {
    _overToolbar = true;
    _hide?.cancel();
    notifyListeners();
  }

  void toolbarExited() {
    _overToolbar = false;
    notifyListeners();
    _scheduleHide();
  }

  /// The keyboard went into the toolbar, or left it.
  void focusChanged(bool focused) {
    final changed = _focused != focused || (!focused && _forced);
    _focused = focused;
    if (!focused) _forced = false;
    if (changed) notifyListeners();
  }

  /// A menu of the toolbar was opened or closed: the toolbar stays out while it is up,
  /// also where the pointer has gone to the menu.
  void menuChanged(bool open) {
    if (_menuOpen == open) return;
    _menuOpen = open;
    if (!open) _scheduleHide();
    notifyListeners();
  }

  /// Brings the toolbar out where the pointer is not, and keeps it out until
  /// the keyboard leaves it.
  void force() {
    _forced = true;
    notifyListeners();
  }

  /// Shows the toolbar for a moment, so that a person sees where it is.
  void introduce() {
    _intro = true;
    _introTimer?.cancel();
    _introTimer = Timer(kAppViewIntroTime, () {
      _intro = false;
      notifyListeners();
    });
    notifyListeners();
  }

  /// Puts the toolbar away at once, also where the pointer still is.
  void dismiss() {
    _cancelTimers();
    _overZone = false;
    _pressed = false;
    _overToolbar = false;
    _revealed = false;
    _forced = false;
    _intro = false;
    _menuOpen = false;
    notifyListeners();
  }

  void _scheduleHide() {
    if (!_revealed || _overZone || _overToolbar) return;
    _hide?.cancel();
    _hide = Timer(kToolbarHideDelay, () {
      if (_overZone || _overToolbar) return;
      _revealed = false;
      notifyListeners();
    });
  }

  void _cancelTimers() {
    _dwell?.cancel();
    _hide?.cancel();
    _introTimer?.cancel();
  }

  @override
  void dispose() {
    _cancelTimers();
    super.dispose();
  }
}

/// The toolbar of the window of a remote app, and the strip at the top edge that
/// brings it out. Over the picture; where the toolbar is away nothing of it is
/// there but the strip, which only watches the pointer.
class AppViewToolbarLayer extends StatelessWidget {
  const AppViewToolbarLayer({
    super.key,
    required this.reveal,
    required this.session,
    required this.appView,
    required this.stats,
    required this.onFullDesktop,
    required this.onEnd,
    required this.onActionDone,
    required this.scopeNode,
    this.zoneEnabled = true,
    this.zoneSize = kAppViewRevealZone,
    this.zoneInset = 0,
    this.clearLeft = kToolbarEdgeGap,
  });

  final AppViewToolbarReveal reveal;
  final RemoteSession session;
  final SessionAppView appView;
  final ValueListenable<SessionStats> stats;
  final VoidCallback onFullDesktop;
  final VoidCallback onEnd;

  /// Called after an action ran, to give keyboard focus back to the picture.
  final VoidCallback onActionDone;
  final FocusScopeNode scopeNode;

  /// The strip at the top edge is there (not while there is no picture to hover).
  final bool zoneEnabled;

  /// How large the strip is, and how far below the top edge it begins.
  final Size zoneSize;
  final double zoneInset;

  /// Where, from the left edge, the toolbar may begin where the window is too narrow for
  /// it to stand in the middle: the right end of the window's own buttons.
  final double clearLeft;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: ListenableBuilder(
      listenable: reveal,
      builder: (context, _) {
        final visible = reveal.visible;
        return LayoutBuilder(
          builder: (context, box) => Stack(
            children: [
              if (zoneEnabled)
                Align(
                  alignment: Alignment.topCenter,
                  child: Padding(
                    padding: EdgeInsets.only(top: zoneInset),
                    child: Listener(
                      behavior: HitTestBehavior.translucent,
                      onPointerDown: (_) => reveal.zonePressed(),
                      child: MouseRegion(
                        opaque: false,
                        hitTestBehavior: HitTestBehavior.translucent,
                        onEnter: (e) => reveal.zoneEntered(e.position),
                        onHover: (e) => reveal.zoneMoved(e.position),
                        onExit: (_) => reveal.zoneExited(),
                        child: SizedBox(
                          key: const ValueKey('app-view-reveal-zone'),
                          width: zoneSize.width,
                          height: zoneSize.height,
                        ),
                      ),
                    ),
                  ),
                ),
              Positioned(
                top: 10,
                left: box.maxWidth < kAppViewToolbarSpan
                    ? math.max(kToolbarEdgeGap, clearLeft)
                    : kToolbarEdgeGap,
                right: kToolbarEdgeGap,
                child: IgnorePointer(
                  ignoring: !visible,
                  child: ExcludeFocus(
                    excluding: !visible,
                    child: ExcludeSemantics(
                      excluding: !visible,
                      child: AnimatedSlide(
                        duration: KdTokens.medium,
                        curve: KdTokens.curve,
                        offset: visible ? Offset.zero : const Offset(0, -1.6),
                        child: AnimatedOpacity(
                          duration: KdTokens.medium,
                          opacity: visible ? 1 : 0,
                          child: Align(
                            alignment: Alignment.topCenter,
                            child: MouseRegion(
                              onEnter: (_) => reveal.toolbarEntered(),
                              onExit: (_) => reveal.toolbarExited(),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: AppViewToolbar(
                                  session: session,
                                  appView: appView,
                                  stats: stats,
                                  onFullDesktop: onFullDesktop,
                                  onEnd: onEnd,
                                  onActionDone: onActionDone,
                                  onEscape: () {
                                    reveal.dismiss();
                                    onActionDone();
                                  },
                                  onMenuChanged: reveal.menuChanged,
                                  scopeNode: scopeNode,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}

/// The floating toolbar of the window of a remote app. It is small, and holds
/// what the app needs of the window around it: how the connection is, the key
/// mapping, the way to the full desktop, full screen, and the end of the app.
class AppViewToolbar extends StatelessWidget {
  const AppViewToolbar({
    super.key,
    required this.session,
    required this.appView,
    required this.stats,
    required this.onFullDesktop,
    required this.onEnd,
    required this.onActionDone,
    this.onEscape,
    this.onMenuChanged,
    this.scopeNode,
  });

  final RemoteSession session;
  final SessionAppView appView;
  final ValueListenable<SessionStats> stats;

  /// Goes to the normal picture of the other computer.
  final VoidCallback onFullDesktop;

  /// Ends the remote app, and its window goes with it.
  final VoidCallback onEnd;

  /// Called after an action ran, to give keyboard focus back to the picture.
  final VoidCallback onActionDone;

  /// Esc, while the keyboard is in the toolbar.
  final VoidCallback? onEscape;

  /// A menu of the toolbar was opened or closed.
  final ValueChanged<bool>? onMenuChanged;
  final FocusScopeNode? scopeNode;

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
        onKeyEvent: (node, event) {
          if (onEscape != null &&
              event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            onEscape!();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Container(
          key: const ValueKey('app-view-toolbar'),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
          decoration: BoxDecoration(
            color: t.surfaceRaised.withValues(alpha: 0.97),
            borderRadius: BorderRadius.circular(99),
            border: Border.all(color: t.outline),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: t.isDark ? 0.5 : 0.18),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: ListenableBuilder(
            listenable: Listenable.merge([appView, window.fullscreen]),
            builder: (context, _) {
              final mapping = appView.keyMapping;
              final name = appView.appName ?? '';
              final device = nameOrId(session.peerName, session.peerId);
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _LinkChip(
                    stats: stats,
                    tooltip: [
                      if (name.isNotEmpty) l.appViewChipTip(name, device),
                      l.appViewToolbarHowTo,
                      l.appViewToolbarEscHint,
                    ].join('\n'),
                  ),
                  _divider(t),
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
                  _PillButton(
                    key: const ValueKey('app-view-full-desktop'),
                    icon: Icons.desktop_windows_outlined,
                    label: l.appViewFullDesktop,
                    tooltip: l.appViewFullDesktopTip,
                    onPressed: onFullDesktop,
                  ),
                  _divider(t),
                  if (appView.launch case final launch?)
                    AppShortcutButton(
                      target: AppTarget.of(session, launch.app, deviceName: device),
                      onOpenChanged: onMenuChanged,
                    ),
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
                  _PillButton(
                    key: const ValueKey('app-view-end'),
                    icon: Icons.power_settings_new_rounded,
                    label: l.appViewEndShort,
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

/// How the connection is: the quality dot, and the path, the delay and the rate
/// of pictures as the status of a session says them. Not a button; its tooltip
/// says where the toolbar comes from and how to bring it out.
class _LinkChip extends StatelessWidget {
  const _LinkChip({required this.stats, required this.tooltip});

  final ValueListenable<SessionStats> stats;
  final String tooltip;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: ListenableBuilder(
        listenable: stats,
        builder: (context, _) {
          final s = stats.value;
          final l = context.l10n;
          final t = context.kd;
          return Semantics(
            label: tooltip,
            child: Row(
              key: const ValueKey('app-view-link'),
              mainAxisSize: MainAxisSize.min,
              children: [
                KdStatusDot(tone: qualityTone(s), size: 7),
                const SizedBox(width: 7),
                Text.rich(
                  TextSpan(
                    children: joinFacts(context, [
                      TextSpan(text: linkPathShortLabel(l, s.path, route: s.directRoute)),
                      TextSpan(text: l.sessionUnitMs(s.rttMs)),
                      TextSpan(text: l.sessionUnitFps(s.fps.round())),
                    ]),
                  ),
                  style: Theme.of(context).textTheme.labelMedium!.copyWith(
                    color: t.textSecondary,
                    fontFeatures: KdTheme.tabularFigures,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    ),
  );
}

/// A button with a small icon and a few words, for the things the toolbar of a
/// remote app is for.
class _PillButton extends StatelessWidget {
  const _PillButton({
    super.key,
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.onPressed,
    this.selected = false,
    this.toggled,
    this.tone = KdTone.neutral,
  });

  final IconData icon;
  final String label;
  final String tooltip;
  final VoidCallback onPressed;

  /// Drawn as on.
  final bool selected;

  /// Told to assistive technology as the state of a switch, where it is one.
  final bool? toggled;

  /// [KdTone.danger] for a button that ends something.
  final KdTone tone;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final danger = tone == KdTone.danger;
    final fg = selected ? t.accent : (danger ? t.danger : t.textSecondary);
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
                    : (hovered
                          ? (danger ? t.dangerSoft : t.textPrimary.withValues(alpha: 0.07))
                          : Colors.transparent),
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
                      color: selected ? t.accent : (danger ? t.danger : t.textPrimary),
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
