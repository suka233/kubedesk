import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'release_notes.dart';
import 'release_notes_view.dart';

/// How many entries of the notes the settings row shows before "View all".
const int kUpdateNotesPreviewItems = 3;

/// The first few lines of the release notes of the update that is ready, in a
/// quiet panel under the row of the update. When there is more to read, the
/// panel ends with "View all", which calls [onViewAll].
class UpdateNotesPreview extends StatelessWidget {
  const UpdateNotesPreview({super.key, required this.notes, required this.onViewAll});

  final ReleaseNotes notes;
  final VoidCallback onViewAll;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final shown = notes.preview(kUpdateNotesPreviewItems);
    final more = notes.itemCount > shown.itemCount;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 560),
      child: DecoratedBox(
        key: const ValueKey('settings-update-notes-preview'),
        decoration: BoxDecoration(
          color: t.surfaceSunken,
          borderRadius: BorderRadius.circular(KdTokens.rControl),
          border: Border.all(color: t.outline),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(KdTokens.s12, KdTokens.s8, KdTokens.s12, KdTokens.s8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  l.updateNotesPreviewLabel,
                  style: Theme.of(
                    context,
                  ).textTheme.labelMedium!.copyWith(color: t.textTertiary),
                ),
              ),
              const SizedBox(height: KdTokens.s8),
              ReleaseNotesView(notes: shown, dense: true),
              if (more)
                Padding(
                  padding: const EdgeInsets.only(top: KdTokens.s4),
                  child: TextButton(
                    key: const ValueKey('settings-update-notes'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 28),
                      padding: EdgeInsets.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: onViewAll,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(l.updateNotesAll),
                        const SizedBox(width: 2),
                        const Icon(Icons.chevron_right_rounded, size: 16),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
