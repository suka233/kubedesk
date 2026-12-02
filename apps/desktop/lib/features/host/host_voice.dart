import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../voice/voice_actions.dart';
import '../voice/voice_live.dart';
import '../voice/voice_texts.dart';
import '../voice/voice_widgets.dart';

/// The voice calls of the sessions in which somebody controls this computer.
/// One per client, shared by the control window, the card in the main window
/// and the window that rings, so they never disagree.
///
/// Without the voice interface of the client there is no such thing, and
/// [of] gives null: the interface then shows nothing about calls.
class HostVoice extends ChangeNotifier {
  HostVoice._(this.client, this.voice) {
    _sessions = client.hostSessions.listen(_onSessions);
    _onSessions(client.currentHostSessions);
  }

  static final Expando<HostVoice> _all = Expando('HostVoice');

  /// The shared instance of [client], created on first use; null while the
  /// client has no voice interface.
  static HostVoice? of(KubeDeskClient client) {
    final existing = _all[client];
    if (existing != null) return existing;
    final voice = client.voice;
    if (voice == null) return null;
    return _all[client] = HostVoice._(client, voice);
  }

  final KubeDeskClient client;
  final VoiceClient voice;
  final Map<String, VoiceLive> _lives = {};
  late final StreamSubscription<List<HostSessionInfo>> _sessions;

  /// The call of [sessionId]; made on first use.
  VoiceLive liveOf(String sessionId) => _lives.putIfAbsent(
    sessionId,
    () => VoiceLive(voice.sessionVoice(sessionId, hosted: true))..addListener(notifyListeners),
  );

  /// The call of [sessionId] if it has been made already; null otherwise. For
  /// readers that must not make one for a session that is going away.
  VoiceLive? liveIfAny(String sessionId) => _lives[sessionId];

  /// This session can be called from here: voice works with it, and the person
  /// here has not switched it off for this session.
  bool callable(HostSessionInfo info) =>
      liveOf(info.sessionId).available && info.sessionPermissions.contains(SessionPermission.voice);

  /// The first of [sessions] whose call has something to show (ringing, calling,
  /// talking or just ended), or null.
  VoiceLive? firstBusy(Iterable<HostSessionInfo> sessions) {
    for (final s in sessions) {
      final live = liveOf(s.sessionId);
      if (live.noticeShown || live.active) return live;
    }
    return null;
  }

  @override
  void dispose() {
    unawaited(_sessions.cancel());
    for (final live in _lives.values) {
      live
        ..removeListener(notifyListeners)
        ..dispose();
    }
    _lives.clear();
    _all[client] = null;
    super.dispose();
  }

  void _onSessions(List<HostSessionInfo> sessions) {
    final alive = {for (final s in sessions) s.sessionId};
    for (final id in _lives.keys.where((id) => !alive.contains(id)).toList()) {
      _lives.remove(id)!
        ..removeListener(notifyListeners)
        ..dispose();
    }
    for (final id in alive) {
      liveOf(id);
    }
    notifyListeners();
  }
}

/// The call of one hosted session in a box, for the control window and the card
/// in the main window: ringing with the buttons to answer, being placed, in
/// progress with mute and Hang up, or how it ended. Nothing while there is none.
class HostVoiceNote extends StatelessWidget {
  const HostVoiceNote({super.key, required this.live, required this.name, this.height});

  final VoiceLive live;

  /// The controller, as a person would name them.
  final String name;

  /// A fixed height, where the window around it is sized by it; the content
  /// then sits in the middle. Null lets the note take what it needs.
  final double? height;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: live,
    builder: (context, _) {
      if (!(live.noticeShown || live.active)) return const SizedBox.shrink();
      final t = context.kd;
      final end = live.end;
      final tone = live.guide == VoiceMicGuide.denied
          ? KdTone.warning
          : end != null
          ? voiceEndTone(end)
          : live.active
          ? KdTone.success
          : KdTone.accent;
      return Container(
        key: const ValueKey('host-voice-note'),
        height: height,
        alignment: height == null ? null : Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12, vertical: 8),
        decoration: BoxDecoration(
          color: tone.background(t),
          borderRadius: BorderRadius.circular(KdTokens.rControl),
          border: Border.all(color: tone.foreground(t).withValues(alpha: 0.35)),
        ),
        child: VoiceCallBody(live: live, peerName: name, dense: height != null),
      );
    },
  );
}

/// The microphone button that starts a call from this computer; not there
/// while a call is on or being set up (the note has its buttons then).
class HostVoiceCallButton extends StatelessWidget {
  const HostVoiceCallButton({super.key, required this.live});

  final VoiceLive live;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: live,
    builder: (context, _) {
      if (!live.idle) return const SizedBox.shrink();
      final l = context.l10n;
      return KdIconButton(
        key: const ValueKey('host-voice-call'),
        icon: Icons.mic_outlined,
        tooltip: '${l.voiceStart}\n${l.voiceTooltipHint}',
        onPressed: live.working ? null : () => unawaited(placeVoiceCall(context, live)),
      );
    },
  );
}
