import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// Whether an administrator fixed the way connections are accepted.
bool approvalIsManaged() =>
    KubeDeskClient.instance.hostSecurityAccess?.hostSecurity.managed.contains('approvalMode') ??
    false;

/// Rebuilds with [approvalIsManaged] whenever the host security state changes.
class ApprovalManagedBuilder extends StatelessWidget {
  const ApprovalManagedBuilder({super.key, required this.builder});

  final Widget Function(BuildContext context, bool managed) builder;

  @override
  Widget build(BuildContext context) {
    final access = KubeDeskClient.instance.hostSecurityAccess;
    if (access == null) return builder(context, false);
    return StreamBuilder<HostSecuritySettings>(
      initialData: access.hostSecurity,
      stream: access.hostSecurityChanges,
      builder: (context, snapshot) =>
          builder(context, (snapshot.data ?? access.hostSecurity).managed.contains('approvalMode')),
    );
  }
}

/// The three ways of accepting a connection, as one radio group.
class AcceptModeOptions extends StatelessWidget {
  const AcceptModeOptions({
    super.key,
    required this.value,
    required this.onChanged,
    this.managed = false,
  });

  final ApprovalMode value;
  final ValueChanged<ApprovalMode> onChanged;

  /// An administrator fixed the choice: the options show but cannot change.
  final bool managed;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final options = [
      (
        ApprovalMode.fixedPasswordDirect,
        l.settingsAcceptFixedTitle,
        l.settingsAcceptFixedHint,
        true,
      ),
      (
        ApprovalMode.passwordDirect,
        l.settingsAcceptPasswordTitle,
        l.settingsAcceptPasswordHint,
        false,
      ),
      (ApprovalMode.alwaysConfirm, l.settingsAcceptAlwaysTitle, l.settingsAcceptAlwaysHint, false),
    ];
    return Semantics(
      container: true,
      label: l.settingsAcceptTitle,
      child: FocusTraversalGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (managed)
              Padding(
                padding: const EdgeInsets.only(bottom: KdTokens.s8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: KdStatusPill(
                    key: const ValueKey('settings-accept-managed'),
                    label: l.settingsAcceptManaged,
                    icon: Icons.admin_panel_settings_outlined,
                  ),
                ),
              ),
            for (var i = 0; i < options.length; i++) ...[
              if (i > 0) const SizedBox(height: KdTokens.s8),
              _AcceptOption(
                key: ValueKey('settings-accept-${options[i].$1.name}'),
                title: options[i].$2,
                hint: options[i].$3,
                recommended: options[i].$4,
                selected: value == options[i].$1,
                enabled: !managed,
                onSelected: () => onChanged(options[i].$1),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _AcceptOption extends StatefulWidget {
  const _AcceptOption({
    super.key,
    required this.title,
    required this.hint,
    required this.recommended,
    required this.selected,
    required this.enabled,
    required this.onSelected,
  });

  final String title;
  final String hint;
  final bool recommended;
  final bool selected;
  final bool enabled;
  final VoidCallback onSelected;

  @override
  State<_AcceptOption> createState() => _AcceptOptionState();
}

class _AcceptOptionState extends State<_AcceptOption> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final selected = widget.selected;
    final border = _focused
        ? t.accent
        : selected
        ? t.accent.withValues(alpha: 0.6)
        : t.outline;
    final fill = selected
        ? t.accentSoft
        : (_hovered && widget.enabled ? t.surfaceSunken : Colors.transparent);
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      enabled: widget.enabled,
      label: widget.title,
      hint: widget.hint,
      child: ExcludeSemantics(
        child: Opacity(
          opacity: widget.enabled ? 1 : 0.6,
          child: FocusableActionDetector(
            enabled: widget.enabled,
            mouseCursor: widget.enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
            onShowFocusHighlight: (v) => setState(() => _focused = v),
            onShowHoverHighlight: (v) => setState(() => _hovered = v),
            shortcuts: const {
              SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
              SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
            },
            actions: {
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  widget.onSelected();
                  return null;
                },
              ),
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.enabled ? widget.onSelected : null,
              child: AnimatedContainer(
                duration: KdTokens.fast,
                padding: const EdgeInsets.symmetric(
                  horizontal: KdTokens.s12,
                  vertical: KdTokens.s12,
                ),
                decoration: BoxDecoration(
                  color: fill,
                  borderRadius: BorderRadius.circular(KdTokens.rControl),
                  border: Border.all(color: border, width: _focused ? 2 : 1),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: _RadioDot(selected: selected),
                    ),
                    const SizedBox(width: KdTokens.s12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: KdTokens.s8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                widget.title,
                                style: text.bodyLarge!.copyWith(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (widget.recommended)
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(99),
                                    border: Border.all(color: t.accent.withValues(alpha: 0.6)),
                                  ),
                                  child: Text(
                                    l.settingsAcceptRecommended,
                                    style: text.labelSmall!.copyWith(color: t.accent),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            widget.hint,
                            style: text.bodySmall!.copyWith(color: t.textSecondary),
                          ),
                        ],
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

class _RadioDot extends StatelessWidget {
  const _RadioDot({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return AnimatedContainer(
      duration: KdTokens.fast,
      width: 18,
      height: 18,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? t.accent : Colors.transparent,
        border: Border.all(color: selected ? t.accent : t.outlineStrong, width: 1.6),
      ),
      child: selected
          ? Center(
              child: Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(color: t.onAccent, shape: BoxShape.circle),
              ),
            )
          : null,
    );
  }
}
