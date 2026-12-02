import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';
import '../../shell/mobile_prefs.dart';

/// The order the codecs are listed in, so that an entry keeps its place from
/// one session to the next.
const _listed = [VideoCodec.vp9, VideoCodec.h264, VideoCodec.hevc, VideoCodec.av1];

/// The name of a codec choice as the user reads it.
String videoCodecName(AppLocalizations l, VideoCodec codec) => switch (codec) {
  VideoCodec.auto => l.sessionCodecAuto,
  VideoCodec.vp9 => l.sessionCodecVp9,
  VideoCodec.h264 => l.sessionCodecH264,
  VideoCodec.hevc => l.sessionCodecHevc,
  VideoCodec.av1 => l.sessionCodecAv1,
};

/// The choice that stands for the codec named in the session statistics (`H265`
/// for HEVC); null for one that cannot be chosen (VP8) or an empty name.
VideoCodec? videoCodecOfStats(String name) => switch (name.toUpperCase()) {
  'VP9' => VideoCodec.vp9,
  'H264' => VideoCodec.h264,
  'H265' => VideoCodec.hevc,
  'AV1' => VideoCodec.av1,
  _ => null,
};

/// The codec named in the session statistics, written as the user reads it.
String statsCodecName(AppLocalizations l, String name) {
  final codec = videoCodecOfStats(name);
  if (codec != null) return videoCodecName(l, codec);
  return name.toUpperCase() == 'VP8' ? l.sessionCodecVp8 : name;
}

/// What the codec row of a session lists and says, from the session and the
/// codec its picture is using now.
class CodecChoices {
  CodecChoices(RemoteSession session, SessionStats stats)
    : preferred = session.preferredVideoCodec,
      canSwitchNow = session.supportsVideoCodecSwitch,
      active = stats.codec,
      choices = [
        VideoCodec.auto,
        for (final codec in _listed)
          if (session.availableVideoCodecs.contains(codec)) codec,
      ];

  /// Auto, then the codecs both computers support.
  final List<VideoCodec> choices;

  /// What the session holds as the choice. It may be a codec that this
  /// connection does not offer (one saved for the device that it cannot do now).
  final VideoCodec preferred;

  /// The other computer can change codec during the session; otherwise a choice
  /// applies from the next connection.
  final bool canSwitchNow;

  /// The codec of the picture, as the statistics name it; empty while unknown.
  final String active;

  /// The choice that is ticked: the preference, or auto where it is not on offer.
  VideoCodec get ticked => choices.contains(preferred) ? preferred : VideoCodec.auto;

  /// The choice that is the codec in use; null for auto, VP8 and an unknown one.
  VideoCodec? get inUse => videoCodecOfStats(active);

  /// Nothing but auto and at most one codec to pick from.
  bool get single => choices.length <= 2;

  /// The line under the row: the codec in use, or that a chosen one has not
  /// taken over (yet). Null while nothing is known.
  String? status(AppLocalizations l) {
    final chosen = ticked;
    if (chosen != VideoCodec.auto && inUse != chosen) {
      if (!canSwitchNow) return l.sessionCodecNextTime(videoCodecName(l, chosen));
      if (active.isNotEmpty) {
        return l.sessionCodecSwitching(videoCodecName(l, chosen), statsCodecName(l, active));
      }
    }
    return active.isEmpty ? null : l.sessionCodecCurrent(statsCodecName(l, active));
  }

  /// The note under the choices, if one is needed.
  String? note(AppLocalizations l) {
    if (single) return l.sessionCodecSingleNote;
    if (!canSwitchNow) return l.sessionCodecLegacyNote;
    return null;
  }
}

/// Whether [session] has codecs to choose from at all.
bool offersVideoCodecs(RemoteSession session) => session is SessionVideoCodecAccess;

/// Asks [session] for [codec] and remembers it for the device. Completes with
/// the answer, or with null when the request failed (nothing is remembered then).
Future<VideoCodecSwitchResult?> chooseVideoCodec(RemoteSession session, VideoCodec codec) async {
  final VideoCodecSwitchResult result;
  try {
    result = await session.setPreferredVideoCodec(codec);
  } on Object {
    return null;
  }
  await MobilePrefs.instance.setVideoCodec(session.peerId, codec);
  return result;
}
