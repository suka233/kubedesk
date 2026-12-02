import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/format.dart';
import 'file_icons.dart';
import 'format_utils.dart';

/// Asks to confirm deleting [count] items. Resolves to true after "Delete".
Future<bool> confirmDelete(BuildContext context, int count) async {
  final l10n = context.l10n;
  final ok = await showKdSheet<bool>(
    context,
    title: l10n.filesDeleteTitle(count),
    builder: (sheet) => Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.filesDeleteBody,
            style: Theme.of(sheet).textTheme.bodyLarge!.copyWith(color: sheet.kd.textSecondary),
          ),
          const SizedBox(height: KdTokens.s20),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: sheet.kd.danger,
              foregroundColor: sheet.kd.isDark ? const Color(0xFF2A0A12) : Colors.white,
            ),
            onPressed: () => Navigator.of(sheet).pop(true),
            child: Text(l10n.filesDelete),
          ),
          const SizedBox(height: KdTokens.s8),
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
            onPressed: () => Navigator.of(sheet).pop(false),
            child: Text(l10n.actionCancel),
          ),
        ],
      ),
    ),
  );
  return ok ?? false;
}

/// Shows what is known about one entry: type, size, modified time, location.
Future<void> showFileDetails(
  BuildContext context, {
  required FileEntry entry,
  required String fullPath,
}) {
  final l10n = context.l10n;
  return showKdSheet<void>(
    context,
    title: entry.name,
    builder: (sheet) {
      final t = sheet.kd;
      final text = Theme.of(sheet).textTheme;
      Widget row(String label, String value, {Widget? trailing}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 96,
              child: Text(label, style: text.bodyMedium!.copyWith(color: t.textTertiary)),
            ),
            Expanded(
              child: Text(value, style: text.bodyLarge!.copyWith(color: t.textPrimary)),
            ),
            ?trailing,
          ],
        ),
      );
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 56,
                height: 56,
                margin: const EdgeInsets.only(bottom: KdTokens.s8),
                decoration: BoxDecoration(
                  color: t.accentSoft,
                  borderRadius: BorderRadius.circular(KdTokens.rCard),
                ),
                child: Icon(iconForEntry(entry), size: 28, color: t.accent),
              ),
            ),
            row(
              l10n.filesDetailsKind,
              entry.isDir ? l10n.filesDetailsKindFolder : l10n.filesDetailsKindFile,
            ),
            if (!entry.isDir) row(l10n.filesDetailsSize, formatBytes(entry.size)),
            row(l10n.filesDetailsModified, formatModified(entry.modified)),
            row(
              l10n.filesDetailsPath,
              fullPath,
              trailing: _CopyPathButton(path: fullPath),
            ),
          ],
        ),
      );
    },
  );
}

/// Copy button that shows a check mark for a moment (a toast would be hidden
/// behind the sheet).
class _CopyPathButton extends StatefulWidget {
  const _CopyPathButton({required this.path});

  final String path;

  @override
  State<_CopyPathButton> createState() => _CopyPathButtonState();
}

class _CopyPathButtonState extends State<_CopyPathButton> {
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.path));
    if (!mounted) return;
    setState(() => _copied = true);
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return KdIconButton(
      icon: _copied ? Icons.check_rounded : Icons.copy_rounded,
      tooltip: _copied ? l10n.actionCopied : l10n.filesDetailsCopyPath,
      tone: _copied ? KdTone.success : KdTone.neutral,
      size: kdMinTouchTarget,
      iconSize: 20,
      onPressed: () => unawaited(_copy()),
    );
  }
}
