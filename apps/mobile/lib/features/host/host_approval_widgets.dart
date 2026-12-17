import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../home/home_styles.dart';

/// The warning at the top of the approval page when the controller has never connected to this
/// phone before. Loud on purpose: it is what a scammer's victim should read before pressing Allow.
class HostScamWarning extends StatelessWidget {
  const HostScamWarning({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      child: DecoratedBox(
        key: const ValueKey('host-scam-warning'),
        decoration: BoxDecoration(
          color: t.dangerSoft,
          borderRadius: BorderRadius.circular(KdTokens.rCard),
          border: Border.all(color: t.danger.withValues(alpha: 0.6), width: 1.5),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.warning_amber_rounded, size: 26, color: t.danger),
                  const SizedBox(width: KdTokens.s8),
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        l.hostScamTitle,
                        style: text.titleMedium!.copyWith(
                          color: t.danger,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: KdTokens.s8),
              Text(
                l.hostScamBody,
                style: text.bodyMedium!.copyWith(color: t.textPrimary, height: 1.45),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A small caption above a value, as the approval page lists who is asking.
class HostApprovalField extends StatelessWidget {
  const HostApprovalField({super.key, required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        label.toUpperCase(),
        style: Theme.of(
          context,
        ).textTheme.labelSmall!.copyWith(color: context.kd.textTertiary, letterSpacing: 0.8),
      ),
      const SizedBox(height: 4),
      child,
    ],
  );
}

/// The fingerprint in two rows of groups, easy to compare by eye.
class HostApprovalFingerprint extends StatelessWidget {
  const HostApprovalFingerprint(this.fingerprint, {super.key});

  final String fingerprint;

  @override
  Widget build(BuildContext context) {
    final groups = fingerprint.split(RegExp(r'\s+')).where((g) => g.isNotEmpty).toList();
    final half = (groups.length / 2).ceil();
    final rows = [groups.take(half).join('  '), groups.skip(half).join('  ')];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final row in rows)
          if (row.isNotEmpty)
            SelectableText(
              row,
              style: monoStyle(context, size: 13, weight: FontWeight.w400, letterSpacing: 0.4),
            ),
      ],
    );
  }
}

/// What the controller may do, folded away until asked for: the page keeps the warning and the
/// security code on the screen, and the summary line still says what is being granted.
class HostPermissionsCard extends StatefulWidget {
  const HostPermissionsCard({
    super.key,
    required this.listed,
    required this.granted,
    required this.onChanged,
  });

  /// Every permission the controller asked for, plus viewing.
  final List<Permission> listed;
  final Set<Permission> granted;
  final void Function(Permission permission, bool granted) onChanged;

  @override
  State<HostPermissionsCard> createState() => _HostPermissionsCardState();
}

class _HostPermissionsCardState extends State<HostPermissionsCard> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final summary = [
      for (final p in widget.listed)
        if (widget.granted.contains(p)) permissionLabel(context, p),
    ].join(' · ');
    return Material(
      color: t.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(KdTokens.rCard),
        side: BorderSide(color: t.outline),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: _open,
            child: InkWell(
              key: const ValueKey('host-permissions-toggle'),
              onTap: () => setState(() => _open = !_open),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 64),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    KdTokens.s16,
                    KdTokens.s12,
                    KdTokens.s12,
                    KdTokens.s12,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l.hostApprovalPermissions,
                              style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
                            ),
                            // Open, the switches below say it better than the summary.
                            if (!_open) ...[
                              const SizedBox(height: 2),
                              Text(
                                summary,
                                key: const ValueKey('host-permissions-summary'),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: text.bodySmall!.copyWith(color: t.textSecondary),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: KdTokens.s8),
                      AnimatedRotation(
                        turns: _open ? 0.5 : 0,
                        duration: KdTokens.medium,
                        curve: KdTokens.curve,
                        child: Icon(Icons.expand_more_rounded, color: t.textTertiary),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          AnimatedSize(
            duration: KdTokens.medium,
            curve: KdTokens.curve,
            alignment: Alignment.topCenter,
            child: _open
                ? Column(
                    key: const ValueKey('host-permissions-list'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Divider(height: 1, color: t.outline),
                      for (final p in widget.listed)
                        _PermissionRow(
                          permission: p,
                          value: widget.granted.contains(p),
                          locked: p == Permission.view,
                          onChanged: (v) => widget.onChanged(p, v),
                        ),
                    ],
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }
}

class _PermissionRow extends StatelessWidget {
  const _PermissionRow({
    required this.permission,
    required this.value,
    required this.locked,
    required this.onChanged,
  });

  final Permission permission;
  final bool value;

  /// Cannot be switched off (viewing is part of every connection).
  final bool locked;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final label = permissionLabel(context, permission);
    return MergeSemantics(
      child: InkWell(
        key: ValueKey('host-permission-${permission.name}'),
        onTap: locked ? null : () => onChanged(!value),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              KdTokens.s16,
              KdTokens.s4,
              KdTokens.s12,
              KdTokens.s4,
            ),
            child: Row(
              children: [
                Icon(
                  permissionIcon(permission),
                  size: 20,
                  color: value ? t.accent : t.textTertiary,
                ),
                const SizedBox(width: KdTokens.s12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        style: text.bodyMedium!.copyWith(
                          fontWeight: FontWeight.w500,
                          color: value ? t.textPrimary : t.textSecondary,
                        ),
                      ),
                      if (locked)
                        Text(
                          l.hostPermissionLocked,
                          style: text.bodySmall!.copyWith(color: t.textTertiary),
                        ),
                    ],
                  ),
                ),
                Switch(value: value, onChanged: locked ? null : onChanged),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The short authentication string, big: the person compares it with the one the other side shows.
class HostSecurityCode extends StatelessWidget {
  const HostSecurityCode({super.key, required this.sas});

  final String sas;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return KdCard(
      color: t.accentSoft,
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l.hostSasLabel.toUpperCase(),
            textAlign: TextAlign.center,
            style: text.labelSmall!.copyWith(color: t.accent, letterSpacing: 0.8),
          ),
          const SizedBox(height: 4),
          Semantics(
            label: '${l.hostSasLabel}: $sas',
            excludeSemantics: true,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                sas,
                key: const ValueKey('host-sas'),
                softWrap: false,
                textAlign: TextAlign.center,
                style: monoStyle(
                  context,
                  size: 32,
                  weight: FontWeight.w700,
                  color: t.textPrimary,
                  letterSpacing: 7,
                ),
              ),
            ),
          ),
          const SizedBox(height: KdTokens.s8),
          Text(
            l.hostSasHint,
            textAlign: TextAlign.center,
            style: text.bodySmall!.copyWith(color: t.textSecondary),
          ),
        ],
      ),
    );
  }
}
