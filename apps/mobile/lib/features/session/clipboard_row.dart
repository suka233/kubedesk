import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'session_assist.dart';
import 'session_clipboard.dart';

/// The clipboard row of the options sheet where the app reads and writes the phone's
/// clipboard: the switch shows what the session really does, and under it say how the
/// phone's clipboard gets to the other computer, what cannot be synced, and what failed.
class AppClipboardRow extends StatefulWidget {
  const AppClipboardRow({
    super.key,
    required this.clipboard,
    required this.allowed,
    this.onOpenFiles,
  });

  final SessionClipboard clipboard;

  /// False when the other side allows neither reading nor writing.
  final bool allowed;

  /// Opens file transfer, offered next to the note about what cannot be synced;
  /// null when files are not allowed either.
  final VoidCallback? onOpenFiles;

  @override
  State<AppClipboardRow> createState() => _AppClipboardRowState();
}

class _AppClipboardRowState extends State<AppClipboardRow> {
  /// A request to turn it on or off is on its way.
  bool _pending = false;

  /// What went wrong with the last attempt, until the next one.
  Object? _error;

  ClipboardSync get _sync => widget.clipboard.clipboard;

  Future<void> _toggle(bool on) async {
    if (_pending) return;
    setState(() {
      _pending = true;
      _error = null;
    });
    try {
      await widget.clipboard.setEnabled(on);
    } on Object catch (e) {
      if (mounted) _error = e;
    } finally {
      if (mounted) setState(() => _pending = false);
    }
  }

  String _summary(AppLocalizations l) {
    if (!widget.allowed) return l.sessionAssistNotAllowed;
    if (!_sync.enabled) return l.sessionClipOffSummary;
    final last = _sync.last;
    // What cannot be synced has its own note below; it is no "last item".
    if (last == null || !last.supported) return l.sessionClipOnSummary;
    final what = last.kind == ClipboardKind.image ? l.sessionClipImage : last.summary;
    return last.direction == ClipboardDirection.sent
        ? l.sessionClipboardSent(what)
        : l.sessionClipboardReceived(what);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: widget.clipboard,
      builder: (context, _) {
        final allowed = widget.allowed;
        final unsupported = _sync.last != null && !_sync.last!.supported;
        final error = _error;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Dimmed(
              dimmed: !allowed,
              child: KdNavRow(
                key: const ValueKey('session-clipboard-row'),
                icon: Icons.content_paste_rounded,
                title: l.sessionMoreClipboard,
                subtitle: _summary(l),
                trailing: SizedBox(
                  width: 52,
                  child: Center(
                    child: _pending
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(strokeWidth: 2.4),
                          )
                        : Switch(
                            value: _sync.enabled,
                            onChanged: allowed ? (v) => unawaited(_toggle(v)) : null,
                          ),
                  ),
                ),
                onTap: allowed && !_pending ? () => unawaited(_toggle(!_sync.enabled)) : null,
              ),
            ),
            if (allowed)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  KdTokens.s16,
                  0,
                  KdTokens.s16,
                  KdTokens.s12,
                ),
                child: Text(
                  SessionClipboard.readsOnReturn ? l.sessionClipHow : l.sessionClipHowManual,
                  key: const ValueKey('session-clipboard-how'),
                  style: text.bodySmall!.copyWith(color: t.textTertiary),
                ),
              ),
            if (unsupported)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  KdTokens.s12,
                  0,
                  KdTokens.s12,
                  KdTokens.s12,
                ),
                child: KdBanner(
                  key: const ValueKey('session-clipboard-unsupported'),
                  tone: KdTone.warning,
                  title: l.sessionClipUnsupportedTitle,
                  message: l.sessionClipUnsupportedBody,
                  actions: [
                    if (widget.onOpenFiles case final openFiles?)
                      OutlinedButton.icon(
                        key: const ValueKey('session-clipboard-open-files'),
                        onPressed: openFiles,
                        icon: const Icon(Icons.folder_open_rounded, size: 18),
                        label: Text(l.sessionMoreFiles),
                      ),
                  ],
                ),
              ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  KdTokens.s12,
                  0,
                  KdTokens.s12,
                  KdTokens.s12,
                ),
                child: KdBanner(
                  key: const ValueKey('session-clipboard-error'),
                  tone: KdTone.danger,
                  title: error is KdError && error.code == KdErrorCode.permissionDenied
                      ? l.sessionAssistNotAllowed
                      : l.sessionClipToggleFailed,
                ),
              ),
          ],
        );
      },
    );
  }
}
