import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'server_error_note.dart';

/// The reason the server keeps refusing this device while the app keeps trying, or null when
/// [status] is not a reconnect that has one. Only a refusal the person can do something about
/// (ask the administrator, or wait) is a reason; any other failed try is just "reconnecting".
String? serverRetryReason(ServerStatus status) =>
    status.kind == ServerStatusKind.connecting &&
        (status.retryReason == KdErrorCode.blocked || status.retryReason == KdErrorCode.rateLimited)
    ? status.retryReason
    : null;

/// Says why the app is still "reconnecting": the server turned this device or its network away
/// ([KdErrorCode.blocked]) or is limiting registrations ([KdErrorCode.rateLimited]). The words are
/// those of the registration error; the colour is the warning one because the app keeps trying.
class ServerRetryNote extends StatelessWidget {
  const ServerRetryNote({super.key, required this.reason});

  /// [KdErrorCode.blocked] or [KdErrorCode.rateLimited].
  final String reason;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final blocked = reason == KdErrorCode.blocked;
    return DecoratedBox(
      key: const ValueKey('server-retry-note'),
      decoration: BoxDecoration(
        color: t.warningSoft,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        border: Border.all(color: t.warning.withValues(alpha: 0.3)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12, vertical: KdTokens.s8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Icon(
                blocked ? Icons.block_rounded : Icons.hourglass_top_rounded,
                size: 16,
                color: t.warning,
              ),
            ),
            const SizedBox(width: KdTokens.s8),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    serverErrorExplanation(l, reason),
                    key: const ValueKey('server-retry-explanation'),
                    style: text.bodySmall!.copyWith(color: t.textPrimary),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
