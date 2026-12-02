import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/codec_memory.dart';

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

/// What the codec entry of a session lists and says, from the session and the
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

  /// The line under the entry: the codec in use, or that a chosen one has not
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

/// Asks [session] for [codec], remembers it for the device and says what the
/// answer means. Toasts go on [toastContext], which outlives the menu.
Future<void> chooseVideoCodec({
  required BuildContext toastContext,
  required RemoteSession session,
  required VideoCodec codec,
}) async {
  final l = toastContext.l10n;
  final VideoCodecSwitchResult result;
  try {
    result = await session.setPreferredVideoCodec(codec);
  } on Object {
    if (toastContext.mounted) showKdToast(toastContext, l.sessionCodecFailed, tone: KdTone.danger);
    return;
  }
  CodecMemory.instance?.remember(session.peerId, codec);
  if (result == VideoCodecSwitchResult.nextConnection && toastContext.mounted) {
    showKdToast(toastContext, l.sessionCodecNextToast);
  }
}

/// The codec entry of the quality menu: it says which codec the picture uses
/// and opens the choice between auto and the codecs both computers support.
class CodecMenuEntry extends StatefulWidget {
  const CodecMenuEntry({
    super.key,
    required this.session,
    required this.stats,
    required this.toastContext,
  });

  final RemoteSession session;
  final ValueListenable<SessionStats> stats;

  /// A context that outlives the menu (the toolbar's), for the toasts.
  final BuildContext toastContext;

  /// Whether [session] has codecs to choose from at all.
  static bool offeredBy(RemoteSession session) => session is SessionVideoCodecAccess;

  @override
  State<CodecMenuEntry> createState() => _CodecMenuEntryState();
}

class _CodecMenuEntryState extends State<CodecMenuEntry> {
  Future<void> _choose(CodecChoices view, VideoCodec codec) async {
    if (codec == view.preferred) return;
    await chooseVideoCodec(
      toastContext: widget.toastContext,
      session: widget.session,
      codec: codec,
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final small = Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textTertiary);
    return ListenableBuilder(
      listenable: widget.stats,
      builder: (context, _) {
        final view = CodecChoices(widget.session, widget.stats.value);
        final status = view.status(l);
        final note = view.note(l);
        return SubmenuButton(
          key: const ValueKey('codec-menu'),
          leadingIcon: const Icon(Icons.movie_filter_outlined),
          menuChildren: [
            for (final codec in view.choices)
              MenuItemButton(
                key: ValueKey('codec-item-${codec.name}'),
                closeOnActivate: false,
                leadingIcon: SizedBox(
                  width: 18,
                  child: view.ticked == codec ? const Icon(Icons.check_rounded, size: 18) : null,
                ),
                trailingIcon: codec != VideoCodec.auto && view.inUse == codec
                    ? Padding(
                        padding: const EdgeInsets.only(left: 12),
                        child: Text(l.sessionCodecInUse, style: small),
                      )
                    : null,
                onPressed: () => unawaited(_choose(view, codec)),
                child: Text(videoCodecName(l, codec)),
              ),
            if (note != null) ...[
              const Divider(height: 8),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                child: SizedBox(
                  width: 240,
                  child: Text(note, key: const ValueKey('codec-note'), style: small),
                ),
              ),
            ],
          ],
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 260),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(l.sessionCodecTitle),
                  if (status != null)
                    Text(status, key: const ValueKey('codec-status'), style: small),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
