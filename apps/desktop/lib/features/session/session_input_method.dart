import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'session_view_state.dart';

/// Whether the computer on the other side of [session] is a Mac.
bool peerIsMac(RemoteSession session) => session.peerPlatform == DevicePlatform.macos;

/// Whether the Mac-style shortcut mapping does anything in [session]: a
/// computer that is not a Mac controls one. [local] is the platform of this
/// computer, the running one by default.
bool macShortcutMappingApplies(RemoteSession session, {TargetPlatform? local}) =>
    (local ?? defaultTargetPlatform) != TargetPlatform.macOS && peerIsMac(session);

final _chineseId = RegExp(
  'scim|tcim|pinyin|shuangpin|wubi|zhuyin|cangjie|chinese',
  caseSensitive: false,
);
final _han = RegExp(r'[\u3400-\u9fff]');
final _kanaOrHangul = RegExp(r'[\u1100-\u11ff\u3040-\u30ff\uac00-\ud7af]');

/// The short mark of an input source: "A" for one that types ASCII, "中" for a
/// Chinese one, else the first letter of its name.
String inputSourceMark(RemoteInputSource source) {
  if (source.asciiCapable) return 'A';
  final name = source.localizedName.trim();
  // Japanese and Korean names use Han characters too.
  if ((_chineseId.hasMatch(source.id) || _han.hasMatch(name)) && !_kanaOrHangul.hasMatch(name)) {
    return '中';
  }
  final text = name.isEmpty ? source.id : name;
  return text.isEmpty ? '?' : String.fromCharCode(text.runes.first).toUpperCase();
}

/// The toolbar button that shows the input source of the other computer and
/// switches it to the next one.
class RemoteInputSourceButton extends StatelessWidget {
  const RemoteInputSourceButton({
    super.key,
    required this.source,
    required this.onPressed,
    this.size = KdTokens.compactControlHeight,
  });

  final RemoteInputSource source;

  /// Null greys the button out.
  final VoidCallback? onPressed;
  final double size;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final enabled = onPressed != null;
    // A source that composes (Chinese, Japanese) stands out from plain typing.
    final composing = !source.asciiCapable;
    final tooltip =
        '${l.sessionInputSourceTip(source.localizedName)}\n'
        '${l.sessionInputSourceSwitchHint}';
    final fg = !enabled
        ? t.textTertiary
        : composing
        ? t.accent
        : t.textSecondary;
    return Tooltip(
      message: tooltip,
      child: KdHover(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        builder: (context, hovered) => Semantics(
          button: true,
          label: tooltip,
          enabled: enabled,
          excludeSemantics: true,
          child: InkResponse(
            onTap: onPressed,
            radius: size / 2 + 4,
            containedInkWell: true,
            highlightShape: BoxShape.rectangle,
            borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
            child: AnimatedContainer(
              duration: KdTokens.fast,
              width: size,
              height: size,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: composing && enabled
                    ? t.accentSoft
                    : (hovered && enabled
                          ? t.textPrimary.withValues(alpha: 0.07)
                          : Colors.transparent),
                borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
              ),
              child: Text(
                inputSourceMark(source),
                key: const ValueKey('session-input-source-mark'),
                style: TextStyle(
                  color: fg,
                  fontSize: 15,
                  height: 1.1,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A menu row with a title and, under it, a line that says what it does.
class _MenuText extends StatelessWidget {
  const _MenuText({required this.title, required this.hint, this.maxWidth = 260});

  final String title;
  final String hint;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(maxWidth: maxWidth),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(title),
          Text(
            hint,
            style: Theme.of(context).textTheme.bodySmall!.copyWith(color: context.kd.textTertiary),
          ),
        ],
      ),
    ),
  );
}

Widget _check(bool on) => SizedBox(
  width: 18,
  child: on ? const Icon(Icons.check_rounded, size: 18) : null,
);

/// The entry of the "more" menu that chooses which side's input method composes
/// the text: this computer's (the default) or the other one's.
class InputMethodMenuEntry extends StatelessWidget {
  const InputMethodMenuEntry({
    super.key,
    required this.session,
    required this.view,
    required this.enabled,
  });

  final RemoteSession session;
  final SessionViewState view;

  /// False while the other side does not allow input: the entry is greyed.
  final bool enabled;

  Future<void> _choose(BuildContext context, InputMethodMode mode) async {
    if (view.inputMethodMode == mode) return;
    final failed = context.l10n.sessionInputMethodFailed;
    try {
      await session.setInputMethodMode(mode);
      view.inputMethodMode = mode;
    } on Object {
      if (context.mounted) showKdToast(context, failed, tone: KdTone.danger);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    if (!enabled) {
      return Tooltip(
        message: l.sessionAssistNotAllowed,
        child: MenuItemButton(
          leadingIcon: const Icon(Icons.translate_rounded),
          child: Text(l.sessionInputMethod),
        ),
      );
    }
    Widget item(InputMethodMode mode, String title, String hint) => MenuItemButton(
      key: ValueKey('input-method-${mode.name}'),
      closeOnActivate: false,
      leadingIcon: _check(view.inputMethodMode == mode),
      onPressed: () => unawaited(_choose(context, mode)),
      child: _MenuText(title: title, hint: hint, maxWidth: 320),
    );
    return SubmenuButton(
      key: const ValueKey('input-method-menu'),
      leadingIcon: const Icon(Icons.translate_rounded),
      menuChildren: [
        item(InputMethodMode.local, l.sessionInputMethodLocal, l.sessionInputMethodLocalHint),
        item(InputMethodMode.remote, l.sessionInputMethodRemote, l.sessionInputMethodRemoteHint),
      ],
      child: Text(l.sessionInputMethod),
    );
  }
}

/// The entry of the "more" menu that turns the Mac-style shortcuts (Ctrl acts
/// as Command) on and off for this session. The caller shows it only where
/// [macShortcutMappingApplies].
class MacShortcutMenuEntry extends StatefulWidget {
  const MacShortcutMenuEntry({super.key, required this.session, required this.enabled});

  final RemoteSession session;

  /// False while the other side does not allow input: the entry is greyed.
  final bool enabled;

  @override
  State<MacShortcutMenuEntry> createState() => _MacShortcutMenuEntryState();
}

class _MacShortcutMenuEntryState extends State<MacShortcutMenuEntry> {
  Future<void> _toggle() async {
    final failed = context.l10n.sessionMacShortcutsFailed;
    try {
      await widget.session.setMacShortcutMapping(!widget.session.macShortcutMapping);
    } on Object {
      if (mounted) showKdToast(context, failed, tone: KdTone.danger);
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final on = widget.session.macShortcutMapping;
    final entry = MenuItemButton(
      key: const ValueKey('mac-shortcut-mapping'),
      closeOnActivate: false,
      leadingIcon: const Icon(Icons.keyboard_command_key_rounded),
      // The rows around it lead with an icon, so the state goes at the end.
      trailingIcon: on ? const Icon(Icons.check_rounded, size: 18) : null,
      onPressed: widget.enabled ? () => unawaited(_toggle()) : null,
      child: _MenuText(title: l.sessionMacShortcuts, hint: l.sessionMacShortcutsHint),
    );
    return widget.enabled ? entry : Tooltip(message: l.sessionAssistNotAllowed, child: entry);
  }
}
