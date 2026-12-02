import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/open_microphone_settings.dart';
import 'voice_live.dart';
import 'voice_texts.dart';

/// Opens the microphone page of the system settings; tells when that did not
/// work, because the person then has to find it themselves.
Future<void> openMicrophoneSettingsWithNotice(BuildContext context) async {
  final opened = await openMicrophoneSettings();
  if (!opened && context.mounted) showKdToast(context, context.l10n.voiceMicSettingsFailed);
}

/// Runs a voice action of this side; a failure is a toast with the reason. The
/// microphone not being allowed is no failure here: [VoiceLive.guide] says what
/// to do about it. Returns whether the action went through.
Future<bool> runVoiceAction(
  BuildContext context,
  VoiceLive live,
  Future<Object?> Function() action,
) async {
  try {
    await action();
    return true;
  } on Object catch (error) {
    if (context.mounted) showKdToast(context, voiceErrorText(context.l10n, error));
    return false;
  }
}

/// Places a call from this side, after the microphone is sorted out.
Future<bool> placeVoiceCall(BuildContext context, VoiceLive live) =>
    runVoiceAction(context, live, live.start);

/// Answers the call that rings here, after the microphone is sorted out.
/// Returns whether the call was answered.
Future<bool> answerVoiceCall(BuildContext context, VoiceLive live) async {
  var answered = false;
  await runVoiceAction(context, live, () async => answered = await live.pickUp());
  return answered;
}
