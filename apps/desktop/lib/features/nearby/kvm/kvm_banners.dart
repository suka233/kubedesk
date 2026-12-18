import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../../l10n/l10n.dart';
import 'kvm_settings_opener.dart';
import 'kvm_texts.dart';

/// Tells which permission of macOS keyboard and mouse sharing is still missing and leads to the
/// page of the system settings where it is given.
class KvmPermissionBanner extends StatelessWidget {
  const KvmPermissionBanner({super.key, required this.permission});

  final KvmPermission permission;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final (title, body) = switch (permission) {
      KvmPermission.needAccessibility => (l.kvmPermAccessTitle, l.kvmPermAccessBody),
      KvmPermission.needInputMonitoring => (l.kvmPermInputTitle, l.kvmPermInputBody),
      KvmPermission.needBoth => (l.kvmPermBothTitle, l.kvmPermBothBody),
      _ => ('', ''),
    };
    if (title.isEmpty) return const SizedBox.shrink();
    final needAccess =
        permission == KvmPermission.needAccessibility || permission == KvmPermission.needBoth;
    final needInput =
        permission == KvmPermission.needInputMonitoring || permission == KvmPermission.needBoth;
    Future<void> open(KvmSettingsPage page) async {
      final ok = await openKvmSettings(page);
      if (!ok && context.mounted) showKdToast(context, l.kvmPermOpenFailed, tone: KdTone.warning);
    }

    return KdBanner(
      key: const ValueKey('kvm-permission'),
      tone: KdTone.warning,
      icon: Icons.lock_outline_rounded,
      title: title,
      message: '$body\n${l.kvmPermRestartHint}',
      actions: [
        if (needAccess)
          FilledButton(
            key: const ValueKey('kvm-open-accessibility'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, KdTokens.compactControlHeight),
            ),
            onPressed: () => unawaited(open(KvmSettingsPage.accessibility)),
            child: Text(l.kvmPermOpenAccess),
          ),
        if (needInput)
          FilledButton(
            key: const ValueKey('kvm-open-input-monitoring'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, KdTokens.compactControlHeight),
            ),
            onPressed: () => unawaited(open(KvmSettingsPage.inputMonitoring)),
            child: Text(l.kvmPermOpenInput),
          ),
      ],
    );
  }
}

/// Says that the keyboard cannot be handed over while the system keeps input
/// from KubeDesk: a password field on macOS, an administrator window on Windows.
class KvmSecureInputBanner extends StatelessWidget {
  const KvmSecureInputBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    return KdBanner(
      key: const ValueKey('kvm-secure-input'),
      tone: KdTone.warning,
      icon: windows ? Icons.admin_panel_settings_rounded : Icons.password_rounded,
      title: windows ? l.kvmElevatedTitle : l.kvmSecureTitle,
      message: windows ? l.kvmElevatedBody : l.kvmSecureBody,
    );
  }
}

/// Says why the last action did not work, where it was done.
class KvmErrorNote extends StatelessWidget {
  const KvmErrorNote({super.key, required this.error, required this.onDismiss});

  final Object error;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final info = describeKvmError(l, error);
    return KdBanner(
      key: const ValueKey('kvm-error'),
      tone: info.tone,
      icon: info.icon,
      title: info.title,
      message: info.body,
      actions: [TextButton(onPressed: onDismiss, child: Text(l.kvmErrorDismiss))],
    );
  }
}
