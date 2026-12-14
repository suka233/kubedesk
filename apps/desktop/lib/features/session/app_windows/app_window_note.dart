import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../../l10n/l10n.dart';

/// How long the note of an error stays.
const Duration kAppWindowNoteTime = Duration(seconds: 5);

/// How long a request for one more window has to take before the window says it is
/// under way: an answer that comes at once is not worth a note that flashes.
const Duration kAppWindowNoteDelay = Duration(milliseconds: 400);

/// What the window of a remote app says about asking the other computer for one more
/// window of the app: that it is under way ([busy]), or why it did not work.
@immutable
class AppWindowNoteContent {
  const AppWindowNoteContent.busy() : text = null, busy = true;
  const AppWindowNoteContent.failed(String this.text) : busy = false;

  /// The sentence of a failure; null while it is under way.
  final String? text;
  final bool busy;
}

/// A small pill at the bottom of the window with [content]. It takes no pointer events.
class AppWindowNote extends StatelessWidget {
  const AppWindowNote({super.key, required this.content});

  final AppWindowNoteContent content;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = content.text ?? context.l10n.appWindowOpeningMore;
    return IgnorePointer(
      child: Semantics(
        liveRegion: true,
        label: text,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: t.surfaceRaised.withValues(alpha: 0.96),
              borderRadius: BorderRadius.circular(KdTokens.rCard),
              border: Border.all(color: content.busy ? t.outline : t.danger.withValues(alpha: 0.5)),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: t.isDark ? 0.45 : 0.12),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (content.busy)
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        key: const ValueKey('app-window-note-spinner'),
                        strokeWidth: 2,
                        value: MediaQuery.disableAnimationsOf(context) ? 0.72 : null,
                        color: t.accent,
                      ),
                    )
                  else
                    Icon(Icons.error_outline_rounded, size: 15, color: t.danger),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      text,
                      key: const ValueKey('app-window-note-text'),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(
                        context,
                      ).textTheme.labelMedium!.copyWith(color: t.textSecondary),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
