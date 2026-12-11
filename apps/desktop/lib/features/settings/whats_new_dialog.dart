import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'release_notes.dart';
import 'release_notes_view.dart';

/// Welcomes the person to the version that was just installed and lists what it
/// brings. Completes when the dialog is closed, by its button, the Escape key or
/// a click outside it.
Future<void> showWhatsNew(BuildContext context, WhatsNew news) => showDialog<void>(
  context: context,
  builder: (context) => WhatsNewDialog(news: news),
);

/// The card that says "Updated to x.y.z" and shows the release notes of that
/// version. The mark pops in and the words follow it a moment later; with
/// animations turned off in the system everything is there at once.
class WhatsNewDialog extends StatefulWidget {
  const WhatsNewDialog({super.key, required this.news});

  final WhatsNew news;

  @override
  State<WhatsNewDialog> createState() => _WhatsNewDialogState();
}

class _WhatsNewDialogState extends State<WhatsNewDialog> with SingleTickerProviderStateMixin {
  late final AnimationController _intro = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 640),
  );
  late final ReleaseNotes _notes = ReleaseNotes.parse(widget.news.notes);

  // The mark pops in first, the words follow it.
  late final _markScale = CurvedAnimation(
    parent: _intro,
    curve: const Interval(0, 0.7, curve: Curves.easeOutBack),
  );
  late final _markFade = CurvedAnimation(parent: _intro, curve: const Interval(0, 0.3));
  late final _words = CurvedAnimation(
    parent: _intro,
    curve: const Interval(0.25, 1, curve: Curves.easeOutCubic),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _intro.value = 1;
    } else if (!_intro.isAnimating && _intro.value == 0) {
      _intro.forward();
    }
  }

  @override
  void dispose() {
    _markScale.dispose();
    _markFade.dispose();
    _words.dispose();
    _intro.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Dialog(
      insetPadding: const EdgeInsets.all(KdTokens.s24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        key: const ValueKey('whats-new-dialog'),
        constraints: const BoxConstraints(maxWidth: 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [t.accentSoft, t.accentSoft.withValues(alpha: 0)],
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  KdTokens.s24,
                  KdTokens.s24,
                  KdTokens.s24,
                  KdTokens.s16,
                ),
                child: Row(
                  children: [
                    ScaleTransition(
                      scale: Tween<double>(begin: 0.5, end: 1).animate(_markScale),
                      child: FadeTransition(
                        opacity: _markFade,
                        child: ExcludeSemantics(
                          child: Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              color: t.accent,
                              borderRadius: BorderRadius.circular(KdTokens.rCard),
                              boxShadow: [
                                BoxShadow(
                                  color: t.accent.withValues(alpha: 0.28),
                                  blurRadius: 16,
                                  offset: const Offset(0, 6),
                                ),
                              ],
                            ),
                            child: Icon(Icons.auto_awesome_rounded, size: 26, color: t.onAccent),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: KdTokens.s16),
                    Expanded(
                      child: FadeTransition(
                        opacity: _words,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(0, 0.15),
                            end: Offset.zero,
                          ).animate(_words),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Semantics(
                                namesRoute: true,
                                header: true,
                                child: Text(
                                  l.whatsNewTitle(widget.news.version),
                                  style: text.titleLarge!.copyWith(
                                    fontSize: 20,
                                    color: t.textPrimary,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                l.whatsNewSubtitle,
                                style: text.bodyMedium!.copyWith(color: t.textSecondary),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 340),
                child: FadeTransition(
                  opacity: _words,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(
                      KdTokens.s24,
                      KdTokens.s4,
                      KdTokens.s24,
                      KdTokens.s8,
                    ),
                    child: SelectionArea(child: ReleaseNotesView(notes: _notes)),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(KdTokens.s20),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  FilledButton(
                    key: const ValueKey('whats-new-dismiss'),
                    autofocus: true,
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(l.whatsNewDismiss),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
