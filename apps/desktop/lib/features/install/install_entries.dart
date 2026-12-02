import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../settings/settings_widgets.dart';
import 'install_dialog.dart';
import 'uninstall_dialog.dart';
import 'windows_install.dart';

/// A quiet note on the home device card while the app runs without being
/// installed: what that costs, and the way to install. Renders nothing
/// anywhere else.
class PortableInstallNote extends StatelessWidget {
  const PortableInstallNote({super.key});

  @override
  Widget build(BuildContext context) => WindowsInstallBuilder(
    builder: (context, install) {
      if (install == null || install.state != WindowsInstallState.portable) {
        return const SizedBox.shrink();
      }
      final l = context.l10n;
      final t = context.kd;
      return Padding(
        padding: const EdgeInsets.only(top: KdTokens.s8),
        child: Column(
          key: const ValueKey('home-portable-note'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(Icons.info_outline_rounded, size: 14, color: t.textTertiary),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    l.installPortableNote,
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall!.copyWith(color: t.textTertiary, fontSize: 12),
                  ),
                ),
              ],
            ),
            Padding(
              // The link's text lines up with the note's text (icon and gap are 20 wide).
              padding: const EdgeInsets.only(left: 12, top: 2),
              child: TextButton(
                key: const ValueKey('home-install'),
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => unawaited(showInstallDialog(context)),
                child: Text(l.installAction),
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// "Uninstall KubeDesk" in the settings. A tile of its own, so that it can sit
/// in a section only while the app is installed.
class UninstallTile extends StatelessWidget {
  const UninstallTile({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return SettingTile(
      title: l.uninstallTileTitle,
      hint: l.uninstallTileHint,
      child: OutlinedButton(
        key: const ValueKey('settings-uninstall'),
        style: OutlinedButton.styleFrom(
          foregroundColor: t.danger,
          side: BorderSide(color: t.danger.withValues(alpha: 0.5)),
        ),
        onPressed: () => unawaited(showUninstallDialog(context)),
        child: Text(l.uninstallTileButton),
      ),
    );
  }
}
