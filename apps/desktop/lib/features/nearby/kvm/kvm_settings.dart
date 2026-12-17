import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../../l10n/l10n.dart';
import '../../home/home_styles.dart' show Reveal;
import 'kvm_hub.dart';
import 'kvm_texts.dart';
import 'kvm_widgets.dart';

/// The settings of keyboard and mouse sharing, folded away until asked for: the emergency
/// shortcut, holding Shift to cross an edge, how keys are matched, swapping Ctrl and Command
/// with a Mac or a Windows computer, and leaving the group.
class KvmSettingsSection extends StatefulWidget {
  const KvmSettingsSection({
    super.key,
    required this.hub,
    required this.run,
    required this.onLeave,
    this.initiallyOpen = false,
  });

  final KvmHub hub;

  /// Runs a call to the core and shows why it failed.
  final Future<void> Function(Future<void> Function() action) run;
  final VoidCallback onLeave;
  final bool initiallyOpen;

  @override
  State<KvmSettingsSection> createState() => _KvmSettingsSectionState();
}

class _KvmSettingsSectionState extends State<KvmSettingsSection> {
  late bool _open = widget.initiallyOpen;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final state = widget.hub.state;
    final self = widget.hub.local;
    final swappable = [
      for (final member in widget.hub.others)
        if (self != null && kvmCanSwapCtrlCommand(self.platform, member.platform)) member,
    ];
    final kvm = widget.hub.kvm;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          label: l.kvmSettingsTitle,
          child: InkWell(
            key: const ValueKey('kvm-settings-toggle'),
            borderRadius: BorderRadius.circular(KdTokens.rControl),
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8, vertical: KdTokens.s8),
              child: Row(
                children: [
                  Icon(Icons.tune_rounded, size: 18, color: t.textSecondary),
                  const SizedBox(width: KdTokens.s8),
                  Expanded(
                    child: Text(
                      l.kvmSettingsTitle,
                      style: text.titleSmall!.copyWith(color: t.textPrimary),
                    ),
                  ),
                  AnimatedRotation(
                    turns: _open ? 0.5 : 0,
                    duration: KdTokens.fast,
                    child: Icon(Icons.expand_more_rounded, color: t.textTertiary),
                  ),
                ],
              ),
            ),
          ),
        ),
        Reveal(
          show: _open,
          child: Padding(
            padding: const EdgeInsets.only(top: KdTokens.s8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                KvmHotkeyRow(
                  hotkey: state.releaseHotkey,
                  onSet: (hotkey) => kvm.setReleaseHotkey(hotkey),
                ),
                const SizedBox(height: KdTokens.s8),
                KvmSwitchTile(
                  key: const ValueKey('kvm-modifier-tile'),
                  switchKey: const ValueKey('kvm-modifier-switch'),
                  title: l.kvmModifierTitle,
                  body: l.kvmModifierBody,
                  value: state.requireModifier,
                  highlight: false,
                  onChanged: (on) => unawaited(widget.run(() => kvm.setRequireModifier(on))),
                ),
                const SizedBox(height: KdTokens.s8),
                KvmSwitchTile(
                  key: const ValueKey('kvm-translate-tile'),
                  switchKey: const ValueKey('kvm-translate-switch'),
                  title: l.kvmTranslateTitle,
                  body: l.kvmTranslateBody,
                  value: state.translatedKeys,
                  highlight: false,
                  onChanged: (on) => unawaited(widget.run(() => kvm.setTranslatedKeys(on))),
                ),
                for (final member in swappable) ...[
                  const SizedBox(height: KdTokens.s8),
                  KvmSwitchTile(
                    key: ValueKey('kvm-swap-tile-${member.deviceId}'),
                    switchKey: ValueKey('kvm-swap-${member.deviceId}'),
                    title: l.kvmSwapTitle(member.name),
                    body: l.kvmSwapBody,
                    value: member.swapCtrlCommand,
                    highlight: false,
                    onChanged: (on) =>
                        unawaited(widget.run(() => kvm.setSwapCtrlCommand(member.deviceId, on))),
                  ),
                ],
                if (widget.hub.others.isNotEmpty) ...[
                  const SizedBox(height: KdTokens.s8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: KdTokens.s16,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: t.surface,
                      borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
                      border: Border.all(color: t.outline),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            l.kvmLeaveBody,
                            style: text.bodySmall!.copyWith(color: t.textSecondary),
                          ),
                        ),
                        const SizedBox(width: KdTokens.s16),
                        OutlinedButton(
                          key: const ValueKey('kvm-leave'),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, KdTokens.compactControlHeight),
                            foregroundColor: t.danger,
                            side: BorderSide(color: t.danger.withValues(alpha: 0.5)),
                          ),
                          onPressed: widget.onLeave,
                          child: Text(l.kvmLeave),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// The emergency shortcut, with the way to record another one.
///
/// Recording listens to the keys while it is on: a shortcut is the modifiers held and the key
/// pressed, and has to hold at least one modifier.
class KvmHotkeyRow extends StatefulWidget {
  const KvmHotkeyRow({super.key, required this.hotkey, required this.onSet});

  final String hotkey;

  /// Stores a new shortcut. An [KdError] with `invalid_argument` means that the core does not
  /// accept it.
  final Future<void> Function(String hotkey) onSet;

  @override
  State<KvmHotkeyRow> createState() => _KvmHotkeyRowState();
}

enum _HotkeyProblem { needsModifier, keyUnsupported, rejected }

class _KvmHotkeyRowState extends State<KvmHotkeyRow> {
  bool _recording = false;
  _HotkeyProblem? _problem;
  final FocusNode _focus = FocusNode(debugLabel: 'shortcut recorder');

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _start() {
    setState(() {
      _recording = true;
      _problem = null;
    });
    _focus.requestFocus();
  }

  void _stop() => setState(() => _recording = false);

  KeyEventResult _onKey(KeyEvent event) {
    if (!_recording || event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final keyboard = HardwareKeyboard.instance;
    if (isModifierKey(key)) {
      setState(() => _problem = null);
      return KeyEventResult.handled;
    }
    final ctrl = keyboard.isControlPressed;
    final alt = keyboard.isAltPressed;
    final shift = keyboard.isShiftPressed;
    final meta = keyboard.isMetaPressed;
    if (!ctrl && !alt && !shift && !meta) {
      // Esc on its own gives up; any other key is a shortcut without a modifier.
      if (key == LogicalKeyboardKey.escape) {
        _stop();
      } else {
        setState(() => _problem = _HotkeyProblem.needsModifier);
      }
      return KeyEventResult.handled;
    }
    final hotkey = hotkeyFrom(key: key, ctrl: ctrl, alt: alt, shift: shift, meta: meta);
    if (hotkey == null) {
      setState(() => _problem = _HotkeyProblem.keyUnsupported);
      return KeyEventResult.handled;
    }
    unawaited(_apply(hotkey));
    return KeyEventResult.handled;
  }

  Future<void> _apply(String hotkey) async {
    try {
      await widget.onSet(hotkey);
      if (mounted) {
        setState(() {
          _recording = false;
          _problem = null;
        });
      }
    } on Object {
      if (mounted) setState(() => _problem = _HotkeyProblem.rejected);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final problem = switch (_problem) {
      _HotkeyProblem.needsModifier => l.kvmHotkeyNeedsModifier,
      _HotkeyProblem.keyUnsupported => l.kvmHotkeyKeyUnsupported,
      _HotkeyProblem.rejected => l.kvmHotkeyRejected,
      null => null,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 12),
      decoration: BoxDecoration(
        color: _recording ? t.accentSoft : t.surface,
        borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
        border: Border.all(
          color: _recording ? t.accent.withValues(alpha: 0.6) : t.outline,
          width: _recording ? 1.5 : 1,
        ),
      ),
      child: Focus(
        focusNode: _focus,
        onKeyEvent: (_, event) => _onKey(event),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l.kvmHotkeyTitle,
                        style: text.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l.kvmHotkeyBody,
                        style: text.bodySmall!.copyWith(color: t.textSecondary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: KdTokens.s16),
                if (_recording)
                  TextButton(
                    key: const ValueKey('kvm-hotkey-cancel'),
                    onPressed: _stop,
                    child: Text(l.actionCancel),
                  )
                else
                  OutlinedButton(
                    key: const ValueKey('kvm-hotkey-record'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, KdTokens.compactControlHeight),
                    ),
                    onPressed: _start,
                    child: Text(l.kvmHotkeyRecord),
                  ),
              ],
            ),
            const SizedBox(height: KdTokens.s8),
            if (_recording)
              Semantics(
                liveRegion: true,
                child: Text(
                  l.kvmHotkeyRecording,
                  key: const ValueKey('kvm-hotkey-recording'),
                  style: text.labelLarge!.copyWith(color: t.accent),
                ),
              )
            else
              KeyedSubtree(
                key: const ValueKey('kvm-hotkey'),
                child: KvmHotkeyCaps(hotkeyParts(widget.hotkey)),
              ),
            if (problem != null) ...[
              const SizedBox(height: 6),
              Text(
                problem,
                key: const ValueKey('kvm-hotkey-problem'),
                style: text.bodySmall!.copyWith(color: t.danger),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
