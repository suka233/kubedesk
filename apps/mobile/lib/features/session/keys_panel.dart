import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/mobile_prefs.dart';
import 'hid_keys.dart';
import 'modifier_state.dart';
import 'remote_keys.dart';

/// The special keys a phone keyboard lacks: modifiers that latch, Esc, Tab,
/// arrows, Home/End and, folded away, function keys and the rest.
class KeysPanel extends StatefulWidget {
  const KeysPanel({super.key, required this.keys, this.compact = false, this.onCtrlAltDel});

  final RemoteKeys keys;

  /// One scrolling row instead of the grid, for when space is short (the soft
  /// keyboard is up, or the phone is held sideways).
  final bool compact;

  /// Called after Ctrl+Alt+Del was sent (to show feedback).
  final VoidCallback? onCtrlAltDel;

  @override
  State<KeysPanel> createState() => _KeysPanelState();
}

class _KeysPanelState extends State<KeysPanel> {
  bool _expanded = false;

  RemoteKeys get _keys => widget.keys;

  void _haptic() {
    if (MobilePrefs.instance.haptics) unawaited(HapticFeedback.selectionClick());
  }

  Widget _mod(String label, Modifier key) => _ModifierCap(
    label: label,
    latch: _keys.modifiers.of(key),
    onTap: () {
      _haptic();
      _keys.modifiers.toggle(key);
    },
    onLongPress: () {
      unawaited(HapticFeedback.mediumImpact());
      _keys.modifiers.lock(key);
    },
  );

  Widget _tap(String label, int usage, {IconData? icon, String? semantics}) => _KeyCap(
    label: label,
    icon: icon,
    semantics: semantics,
    onTap: () {
      _haptic();
      _keys.tap(usage);
    },
  );

  Widget _repeat(String label, int usage, {IconData? icon, String? semantics}) =>
      _RepeatKeyCap(label: label, icon: icon, semantics: semantics, keys: _keys, usage: usage);

  /// Keys shown at all times: Esc, Tab, the modifiers, arrows, Home and End.
  List<Widget> _basicKeys() => [
    _tap('Esc', Hid.escape),
    _tap('Tab', Hid.tab),
    _mod('Ctrl', Modifier.ctrl),
    _mod('Alt', Modifier.alt),
    _mod('Shift', Modifier.shift),
    _mod('Win/\u2318', Modifier.meta),
    _repeat('', Hid.arrowLeft, icon: Icons.keyboard_arrow_left_rounded, semantics: 'Left'),
    _repeat('', Hid.arrowUp, icon: Icons.keyboard_arrow_up_rounded, semantics: 'Up'),
    _repeat('', Hid.arrowDown, icon: Icons.keyboard_arrow_down_rounded, semantics: 'Down'),
    _repeat('', Hid.arrowRight, icon: Icons.keyboard_arrow_right_rounded, semantics: 'Right'),
    _tap('Home', Hid.home),
    _tap('End', Hid.end),
  ];

  /// The rest: Delete, paging, function keys, Backspace, Enter, Ctrl+Alt+Del.
  List<Widget> _moreKeys() => [
    _repeat('Del', Hid.delete),
    _repeat('PgUp', Hid.pageUp),
    _repeat('PgDn', Hid.pageDown),
    _tap('Ins', Hid.insert),
    for (var i = 0; i < Hid.functionKeys.length; i++) _tap('F${i + 1}', Hid.functionKeys[i]),
    _repeat('', Hid.backspace, icon: Icons.backspace_outlined, semantics: 'Backspace'),
    _tap('', Hid.enter, icon: Icons.keyboard_return_rounded, semantics: 'Enter'),
    _KeyCap(
      label: 'Ctrl+Alt+Del',
      wide: true,
      onTap: () async {
        _haptic();
        await _keys.ctrlAltDel();
        widget.onCtrlAltDel?.call();
      },
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    final compact = widget.compact;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.42;
    const gap = KdTokens.s4 + 2;
    return Material(
      color: t.surfaceRaised,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(KdTokens.rCard),
        side: BorderSide(color: t.outline),
      ),
      clipBehavior: Clip.antiAlias,
      child: ListenableBuilder(
        listenable: _keys.modifiers,
        builder: (context, _) {
          if (compact) {
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.all(KdTokens.s8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final k in [..._basicKeys(), ..._moreKeys()]) ...[
                    k,
                    const SizedBox(width: gap),
                  ],
                ],
              ),
            );
          }
          return ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(
                      KdTokens.s8,
                      KdTokens.s8,
                      KdTokens.s8,
                      KdTokens.s4,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          alignment: WrapAlignment.center,
                          spacing: gap,
                          runSpacing: gap,
                          children: _basicKeys(),
                        ),
                        AnimatedSize(
                          duration: KdTokens.medium,
                          curve: KdTokens.curve,
                          alignment: Alignment.topCenter,
                          child: _expanded
                              ? Padding(
                                  padding: const EdgeInsets.only(top: KdTokens.s8),
                                  child: Wrap(
                                    alignment: WrapAlignment.center,
                                    spacing: gap,
                                    runSpacing: gap,
                                    children: _moreKeys(),
                                  ),
                                )
                              : const SizedBox(width: double.infinity),
                        ),
                      ],
                    ),
                  ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(left: KdTokens.s16),
                        child: Text(
                          l.sessionKeysModifierHint,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodySmall!.copyWith(color: t.textTertiary),
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => setState(() => _expanded = !_expanded),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_expanded ? l.sessionKeysLess : l.sessionKeysMore),
                          Icon(
                            _expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                            size: 20,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Look shared by every key of the panel.
class _CapShell extends StatelessWidget {
  const _CapShell({
    required this.child,
    required this.pressed,
    this.latch = ModifierLatch.off,
    this.wide = false,
  });

  final Widget child;
  final bool pressed;
  final ModifierLatch latch;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final locked = latch == ModifierLatch.locked;
    final once = latch == ModifierLatch.once;
    final bg = locked
        ? t.accent
        : once
        ? t.accentSoft
        : (pressed ? t.outline : t.surfaceSunken);
    final border = locked || once ? t.accent : (pressed ? t.outlineStrong : t.outline);
    return AnimatedContainer(
      duration: KdTokens.fast,
      constraints: BoxConstraints(
        minWidth: wide ? 128 : kdMinTouchTarget,
        minHeight: kdMinTouchTarget,
      ),
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        border: Border.all(color: border),
      ),
      child: DefaultTextStyle.merge(
        style: Theme.of(context).textTheme.labelLarge!.copyWith(
          color: locked ? t.onAccent : (once ? t.accent : t.textPrimary),
        ),
        child: IconTheme.merge(
          data: IconThemeData(
            color: locked ? t.onAccent : (once ? t.accent : t.textPrimary),
            size: 22,
          ),
          // widthFactor: the key is as wide as its label, not as wide as the row.
          child: Center(widthFactor: 1, heightFactor: 1, child: child),
        ),
      ),
    );
  }
}

Widget _capContent(String label, IconData? icon) =>
    icon != null ? Icon(icon) : Text(label, maxLines: 1, softWrap: false);

/// A key that is sent once per tap.
class _KeyCap extends StatefulWidget {
  const _KeyCap({
    required this.label,
    required this.onTap,
    this.icon,
    this.semantics,
    this.wide = false,
  });

  final String label;
  final IconData? icon;
  final String? semantics;
  final VoidCallback onTap;
  final bool wide;

  @override
  State<_KeyCap> createState() => _KeyCapState();
}

class _KeyCapState extends State<_KeyCap> {
  bool _down = false;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: widget.semantics ?? widget.label,
    excludeSemantics: true,
    onTap: widget.onTap,
    child: Listener(
      onPointerDown: (_) => setState(() => _down = true),
      onPointerUp: (_) => setState(() => _down = false),
      onPointerCancel: (_) => setState(() => _down = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: _CapShell(
          pressed: _down,
          wide: widget.wide,
          child: _capContent(widget.label, widget.icon),
        ),
      ),
    ),
  );
}

/// A modifier: tap latches it for the next key, long press holds it.
class _ModifierCap extends StatelessWidget {
  const _ModifierCap({
    required this.label,
    required this.latch,
    required this.onTap,
    required this.onLongPress,
  });

  final String label;
  final ModifierLatch latch;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final state = switch (latch) {
      ModifierLatch.off => '',
      ModifierLatch.once => ', ${l.sessionKeyOnce}',
      ModifierLatch.locked => ', ${l.sessionKeyLocked}',
    };
    return Semantics(
      button: true,
      selected: latch != ModifierLatch.off,
      label: '$label$state',
      excludeSemantics: true,
      onTap: onTap,
      onLongPress: onLongPress,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: onLongPress,
        child: _CapShell(
          pressed: false,
          latch: latch,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label, maxLines: 1, softWrap: false),
              if (latch == ModifierLatch.locked) ...[
                const SizedBox(width: 4),
                const Icon(Icons.lock_rounded, size: 12),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A key that repeats while it is held.
class _RepeatKeyCap extends StatefulWidget {
  const _RepeatKeyCap({
    required this.label,
    required this.keys,
    required this.usage,
    this.icon,
    this.semantics,
  });

  final String label;
  final IconData? icon;
  final String? semantics;
  final RemoteKeys keys;
  final int usage;

  @override
  State<_RepeatKeyCap> createState() => _RepeatKeyCapState();
}

class _RepeatKeyCapState extends State<_RepeatKeyCap> {
  static const _delay = Duration(milliseconds: 380);
  static const _interval = Duration(milliseconds: 60);

  Timer? _timer;
  bool _down = false;

  void _start() {
    setState(() => _down = true);
    if (MobilePrefs.instance.haptics) unawaited(HapticFeedback.selectionClick());
    widget.keys.tap(widget.usage);
    _timer?.cancel();
    _timer = Timer(_delay, () {
      _timer = Timer.periodic(_interval, (_) => widget.keys.tap(widget.usage));
    });
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    if (mounted && _down) setState(() => _down = false);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: widget.semantics ?? widget.label,
    excludeSemantics: true,
    onTap: () => widget.keys.tap(widget.usage),
    child: Listener(
      onPointerDown: (_) => _start(),
      onPointerUp: (_) => _stop(),
      onPointerCancel: (_) => _stop(),
      child: _CapShell(pressed: _down, child: _capContent(widget.label, widget.icon)),
    ),
  );
}
