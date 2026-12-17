import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../../l10n/l10n.dart';
import 'kvm_layout.dart';

/// Height the drawing takes at most and at least, in logical pixels.
const double kKvmEditorMaxHeight = 380;
const double kKvmEditorMinHeight = 170;

/// How far, in logical pixels, an arrow key moves a screen that was picked up.
const double kKvmNudge = 14;

/// Draws every screen of every device of the group to scale, the way the system draws the
/// arrangement of displays, and lets them be dragged.
///
/// A screen is dragged with the rest of the screens of its device. Where it is let go it snaps to
/// the nearest edge of another screen; the edges that then connect are lit while it is dragged.
/// An arrangement the core could not use (a screen alone, the group cut in two, no room) is
/// refused and the screens go back. A change is handed to [onCommit], which takes every screen
/// of the group.
class KvmLayoutEditor extends StatefulWidget {
  const KvmLayoutEditor({
    super.key,
    required this.members,
    required this.localId,
    required this.onCommit,
    required this.onError,
  });

  final List<KvmMember> members;

  /// The member that is this computer; its screens stand out.
  final String? localId;

  /// Applies the arrangement.
  final Future<void> Function(List<KvmScreen> screens) onCommit;

  /// Hears why [onCommit] failed; the drawing goes back to what the core has.
  final ValueChanged<Object> onError;

  @override
  State<KvmLayoutEditor> createState() => _KvmLayoutEditorState();
}

class _Drag {
  _Drag(this.keys, this.start, this.grabbed, this.keyboard);

  /// The screens that move together.
  final Set<String> keys;
  final Rect start;
  final String grabbed;
  final bool keyboard;

  /// How far the drag has gone, in group pixels.
  Offset delta = Offset.zero;
  KvmSnap? snap;
}

class _KvmLayoutEditorState extends State<KvmLayoutEditor> {
  _Drag? _drag;
  KvmLayoutIssue? _issue;

  /// The arrangement just sent, shown until the state that follows it arrives.
  List<KvmScreen>? _sent;

  /// The group's extent while a drag goes on, so that the drawing does not move under it.
  Rect? _frozenWorld;
  String? _focused;

  List<KvmScreen> get _shown => _sent ?? [for (final member in widget.members) ...member.screens];

  @override
  void didUpdateWidget(KvmLayoutEditor old) {
    super.didUpdateWidget(old);
    if (_sent != null && !_samePlaces(old.members, widget.members)) _sent = null;
  }

  static bool _samePlaces(List<KvmMember> a, List<KvmMember> b) {
    final left = [for (final m in a) ...m.screens];
    final right = [for (final m in b) ...m.screens];
    if (left.length != right.length) return false;
    for (var i = 0; i < left.length; i++) {
      if (kvmScreenKey(left[i]) != kvmScreenKey(right[i]) ||
          left[i].x != right[i].x ||
          left[i].y != right[i].y) {
        return false;
      }
    }
    return true;
  }

  Rect _worldOf(List<KvmScreen> screens) {
    var world = screens.first.rect;
    for (final screen in screens.skip(1)) {
      world = world.expandToInclude(screen.rect);
    }
    final bigger = screens.map((s) => math.max(s.width, s.height)).reduce(math.max).toDouble();
    return world.inflate(bigger * 0.22);
  }

  Set<String> _deviceOf(String key, List<KvmScreen> screens) {
    final device = screens.firstWhere((s) => kvmScreenKey(s) == key).deviceId;
    return {
      for (final screen in screens)
        if (screen.deviceId == device) kvmScreenKey(screen),
    };
  }

  void _begin(String key, {required bool keyboard}) {
    final screens = _shown;
    final keys = _deviceOf(key, screens);
    final start = screens
        .where((s) => keys.contains(kvmScreenKey(s)))
        .map((s) => s.rect)
        .reduce((a, b) => a.expandToInclude(b));
    setState(() {
      _issue = null;
      _sent = null;
      _frozenWorld = _worldOf(screens);
      _drag = _Drag(keys, start, key, keyboard);
    });
  }

  double _alignSnap(double scale) => 10 / scale;

  void _move(Offset groupDelta, double scale) {
    final drag = _drag;
    if (drag == null) return;
    setState(() {
      drag.delta += groupDelta;
      drag.snap = kvmSnap(
        _shown,
        drag.keys,
        drag.delta,
        alignSnap: _alignSnap(scale),
      );
    });
  }

  Future<void> _finish({required bool commit}) async {
    final drag = _drag;
    if (drag == null) return;
    final screens = _shown;
    final snap = drag.snap;
    KvmLayoutIssue? issue;
    List<KvmScreen>? next;
    if (commit && drag.delta != Offset.zero) {
      if (snap == null) {
        issue = KvmLayoutIssue.noRoom;
      } else {
        issue = kvmCheckMove(screens, drag.keys, snap.delta);
        if (issue == null && snap.delta != Offset.zero) {
          next = kvmApplyDelta(screens, drag.keys, snap.delta);
        }
      }
    }
    setState(() {
      _drag = null;
      _frozenWorld = null;
      _issue = issue;
      if (next != null) _sent = next;
    });
    if (next != null) await _send(next);
  }

  Future<void> _lineUp() async {
    final next = kvmLineUp(widget.members, firstDeviceId: widget.localId);
    setState(() {
      _issue = null;
      _sent = next;
    });
    await _send(next);
  }

  Future<void> _send(List<KvmScreen> screens) async {
    try {
      await widget.onCommit(screens);
    } on Object catch (error) {
      if (mounted) setState(() => _sent = null);
      widget.onError(error);
    }
  }

  KeyEventResult _key(String key, KeyEvent event, double scale) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final drag = _drag;
    final k = event.logicalKey;
    if (k == LogicalKeyboardKey.space || k == LogicalKeyboardKey.enter) {
      if (drag == null) {
        _begin(key, keyboard: true);
      } else if (drag.keyboard) {
        unawaited(_finish(commit: true));
      }
      return KeyEventResult.handled;
    }
    if (drag == null || !drag.keyboard) return KeyEventResult.ignored;
    if (k == LogicalKeyboardKey.escape) {
      unawaited(_finish(commit: false));
      return KeyEventResult.handled;
    }
    final step = kKvmNudge / scale;
    final delta = switch (k) {
      LogicalKeyboardKey.arrowLeft => Offset(-step, 0),
      LogicalKeyboardKey.arrowRight => Offset(step, 0),
      LogicalKeyboardKey.arrowUp => Offset(0, -step),
      LogicalKeyboardKey.arrowDown => Offset(0, step),
      _ => null,
    };
    if (delta == null) return KeyEventResult.ignored;
    _move(delta, scale);
    return KeyEventResult.handled;
  }

  String _nameOf(String deviceId) {
    for (final member in widget.members) {
      if (member.deviceId == deviceId) return member.name;
    }
    return deviceId;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final screens = _shown;
    if (screens.isEmpty) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    final split = kvmComponents(screens) > 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final world = _frozenWorld ?? _worldOf(screens);
            final width = constraints.maxWidth;
            final scale = math.min(width / world.width, kKvmEditorMaxHeight / world.height);
            final height = (world.height * scale).clamp(kKvmEditorMinHeight, kKvmEditorMaxHeight);
            final origin = Offset(
              (width - world.width * scale) / 2 - world.left * scale,
              (height - world.height * scale) / 2 - world.top * scale,
            );
            Rect place(Rect group) => Rect.fromLTWH(
              origin.dx + group.left * scale,
              origin.dy + group.top * scale,
              group.width * scale,
              group.height * scale,
            );
            final drag = _drag;
            final dragging = drag?.keys ?? const <String>{};
            final linkSet = drag?.snap?.links ?? const <KvmLink>[];
            final moved = drag == null
                ? screens
                : kvmApplyDelta(screens, drag.keys, drag.snap?.delta ?? drag.delta);
            final resting = kvmLinks(drag == null ? screens : moved);
            final devices = <String>[];
            for (final member in widget.members) {
              devices.add(member.deviceId);
            }
            final ordered = [
              ...screens.where((s) => !dragging.contains(kvmScreenKey(s))),
              ...screens.where((s) => dragging.contains(kvmScreenKey(s))),
            ];
            return Semantics(
              container: true,
              child: Container(
                height: height.toDouble(),
                decoration: BoxDecoration(
                  color: t.surfaceSunken,
                  borderRadius: BorderRadius.circular(KdTokens.rCard - 2),
                  border: Border.all(color: t.outline),
                ),
                clipBehavior: Clip.antiAlias,
                child: Stack(
                  children: [
                    // Keyed, because the one being dragged moves to the end of the list, over the
                    // others, and must keep its gesture while it does.
                    for (final screen in ordered)
                      Builder(
                        key: ValueKey('tile-${kvmScreenKey(screen)}'),
                        builder: (context) {
                          final key = kvmScreenKey(screen);
                          final isDragged = dragging.contains(key);
                          var rect = screen.rect;
                          if (isDragged && drag != null) rect = rect.shift(drag.delta);
                          final frame = place(rect);
                          final index = devices.indexOf(screen.deviceId);
                          final siblings = widget.members
                              .firstWhere((m) => m.deviceId == screen.deviceId)
                              .screens;
                          final n = siblings.indexWhere((s) => s.displayId == screen.displayId) + 1;
                          return Positioned(
                            left: frame.left,
                            top: frame.top,
                            width: frame.width,
                            height: frame.height,
                            child: _ScreenTile(
                              key: ValueKey('kvm-screen-${screen.deviceId}-${screen.displayId}'),
                              name: _nameOf(screen.deviceId),
                              screenNumber: n,
                              several: siblings.length > 1,
                              width: screen.width,
                              height: screen.height,
                              local: screen.deviceId == widget.localId,
                              colorIndex: index,
                              dragged: isDragged,
                              focused: _focused == key,
                              pickedUp: isDragged && (drag?.keyboard ?? false),
                              onFocus: (focus) => setState(() {
                                if (focus) {
                                  _focused = key;
                                } else if (_focused == key) {
                                  _focused = null;
                                }
                              }),
                              onKey: (event) => _key(key, event, scale),
                              onPanStart: () => _begin(key, keyboard: false),
                              onPanUpdate: (delta) => _move(delta / scale, scale),
                              onPanEnd: () => unawaited(_finish(commit: true)),
                              onPanCancel: () => unawaited(_finish(commit: false)),
                            ),
                          );
                        },
                      ),
                    if (drag?.snap != null)
                      for (final screen in screens.where((s) => dragging.contains(kvmScreenKey(s))))
                        Builder(
                          builder: (context) {
                            final frame = place(screen.rect.shift(drag!.snap!.delta));
                            return Positioned(
                              left: frame.left,
                              top: frame.top,
                              width: frame.width,
                              height: frame.height,
                              child: IgnorePointer(
                                child: DecoratedBox(
                                  key: const ValueKey('kvm-ghost'),
                                  decoration: BoxDecoration(
                                    color: t.accent.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(KdTokens.rSmall),
                                    border: Border.all(color: t.accent, width: 1.5),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                    Positioned.fill(
                      child: IgnorePointer(
                        child: CustomPaint(
                          key: const ValueKey('kvm-links'),
                          painter: _LinksPainter(
                            resting: [for (final link in resting) _scaled(link, place)],
                            lit: [for (final link in linkSet) _scaled(link, place)],
                            color: t.accent,
                            restColor: t.success.withValues(alpha: 0.75),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
        const SizedBox(height: KdTokens.s8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: AnimatedSwitcher(
                duration: KdTokens.fast,
                layoutBuilder: (current, previous) => Stack(
                  alignment: Alignment.centerLeft,
                  children: [...previous, ?current],
                ),
                child: _issue != null
                    ? Row(
                        key: ValueKey(_issue),
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.info_outline_rounded, size: 15, color: t.warning),
                          const SizedBox(width: KdTokens.s8),
                          Expanded(
                            child: Text(
                              switch (_issue!) {
                                KvmLayoutIssue.floating => l.kvmLayoutFloating,
                                KvmLayoutIssue.disconnected => l.kvmLayoutDisconnected,
                                KvmLayoutIssue.noRoom => l.kvmLayoutNoRoom,
                              },
                              key: const ValueKey('kvm-layout-issue'),
                              style: text.bodySmall!.copyWith(color: t.warning),
                            ),
                          ),
                        ],
                      )
                    : split
                    ? Text(
                        l.kvmLayoutSplit,
                        key: const ValueKey('kvm-layout-split'),
                        style: text.bodySmall!.copyWith(color: t.textSecondary),
                      )
                    : Text(
                        _drag?.keyboard ?? false ? l.kvmLayoutPickedUp : l.kvmLayoutKeyboard,
                        key: ValueKey(_drag?.keyboard ?? false),
                        style: text.bodySmall!.copyWith(color: t.textTertiary),
                      ),
              ),
            ),
            const SizedBox(width: KdTokens.s12),
            TextButton.icon(
              key: const ValueKey('kvm-line-up'),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 30),
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              onPressed: () => unawaited(_lineUp()),
              icon: const Icon(Icons.view_week_outlined, size: 16),
              label: Text(l.kvmLayoutAuto),
            ),
          ],
        ),
      ],
    );
  }
}

class _ScaledLink {
  const _ScaledLink(this.from, this.to);

  final Offset from;
  final Offset to;
}

_ScaledLink _scaled(KvmLink link, Rect Function(Rect) place) {
  final a = place(Rect.fromPoints(link.span.$1, link.span.$2));
  return _ScaledLink(a.topLeft, a.bottomRight);
}

/// Draws the edges along which the pointer can cross: thin where the screens rest, thick and
/// bright where the screen being dragged would connect.
class _LinksPainter extends CustomPainter {
  _LinksPainter({
    required this.resting,
    required this.lit,
    required this.color,
    required this.restColor,
  });

  final List<_ScaledLink> resting;
  final List<_ScaledLink> lit;
  final Color color;
  final Color restColor;

  @override
  void paint(Canvas canvas, Size size) {
    final thin = Paint()
      ..color = restColor
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (final link in resting) {
      canvas.drawLine(link.from, link.to, thin);
    }
    final glow = Paint()
      ..color = color.withValues(alpha: 0.28)
      ..strokeWidth = 12
      ..strokeCap = StrokeCap.round;
    final bright = Paint()
      ..color = color
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    for (final link in lit) {
      canvas.drawLine(link.from, link.to, glow);
      canvas.drawLine(link.from, link.to, bright);
    }
  }

  @override
  bool shouldRepaint(_LinksPainter old) =>
      old.color != color ||
      old.restColor != restColor ||
      !_same(old.resting, resting) ||
      !_same(old.lit, lit);

  static bool _same(List<_ScaledLink> a, List<_ScaledLink> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].from != b[i].from || a[i].to != b[i].to) return false;
    }
    return true;
  }
}

/// One screen of the drawing.
class _ScreenTile extends StatelessWidget {
  const _ScreenTile({
    super.key,
    required this.name,
    required this.screenNumber,
    required this.several,
    required this.width,
    required this.height,
    required this.local,
    required this.colorIndex,
    required this.dragged,
    required this.focused,
    required this.pickedUp,
    required this.onFocus,
    required this.onKey,
    required this.onPanStart,
    required this.onPanUpdate,
    required this.onPanEnd,
    required this.onPanCancel,
  });

  final String name;
  final int screenNumber;
  final bool several;
  final int width;
  final int height;
  final bool local;
  final int colorIndex;
  final bool dragged;
  final bool focused;
  final bool pickedUp;
  final ValueChanged<bool> onFocus;
  final KeyEventResult Function(KeyEvent) onKey;
  final VoidCallback onPanStart;
  final ValueChanged<Offset> onPanUpdate;
  final VoidCallback onPanEnd;
  final VoidCallback onPanCancel;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final brightness = Theme.of(context).brightness;
    final band = local ? t.accent : ParticipantPalette.solid(colorIndex + 1, brightness);
    final screen = l.kvmLayoutScreen(screenNumber);
    return Semantics(
      container: true,
      button: true,
      focusable: true,
      focused: focused,
      label: l.kvmLayoutScreenLabel(name, screen, width, height),
      hint: pickedUp ? l.kvmLayoutPickedUp : l.kvmLayoutKeyboard,
      child: Focus(
        onFocusChange: onFocus,
        onKeyEvent: (_, event) => onKey(event),
        child: MouseRegion(
          cursor: dragged ? SystemMouseCursors.grabbing : SystemMouseCursors.grab,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            // The screen follows the pointer from where it went down, not from where the drag
            // was recognised.
            dragStartBehavior: DragStartBehavior.down,
            onPanStart: (_) => onPanStart(),
            onPanUpdate: (details) => onPanUpdate(details.delta),
            onPanEnd: (_) => onPanEnd(),
            onPanCancel: onPanCancel,
            child: Tooltip(
              message: l.kvmLayoutScreenLabel(name, screen, width, height),
              waitDuration: const Duration(milliseconds: 600),
              child: AnimatedContainer(
                duration: KdTokens.fast,
                decoration: BoxDecoration(
                  color: local
                      ? Color.alphaBlend(
                          t.accent.withValues(alpha: t.isDark ? 0.22 : 0.12),
                          t.surface,
                        )
                      : t.surfaceRaised,
                  borderRadius: BorderRadius.circular(KdTokens.rSmall),
                  border: Border.all(
                    color: focused
                        ? t.accent
                        : local
                        ? t.accent
                        : t.outlineStrong,
                    width: local || focused ? 2 : 1,
                  ),
                  boxShadow: dragged
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: t.isDark ? 0.5 : 0.22),
                            blurRadius: 14,
                            offset: const Offset(0, 5),
                          ),
                        ]
                      : null,
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(height: 5, color: band),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(8, 5, 8, 4),
                        child: LayoutBuilder(
                          builder: (context, c) {
                            final roomy = c.maxHeight >= 40;
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: text.labelLarge!.copyWith(
                                    fontSize: 12.5,
                                    color: t.textPrimary,
                                  ),
                                ),
                                if (roomy)
                                  Text(
                                    [
                                      if (several) screen,
                                      if (c.maxWidth >= 130 || !several) '$width × $height',
                                    ].join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: text.bodySmall!.copyWith(
                                      fontSize: 11,
                                      color: t.textTertiary,
                                    ),
                                  ),
                                if (local && c.maxHeight >= 62) ...[
                                  const Spacer(),
                                  Align(
                                    alignment: Alignment.bottomLeft,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        color: t.accent,
                                        borderRadius: BorderRadius.circular(99),
                                      ),
                                      child: Text(
                                        l.kvmLayoutThis,
                                        style: text.labelSmall!.copyWith(
                                          color: t.onAccent,
                                          fontSize: 10.5,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
