import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../connect/connect_flow.dart';
import '../home/home_styles.dart' show Reveal;

class _ActivateIntent extends Intent {
  const _ActivateIntent();
}

/// A list row with the hover and focus look of the home cards. Tap, Enter or
/// Space calls [onActivate]; it is ignored while a connection flow runs, and a
/// null [onActivate] makes the row inert (no focus, no pointer cursor).
class AccountRowShell extends StatefulWidget {
  const AccountRowShell({
    super.key,
    required this.semanticsLabel,
    required this.onActivate,
    required this.builder,
  });

  final String semanticsLabel;
  final VoidCallback? onActivate;

  /// Builds the row content; `active` is true while hovered or focused.
  final Widget Function(BuildContext context, bool active, bool busy) builder;

  @override
  State<AccountRowShell> createState() => _AccountRowShellState();
}

class _AccountRowShellState extends State<AccountRowShell> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final enabled = widget.onActivate != null;
    return ValueListenableBuilder<bool>(
      valueListenable: ConnectFlow.running,
      builder: (context, busy, _) {
        final active = enabled && (_hovered || _focused);
        return MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: FocusableActionDetector(
            enabled: enabled,
            onShowFocusHighlight: (v) => setState(() => _focused = v),
            mouseCursor: enabled && !busy ? SystemMouseCursors.click : SystemMouseCursors.basic,
            shortcuts: const {
              SingleActivator(LogicalKeyboardKey.enter): _ActivateIntent(),
              SingleActivator(LogicalKeyboardKey.numpadEnter): _ActivateIntent(),
              SingleActivator(LogicalKeyboardKey.space): _ActivateIntent(),
            },
            actions: {
              _ActivateIntent: CallbackAction<_ActivateIntent>(
                onInvoke: (_) {
                  if (!busy) widget.onActivate?.call();
                  return null;
                },
              ),
            },
            child: Semantics(
              button: enabled,
              label: widget.semanticsLabel,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: enabled && !busy ? widget.onActivate : null,
                child: AnimatedContainer(
                  duration: KdTokens.fast,
                  constraints: const BoxConstraints(minHeight: 60),
                  padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 10),
                  decoration: BoxDecoration(
                    color: active ? t.surfaceSunken : Colors.transparent,
                    borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
                    border: Border.all(
                      color: _focused && enabled ? t.accent : Colors.transparent,
                      width: 1.5,
                    ),
                  ),
                  child: widget.builder(context, active, busy),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Platform icon in a tinted square, with a small status dot when [online]
/// is known.
class DeviceAvatar extends StatelessWidget {
  const DeviceAvatar({super.key, required this.platform, this.online, this.dimmed = false});

  final DevicePlatform platform;
  final bool? online;

  /// Offline look: no accent tint.
  final bool dimmed;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return SizedBox(
      width: 40,
      height: 40,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: dimmed ? t.surfaceSunken : t.accentSoft,
              borderRadius: BorderRadius.circular(KdTokens.rControl),
            ),
            child: Icon(
              platformIcon(platform),
              size: 19,
              color: dimmed ? t.textTertiary : t.accent,
            ),
          ),
          if (online != null)
            Positioned(
              right: -3,
              bottom: -3,
              child: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: online! ? t.success : t.outlineStrong,
                  shape: BoxShape.circle,
                  border: Border.all(color: t.surface, width: 2),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Up to [limit] small tag chips, then a "+N" chip for the rest.
class TagChips extends StatelessWidget {
  const TagChips({super.key, required this.tags, this.limit = 2});

  final List<String> tags;
  final int limit;

  @override
  Widget build(BuildContext context) {
    final shown = tags.take(limit).toList();
    final rest = tags.length - shown.length;
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final tag in shown) _Chip(tag),
        if (rest > 0) _Chip('+$rest'),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 120),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
        decoration: BoxDecoration(
          color: t.surfaceSunken,
          borderRadius: BorderRadius.circular(KdTokens.rSmall),
          border: Border.all(color: t.outline),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall!.copyWith(color: t.textSecondary),
        ),
      ),
    );
  }
}

/// The small text button at the end of a row.
class RowConnectButton extends StatelessWidget {
  const RowConnectButton({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => TextButton(
    style: TextButton.styleFrom(
      minimumSize: const Size(0, 30),
      padding: const EdgeInsets.symmetric(horizontal: 12),
    ),
    onPressed: onPressed,
    child: Text(label),
  );
}

/// "Show all 9" / "Show less" under a capped list.
class ShowAllToggle extends StatelessWidget {
  const ShowAllToggle({
    super.key,
    required this.expanded,
    required this.allLabel,
    required this.lessLabel,
    required this.onChanged,
  });

  final bool expanded;
  final String allLabel;
  final String lessLabel;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 30),
        padding: const EdgeInsets.symmetric(horizontal: 12),
      ),
      onPressed: () => onChanged(!expanded),
      icon: Icon(expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18),
      label: Text(expanded ? lessLabel : allLabel),
    ),
  );
}

/// A small spinner for the busy state of a button.
class ButtonSpinner extends StatelessWidget {
  const ButtonSpinner({super.key});

  @override
  Widget build(BuildContext context) =>
      const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2));
}

/// A one-line note above a list that failed to refresh: the list on screen is
/// the last one that loaded. It fades in and out without moving the rows
/// below it suddenly.
class StaleNotice extends StatelessWidget {
  const StaleNotice({super.key, required this.show, required this.onRetry});

  final bool show;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Reveal(
    show: show,
    child: _StaleLine(onRetry: onRetry),
  );
}

class _StaleLine extends StatelessWidget {
  const _StaleLine({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Padding(
      key: const ValueKey('account-list-stale'),
      padding: const EdgeInsets.fromLTRB(KdTokens.s8, 0, KdTokens.s8, KdTokens.s8),
      child: Semantics(
        liveRegion: true,
        container: true,
        child: Row(
          children: [
            Icon(Icons.cloud_off_rounded, size: 16, color: t.warning),
            const SizedBox(width: KdTokens.s8),
            Expanded(
              child: Text(
                l.accountListStale,
                style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textSecondary),
              ),
            ),
            TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 28),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: onRetry,
              child: Text(l.actionRetry),
            ),
          ],
        ),
      ),
    );
  }
}
