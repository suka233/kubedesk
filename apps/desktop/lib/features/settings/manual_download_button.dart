import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// "Download new version": opens the package address in the browser. When no
/// browser starts, [onError] gets a line that says where to download it.
class ManualDownloadButton extends StatefulWidget {
  const ManualDownloadButton({
    super.key,
    required this.download,
    this.onError,
    this.compact = false,
  });

  final ManualUpdateDownload download;

  /// A text button, for the thin notice bar, instead of the filled one.
  final bool compact;

  /// Called with the text to show when the browser could not be started.
  final ValueChanged<String>? onError;

  @override
  State<ManualDownloadButton> createState() => _ManualDownloadButtonState();
}

class _ManualDownloadButtonState extends State<ManualDownloadButton> {
  bool _opening = false;

  Future<void> _open() async {
    if (_opening) return;
    final l = context.l10n;
    final url = widget.download.updateDownloadUrl;
    setState(() => _opening = true);
    try {
      await widget.download.openUpdateDownload();
    } on Object {
      if (mounted) {
        final message = l.updateDownloadOpenFailed(url);
        final report = widget.onError;
        if (report != null) {
          report(message);
        } else {
          showKdToast(context, message, tone: KdTone.danger);
        }
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final onPressed = _opening ? null : () => unawaited(_open());
    const icon = Icon(Icons.open_in_new_rounded, size: 18);
    final label = Text(context.l10n.updateDownloadNew);
    return Tooltip(
      message: widget.download.updateDownloadUrl,
      child: widget.compact
          ? TextButton.icon(onPressed: onPressed, icon: icon, label: label)
          : FilledButton.icon(onPressed: onPressed, icon: icon, label: label),
    );
  }
}
