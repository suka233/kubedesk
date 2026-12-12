import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../collaboration/participant_style.dart';
import 'display_text.dart';
import 'session_match_window.dart';

/// How long the toast that offers to take the matching over stays: long enough
/// to read who has it and to decide.
const Duration kMatchOfferTime = Duration(seconds: 8);

/// Width of the toasts about matching the window: a sentence says what
/// happened, what is shown now and what can be done, which is longer than the
/// usual toast, and a button takes room from it.
const double kMatchNoticeWidth = 520;

/// How long the other toasts about matching the window stay, which are a
/// sentence of two or three parts to read.
const Duration kMatchLongNoticeTime = Duration(seconds: 6);

/// Tells the user what happened to matching the window, in a toast: what
/// happened, which picture is shown now, and what can be done about it. Where
/// somebody else has it and the user may take it over, the toast has the button
/// for it; nothing is taken over before the button is pressed. Cancelling, a
/// disconnect and a closed tab are not told: the user did them.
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
  final text = matchWindowNoticeText(
    l,
    notice,
    who: person == null ? null : participantName(l, person),
    canTakeOver: canTakeOver,
  );
  final offer = notice.kind == MatchWindowNoticeKind.occupied && canTakeOver;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(text),
        duration: offer ? kMatchOfferTime : kMatchLongNoticeTime,
        // Wider than the usual toast: with a name in it the sentence is long,
        // and a button takes room from it.
        width: kMatchNoticeWidth,
        // A toast with a button would stay until it is answered otherwise.
        persist: false,
        action: offer
            ? SnackBarAction(
                label: l.sessionMatchTakeOver,
                // Its progress is the card over the picture; a failure is told
                // by the notice that [SessionMatchWindow.takeOver] sends.
                onPressed: () => unawaited(match.takeOver()),
              )
            : null,
      ),
    );
}
