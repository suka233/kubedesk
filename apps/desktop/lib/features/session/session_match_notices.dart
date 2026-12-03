import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../collaboration/participant_style.dart';
import 'display_text.dart';
import 'session_match_window.dart';

/// How long the toast that offers to take the matching over stays: long enough
/// to read who has it and to decide.
const Duration kMatchOfferTime = Duration(seconds: 8);

/// Width of the toast that says somebody else has the matching.
const double kMatchNoticeWidth = 520;

/// How long a toast stays that says somebody else has the matching and the user
/// cannot take it over yet, which is a longer sentence than the others.
const Duration kMatchLongNoticeTime = Duration(seconds: 6);

/// Tells the user what happened to matching the window, in a toast. Where
/// somebody else has it and the user may take it over, the toast has the
/// button for it; nothing is taken over before the button is pressed.
void showMatchWindowNotice(
  BuildContext context,
  SessionMatchWindow match,
  MatchWindowNotice notice,
) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  final l = context.l10n;
  final person = match.participantOf(notice.participantId);
  final canTakeOver = match.canTakeOver;
  // The toast has the colours of its own theme: the spinner is drawn in its text.
  final spinner = Theme.of(context).snackBarTheme.contentTextStyle?.color;
  final text = matchWindowNoticeText(
    l,
    notice,
    who: person == null ? null : participantName(l, person),
    canTakeOver: canTakeOver,
  );
  if (notice.kind != MatchWindowNoticeKind.occupied) {
    showKdToast(context, text);
    return;
  }
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(text),
        duration: canTakeOver ? kMatchOfferTime : kMatchLongNoticeTime,
        // Wider than the usual toast: with a name in it the sentence is long,
        // and a button takes room from it.
        width: kMatchNoticeWidth,
        // A toast with a button would stay until it is answered otherwise.
        persist: false,
        action: canTakeOver
            ? SnackBarAction(
                label: l.sessionMatchTakeOver,
                onPressed: () => unawaited(
                  _takeOverFromToast(messenger, l.sessionMatchTakingOver, spinner, match),
                ),
              )
            : null,
      ),
    );
}

/// The user pressed the button of the toast: says that it is under way, since
/// the other side puts its windows back first, and takes the matching over. A
/// failure is told by the notice that [SessionMatchWindow.takeOver] sends.
Future<void> _takeOverFromToast(
  ScaffoldMessengerState messenger,
  String progress,
  Color? spinner,
  SessionMatchWindow match,
) async {
  // The toast closes itself right after its button returned; what takes its
  // place must not be queued behind it, or that would close this one instead.
  await Future<void>.value();
  messenger
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Row(
          children: [
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2, color: spinner),
            ),
            const SizedBox(width: 12),
            Flexible(child: Text(progress)),
          ],
        ),
        duration: const Duration(seconds: 20),
        persist: false,
      ),
    );
  await match.takeOver();
  // A failure has put its own toast in place of this one.
  if (match.active) messenger.hideCurrentSnackBar();
}
