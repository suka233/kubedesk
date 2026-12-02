import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/server_retry_note.dart';

/// Address and status of the configured server, with the button that opens the
/// change dialog.
class ServerTile extends StatelessWidget {
  const ServerTile({
    super.key,
    required this.address,
    required this.status,
    required this.onChange,
  });

  final String address;
  final ServerStatus status;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final configured = address.isNotEmpty;
    final pill = configured ? _statusPill(l) : null;
    final retryReason = configured ? serverRetryReason(status) : null;
    // Waiting between automatic tries, or given up: offer to go now.
    final canReconnect =
        configured &&
        status.kind != ServerStatusKind.online &&
        !(status.kind == ServerStatusKind.connecting && status.retryAt == null);
    final button = configured
        ? OutlinedButton(onPressed: onChange, child: Text(l.settingsServerChange))
        : FilledButton(onPressed: onChange, child: Text(l.settingsServerSetUp));
    final info = Row(
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: t.accentSoft,
            borderRadius: BorderRadius.circular(KdTokens.rControl),
          ),
          child: Icon(Icons.dns_outlined, size: 19, color: t.accent),
        ),
        const SizedBox(width: KdTokens.s12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l.settingsServerAddress,
                style: text.bodySmall!.copyWith(color: t.textTertiary),
              ),
              SelectableText(
                configured ? address : l.settingsServerNotConfigured,
                maxLines: 1,
                style: text.bodyLarge!.copyWith(
                  fontWeight: FontWeight.w600,
                  fontSize: 14.5,
                  color: configured ? t.textPrimary : t.textSecondary,
                ),
              ),
              if (canReconnect)
                TextButton(
                  key: const ValueKey('settings-server-reconnect'),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 28),
                    padding: const EdgeInsets.only(right: 10),
                    alignment: Alignment.centerLeft,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () => unawaited(KubeDeskClient.instance.reconnectServer()),
                  child: Text(l.settingsServerReconnect),
                ),
            ],
          ),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: KdTokens.s16),
      child: LayoutBuilder(
        builder: (context, c) {
          final actions = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ?pill,
              if (pill != null) const SizedBox(width: KdTokens.s12),
              button,
            ],
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (c.maxWidth >= 540)
                Row(
                  children: [
                    Expanded(child: info),
                    const SizedBox(width: KdTokens.s16),
                    actions,
                  ],
                )
              else ...[
                info,
                const SizedBox(height: KdTokens.s12),
                Align(alignment: Alignment.centerLeft, child: actions),
              ],
              if (retryReason != null) ...[
                const SizedBox(height: KdTokens.s12),
                ServerRetryNote(reason: retryReason),
              ],
              const SizedBox(height: KdTokens.s12),
              Text(
                l.settingsServerNote,
                style: text.bodySmall!.copyWith(color: t.textTertiary),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _statusPill(AppLocalizations l) => switch (status.kind) {
    ServerStatusKind.online => KdStatusPill(label: l.settingsServerOnline, tone: KdTone.success),
    ServerStatusKind.connecting => KdStatusPill(
      label: l.settingsServerConnecting,
      tone: KdTone.warning,
      pulse: true,
    ),
    ServerStatusKind.offline => KdStatusPill(label: l.settingsServerOffline),
    ServerStatusKind.error => KdStatusPill(label: l.settingsServerError, tone: KdTone.danger),
  };
}
