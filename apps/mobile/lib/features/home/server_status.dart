import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import 'list_refresh.dart';
import 'server_error_detail.dart';
import 'server_retry_note.dart';

/// Pill with the state of the connection to the server. Tapping it opens the
/// server settings. While the app reconnects it says so with a small spinner,
/// and "Retry now" (once the next try is only scheduled); when it gave up, a
/// "Retry" button sits beside "Server settings".
class ServerStatusRow extends StatelessWidget {
  const ServerStatusRow({super.key, required this.onOpenSettings});

  final VoidCallback onOpenSettings;

  static String label(AppLocalizations l, bool hasServer, ServerStatus status) {
    if (!hasServer) return l.homeServerNotSet;
    return switch (status.kind) {
      ServerStatusKind.online => l.homeServerOnline,
      ServerStatusKind.connecting => l.homeServerConnecting,
      ServerStatusKind.offline => l.homeServerOffline,
      ServerStatusKind.error => l.homeServerError,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final client = KubeDeskClient.instance;
    return ListenableBuilder(
      listenable: SettingsController.instance,
      builder: (context, _) => StreamBuilder<ServerStatus>(
        initialData: client.currentServerStatus,
        stream: client.serverStatus,
        builder: (context, snapshot) {
          final status = snapshot.data ?? const ServerStatus.offline();
          final hasServer = SettingsController.instance.value.serverAddress.isNotEmpty;
          final text = label(l, hasServer, status);
          final reconnecting = hasServer && status.kind == ServerStatusKind.connecting;
          final failed = hasServer && status.kind == ServerStatusKind.error;
          final tone = !hasServer
              ? KdTone.neutral
              : switch (status.kind) {
                  ServerStatusKind.online => KdTone.success,
                  ServerStatusKind.connecting => KdTone.warning,
                  ServerStatusKind.offline => KdTone.neutral,
                  ServerStatusKind.error => KdTone.danger,
                };
          final settingsOnly =
              !hasServer ||
              status.kind == ServerStatusKind.offline ||
              status.kind == ServerStatusKind.error;
          final wrap = Wrap(
            key: const ValueKey('server-status-line'),
            spacing: KdTokens.s4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Semantics(
                button: true,
                label: l.homeServerStatusSemantics(text),
                excludeSemantics: true,
                onTap: onOpenSettings,
                child: InkWell(
                  key: const ValueKey('server-status'),
                  onTap: onOpenSettings,
                  borderRadius: BorderRadius.circular(KdTokens.rControl),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: kdMinTouchTarget),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      widthFactor: 1,
                      child: reconnecting
                          ? ReconnectingPill(label: text)
                          : KdStatusPill(label: text, tone: tone),
                    ),
                  ),
                ),
              ),
              if (reconnecting && status.retryAt != null)
                _QuietButton(
                  key: const ValueKey('server-retry-now'),
                  label: l.homeServerRetryNow,
                  muted: true,
                  onPressed: () => unawaited(requestServerReconnect()),
                ),
              if (failed)
                _QuietButton(
                  key: const ValueKey('server-retry'),
                  label: l.actionRetry,
                  onPressed: () => unawaited(requestServerReconnect()),
                ),
              if (settingsOnly)
                _QuietButton(
                  key: const ValueKey('server-settings'),
                  label: l.homeServerSettings,
                  onPressed: onOpenSettings,
                ),
            ],
          );
          if (!hasServer) return wrap;
          // Still trying, but the server keeps turning this device away: say so, not just
          // "connecting".
          final reason = serverRetryReason(status);
          if (status.kind != ServerStatusKind.error && reason == null) return wrap;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(alignment: Alignment.centerLeft, child: wrap),
              const SizedBox(height: KdTokens.s4),
              if (reason != null)
                ServerRetryNote(reason: reason)
              else
                ServerErrorDetail(status: status),
            ],
          );
        },
      ),
    );
  }
}

/// The pill of the "reconnecting" state: the shape of [KdStatusPill], with a small spinner where
/// the dot would be, so that the line keeps its height when the state changes.
class ReconnectingPill extends StatelessWidget {
  const ReconnectingPill({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final fg = KdTone.warning.foreground(t);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: KdTone.warning.background(t),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(
            key: const ValueKey('server-reconnecting-spinner'),
            dimension: 12,
            child: CircularProgressIndicator(strokeWidth: 1.5, color: fg),
          ),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium!.copyWith(color: fg),
            ),
          ),
        ],
      ),
    );
  }
}

/// A text button that stays out of the way: no taller than the pill beside it, and, when
/// [muted], in the grey of secondary text.
class _QuietButton extends StatelessWidget {
  const _QuietButton({super.key, required this.label, required this.onPressed, this.muted = false});

  final String label;
  final VoidCallback onPressed;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return TextButton(
      style: TextButton.styleFrom(
        minimumSize: const Size(kdMinTouchTarget, kdMinTouchTarget),
        // The button is as tall as the pill beside it, so the line keeps its height.
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8),
        foregroundColor: muted ? t.textTertiary : null,
        textStyle: muted ? Theme.of(context).textTheme.labelMedium : null,
      ),
      onPressed: onPressed,
      child: Text(label),
    );
  }
}
