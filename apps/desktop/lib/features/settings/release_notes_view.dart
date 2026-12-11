import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/open_link.dart';
import 'release_notes.dart';

/// Shows release notes: headings, list items, bold text and links. A link opens
/// in the system browser; when no browser can be started the address is
/// said in a toast so that it can still be reached.
///
/// With [dense] the text is quieter and the gaps are smaller, for a preview
/// inside a row of the settings.
class ReleaseNotesView extends StatefulWidget {
  const ReleaseNotesView({super.key, required this.notes, this.dense = false});

  final ReleaseNotes notes;
  final bool dense;

  @override
  State<ReleaseNotesView> createState() => _ReleaseNotesViewState();
}

class _ReleaseNotesViewState extends State<ReleaseNotesView> {
  /// One recognizer per address, made when it is first drawn and kept for as long as the view
  /// lives: a recognizer is not to be made in `build`.
  final _recognizers = <Uri, TapGestureRecognizer>{};

  @override
  void dispose() {
    for (final recognizer in _recognizers.values) {
      recognizer.dispose();
    }
    super.dispose();
  }

  Future<void> _open(Uri uri) async {
    final failed = context.l10n.releaseNotesLinkFailed(uri.toString());
    if (await openLink(uri) || !mounted) return;
    showKdToast(context, failed);
  }

  TapGestureRecognizer _recognizerFor(Uri uri) => _recognizers.putIfAbsent(
    uri,
    () => TapGestureRecognizer()..onTap = () => unawaited(_open(uri)),
  );

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final dense = widget.dense;
    final body = text.bodyMedium!.copyWith(color: dense ? t.textSecondary : t.textPrimary);
    final gap = dense ? KdTokens.s4 : KdTokens.s8;
    final children = <Widget>[];
    for (final (index, block) in widget.notes.blocks.indexed) {
      final top = index == 0
          ? 0.0
          : block.kind == NotesBlockKind.heading
          ? (dense ? KdTokens.s8 : KdTokens.s16)
          : gap;
      children.add(
        Padding(
          padding: EdgeInsets.only(top: top),
          child: switch (block.kind) {
            NotesBlockKind.heading => _heading(context, block, t, text),
            NotesBlockKind.paragraph => Text.rich(_rich(block.spans, body, t)),
            NotesBlockKind.bullet || NotesBlockKind.numbered => _item(context, block, body, t),
          },
        ),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: children);
  }

  Widget _heading(BuildContext context, NotesBlock block, KdTokens t, TextTheme text) {
    // The size tells the heading from the text even where the weight does not show.
    final size = switch ((block.level, widget.dense)) {
      (1, false) => 17.0,
      (2, false) => 15.0,
      (_, false) => 13.5,
      (1, true) => 14.5,
      (2, true) => 13.5,
      (_, true) => 12.5,
    };
    final style = text.titleSmall!.copyWith(fontSize: size);
    return Semantics(
      header: true,
      child: Text.rich(
        _rich(
          block.spans,
          style.copyWith(color: block.level >= 3 ? t.textSecondary : t.textPrimary),
          t,
        ),
      ),
    );
  }

  Widget _item(BuildContext context, NotesBlock block, TextStyle body, KdTokens t) {
    final numbered = block.kind == NotesBlockKind.numbered;
    final marker = numbered
        ? Text(
            '${block.number}.',
            textAlign: TextAlign.end,
            style: body.copyWith(
              color: t.textTertiary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          )
        : ExcludeSemantics(
            // A dot that sits on the middle of the first line.
            child: Padding(
              padding: EdgeInsets.only(top: (body.fontSize! * body.height! - 5) / 2),
              child: Align(
                alignment: Alignment.topCenter,
                child: Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    color: block.level == 0 ? t.accent : t.textTertiary,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
          );
    return Padding(
      padding: EdgeInsets.only(left: block.level * KdTokens.s16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: numbered ? 20 : 12, child: marker),
          SizedBox(width: numbered ? KdTokens.s4 : KdTokens.s8),
          Expanded(child: Text.rich(_rich(block.spans, body, t))),
        ],
      ),
    );
  }

  TextSpan _rich(List<NotesSpan> spans, TextStyle base, KdTokens t) => TextSpan(
    style: base,
    children: [for (final span in spans) _run(span, t)],
  );

  TextSpan _run(NotesSpan span, KdTokens t) {
    final href = span.href;
    final weight = span.bold ? FontWeight.w700 : null;
    if (href == null) {
      return TextSpan(
        text: span.text,
        style: weight == null ? null : TextStyle(fontWeight: weight),
      );
    }
    return TextSpan(
      text: span.text,
      recognizer: _recognizerFor(href),
      mouseCursor: SystemMouseCursors.click,
      style: TextStyle(
        color: t.accent,
        fontWeight: weight,
        decoration: TextDecoration.underline,
        decorationColor: t.accent.withValues(alpha: 0.5),
      ),
    );
  }
}
