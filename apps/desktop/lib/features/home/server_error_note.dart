import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'home_styles.dart';

/// The sentence that tells the user why the app stopped trying to reach the server, for the
/// error code of the status. Every code that ends the automatic retries has its own words; any
/// other code gets the general sentence.
String serverErrorExplanation(AppLocalizations l, String? errorCode) => switch (errorCode) {
  KdErrorCode.serverKeyMismatch => l.serverErrorKeyMismatch,
  KdErrorCode.serverProtocolIncompatible => l.serverErrorProtocol,
  KdErrorCode.rejected => l.serverErrorRejected,
  KdErrorCode.invalidArgument => l.serverErrorInvalidArgument,
  KdErrorCode.invalidDeviceKey => l.serverErrorInvalidKey,
  KdErrorCode.idTaken => l.serverErrorIdTaken,
  KdErrorCode.blocked => l.serverErrorBlocked,
  KdErrorCode.rateLimited => l.serverErrorRateLimited,
  _ => l.serverErrorGeneric,
};

/// Why the connection to the server failed, in the user's language: the explanation of the
/// error code, with the core's own message (usually English, written for logs) kept behind
/// "Show details", where it can be selected, and under the copy button.
class ServerErrorNote extends StatefulWidget {
  const ServerErrorNote({super.key, required this.status});

  /// A status of kind [ServerStatusKind.error].
  final ServerStatus status;

  @override
  State<ServerErrorNote> createState() => _ServerErrorNoteState();
}

class _ServerErrorNoteState extends State<ServerErrorNote> {
  bool _open = false;

  String get _message => (widget.status.message ?? '').trim();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final message = _message;
    final hasDetails = message.isNotEmpty;
    return DecoratedBox(
      key: const ValueKey('server-error-note'),
      decoration: BoxDecoration(
        color: t.dangerSoft,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        border: Border.all(color: t.danger.withValues(alpha: 0.28)),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          KdTokens.s12,
          KdTokens.s8,
          hasDetails ? KdTokens.s4 : KdTokens.s12,
          hasDetails ? KdTokens.s4 : KdTokens.s8,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Icon(Icons.error_outline_rounded, size: 16, color: t.danger),
            ),
            const SizedBox(width: KdTokens.s8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      serverErrorExplanation(l, widget.status.errorCode),
                      key: const ValueKey('server-error-explanation'),
                      style: text.bodySmall!.copyWith(color: t.textPrimary),
                    ),
                  ),
                  if (hasDetails) ...[
                    TextButton.icon(
                      key: const ValueKey('server-error-toggle'),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 28),
                        padding: const EdgeInsets.only(right: 8),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => setState(() => _open = !_open),
                      icon: Icon(
                        _open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                        size: 18,
                      ),
                      label: Text(_open ? l.serverErrorHide : l.serverErrorShow),
                    ),
                    Reveal(
                      show: _open,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: KdTokens.s8),
                        child: SelectableText(
                          message,
                          key: const ValueKey('server-error-full'),
                          style: monoStyle(
                            context,
                            size: 12,
                            weight: FontWeight.w400,
                            color: t.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (hasDetails)
              KdCopyButton(
                key: const ValueKey('server-error-copy'),
                text: () => message,
                tooltip: l.actionCopy,
                copiedTooltip: l.actionCopied,
              ),
          ],
        ),
      ),
    );
  }
}
