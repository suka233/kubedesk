import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../brand.dart';
import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../home/home_styles.dart';
import '../onboarding/fingerprint_block.dart';

class AboutTile extends StatelessWidget {
  const AboutTile({super.key, required this.device});

  final LocalDevice device;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    Widget row(String label, Widget value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          SizedBox(
            width: 120,
            child: Text(label, style: text.bodyMedium!.copyWith(color: t.textTertiary)),
          ),
          Expanded(child: value),
        ],
      ),
    );
    Widget plain(String v) => SelectableText(v, style: text.bodyMedium);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l.settingsAboutDescription,
            style: text.bodyMedium!.copyWith(color: t.textSecondary),
          ),
          const SizedBox(height: KdTokens.s12),
          row(l.settingsAboutProduct, plain(Brand.productName)),
          row(l.settingsAboutVersion, plain(Brand.version)),
          row(l.settingsAboutDeviceName, plain(device.name)),
          row(
            l.settingsAboutDeviceId,
            device.id == null
                ? Text(
                    l.settingsAboutNotRegistered,
                    style: text.bodyMedium!.copyWith(color: t.textTertiary),
                  )
                : Row(
                    children: [
                      Flexible(child: plain(device.id!)),
                      KdCopyButton(
                        text: () => device.id!,
                        tooltip: l.actionCopy,
                        copiedTooltip: l.actionCopied,
                      ),
                    ],
                  ),
          ),
          row(l.settingsAboutPlatform, plain(platformLabel(context, device.platform))),
          const SizedBox(height: KdTokens.s8),
          Text(l.settingsAboutFingerprint, style: text.bodyMedium!.copyWith(color: t.textTertiary)),
          const SizedBox(height: KdTokens.s8),
          FingerprintBlock(
            fingerprint: device.fingerprint,
            trailing: KdCopyButton(
              text: () => device.fingerprint,
              tooltip: l.actionCopy,
              copiedTooltip: l.actionCopied,
            ),
          ),
          const SizedBox(height: KdTokens.s8),
          Text(
            l.settingsAboutFingerprintHint,
            style: text.bodySmall!.copyWith(color: t.textTertiary),
          ),
          if (KubeDeskClient.instance.hostPanel case final panel?)
            StreamBuilder<HostBackend>(
              initialData: panel.hostBackend,
              stream: panel.hostBackendChanges,
              builder: (context, _) {
                final app = panel.applicationDevice;
                return app == null ? const SizedBox.shrink() : AppIdentityDiagnostics(device: app);
              },
            ),
        ],
      ),
    );
  }
}

/// Read-only identity of the app itself, shown while a background service
/// hosts this computer under its own identity. Only for troubleshooting.
class AppIdentityDiagnostics extends StatelessWidget {
  const AppIdentityDiagnostics({super.key, required this.device});

  final LocalDevice device;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    Widget row(String label, Widget value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          SizedBox(
            width: 120,
            child: Text(label, style: text.bodySmall!.copyWith(color: t.textTertiary)),
          ),
          Expanded(child: value),
        ],
      ),
    );
    return Container(
      key: const ValueKey('settings-app-identity'),
      margin: const EdgeInsets.only(top: KdTokens.s20),
      padding: const EdgeInsets.all(KdTokens.s16),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        border: Border.all(color: t.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.build_circle_outlined, size: 16, color: t.textTertiary),
              const SizedBox(width: KdTokens.s8),
              Expanded(
                child: Text(
                  l.settingsDiagTitle,
                  style: text.labelLarge!.copyWith(color: t.textSecondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: KdTokens.s8),
          Text(l.settingsDiagHint, style: text.bodySmall!.copyWith(color: t.textTertiary)),
          const SizedBox(height: KdTokens.s8),
          row(l.settingsAboutDeviceName, SelectableText(device.name, style: text.bodySmall)),
          row(
            l.settingsAboutDeviceId,
            SelectableText(
              device.id ?? l.settingsAboutNotRegistered,
              style: monoStyle(context, size: 12, weight: FontWeight.w400),
            ),
          ),
          row(
            l.settingsAboutFingerprint,
            SelectableText(
              device.fingerprint,
              style: monoStyle(context, size: 11.5, weight: FontWeight.w400),
            ),
          ),
        ],
      ),
    );
  }
}
