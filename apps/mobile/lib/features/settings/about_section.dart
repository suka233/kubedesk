import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../brand.dart';
import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import 'settings_widgets.dart';

/// "About" group: product, version, this device's identity and licences.
class AboutGroup extends StatelessWidget {
  const AboutGroup({super.key, required this.device, this.onRename, this.nameLocked = false});

  final LocalDevice device;

  /// Makes the device name tappable; null leaves it read-only.
  final VoidCallback? onRename;

  /// The settings lock is closed: the pencil becomes a lock.
  final bool nameLocked;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return KdListGroup(
      children: [
        Padding(
          padding: const EdgeInsets.all(KdTokens.s16),
          child: Text(
            l.settingsAboutDescription,
            style: text.bodyMedium!.copyWith(color: t.textSecondary),
          ),
        ),
        _InfoRow(label: l.settingsAboutProduct, value: Brand.productName),
        _InfoRow(label: l.settingsAboutVersion, value: Brand.version),
        _InfoRow(
          key: const ValueKey('settings-device-name'),
          label: l.settingsAboutDeviceName,
          value: device.name,
          onEdit: onRename,
          locked: nameLocked,
          editTooltip: l.settingsDeviceNameEdit,
        ),
        _InfoRow(
          label: l.settingsAboutDeviceId,
          value: device.id ?? l.settingsAboutNotRegistered,
          muted: device.id == null,
          copy: device.id,
        ),
        _InfoRow(label: l.settingsAboutPlatform, value: platformLabel(context, device.platform)),
        _FingerprintRow(fingerprint: device.fingerprint),
        KdNavRow(
          icon: Icons.description_outlined,
          title: l.settingsAboutLicenses,
          onTap: () => showLicensePage(
            context: context,
            applicationName: Brand.productName,
            applicationVersion: Brand.version,
          ),
        ),
      ],
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    super.key,
    required this.label,
    required this.value,
    this.muted = false,
    this.copy,
    this.onEdit,
    this.editTooltip,
    this.locked = false,
  });

  final String label;
  final String value;
  final bool muted;

  /// Makes the whole row a button with a pencil at its end.
  final VoidCallback? onEdit;
  final String? editTooltip;
  final bool locked;

  /// Text copied by the trailing button; no button when null.
  final String? copy;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          KdTokens.s16,
          KdTokens.s8,
          copy == null && onEdit == null ? KdTokens.s16 : 4,
          KdTokens.s8,
        ),
        child: Row(
          children: [
            Text(label, style: text.bodyMedium!.copyWith(color: t.textTertiary)),
            const SizedBox(width: KdTokens.s16),
            Expanded(
              child: Text(
                value,
                textAlign: TextAlign.end,
                style: text.bodyLarge!.copyWith(color: muted ? t.textTertiary : t.textPrimary),
              ),
            ),
            if (copy != null)
              TouchCopyButton(
                text: () => copy!,
                tooltip: l.actionCopy,
                copiedTooltip: l.actionCopied,
              ),
            if (onEdit != null)
              Padding(
                padding: const EdgeInsets.all(KdTokens.s12),
                child: Icon(
                  locked ? Icons.lock_outline_rounded : Icons.edit_outlined,
                  size: 20,
                  color: locked ? t.warning : t.textSecondary,
                ),
              ),
          ],
        ),
      ),
    );
    if (onEdit == null) return row;
    return Semantics(
      button: true,
      label: '$label, $value, $editTooltip',
      excludeSemantics: true,
      child: InkWell(onTap: onEdit, child: row),
    );
  }
}

class _FingerprintRow extends StatelessWidget {
  const _FingerprintRow({required this.fingerprint});

  final String fingerprint;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final groups = fingerprint.split(RegExp(r'\s+')).where((g) => g.isNotEmpty).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s12, 4, KdTokens.s12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l.settingsAboutFingerprint,
                  style: text.bodyMedium!.copyWith(color: t.textTertiary),
                ),
                const SizedBox(height: KdTokens.s8),
                Semantics(
                  label: fingerprint,
                  excludeSemantics: true,
                  child: Wrap(
                    spacing: KdTokens.s12,
                    runSpacing: 2,
                    children: [for (final g in groups) Text(g, style: codeTextStyle(context))],
                  ),
                ),
                const SizedBox(height: KdTokens.s8),
                Text(
                  l.settingsAboutFingerprintHint,
                  style: text.bodySmall!.copyWith(color: t.textTertiary),
                ),
              ],
            ),
          ),
          TouchCopyButton(
            text: () => fingerprint,
            tooltip: l.actionCopy,
            copiedTooltip: l.actionCopied,
          ),
        ],
      ),
    );
  }
}
