import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../camera/camera_texts.dart';
import 'host_session_widgets.dart';

/// The camera of this computer as the people controlling it look at it: for each
/// session that has one on, its state. One per client, shared by the control
/// window, the card in the main window and the window that asks, so they never
/// disagree.
///
/// Without the camera interface of the client there is no such thing, and [of]
/// gives null: the interface then shows nothing about cameras.
class HostCamera extends ChangeNotifier {
  HostCamera._(this.client, this.camera) {
    _sessions = client.hostSessions.listen(_onSessions);
    _onSessions(client.currentHostSessions);
  }

  static final Expando<HostCamera> _all = Expando('HostCamera');

  /// The shared instance of [client], created on first use; null while the client
  /// has no camera interface.
  static HostCamera? of(KubeDeskClient client) {
    final existing = _all[client];
    if (existing != null) return existing;
    final camera = client.camera;
    if (camera == null) return null;
    return _all[client] = HostCamera._(client, camera);
  }

  final KubeDeskClient client;
  final CameraClient camera;
  final Map<String, StreamSubscription<CameraViewState?>> _watches = {};
  late final StreamSubscription<List<HostSessionInfo>> _sessions;

  /// The camera of the hosted session [sessionId]; made on first use.
  CameraSession sessionOf(String sessionId) => camera.sessionCamera(sessionId, hosted: true);

  /// The state of the camera in [sessionId], or null when none is known.
  CameraViewState? stateOf(String sessionId) => sessionOf(sessionId).state;

  /// The camera is on for this session: being opened, or in use.
  bool isOn(String sessionId) {
    final phase = stateOf(sessionId)?.phase;
    return phase == CameraPhase.starting || phase == CameraPhase.viewing;
  }

  /// The sessions among [sessions] whose camera is on, in their order.
  List<HostSessionInfo> activeAmong(Iterable<HostSessionInfo> sessions) => [
    for (final s in sessions)
      if (isOn(s.sessionId)) s,
  ];

  /// Turns the camera off for [sessionId]. Throws the bridge's error when it
  /// cannot be done.
  Future<void> close(String sessionId) => sessionOf(sessionId).close();

  void _onSessions(List<HostSessionInfo> sessions) {
    final alive = {for (final s in sessions) s.sessionId};
    for (final id in _watches.keys.where((id) => !alive.contains(id)).toList()) {
      unawaited(_watches.remove(id)!.cancel());
    }
    for (final id in alive) {
      _watches.putIfAbsent(id, () => sessionOf(id).changes.listen((_) => notifyListeners()));
    }
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(_sessions.cancel());
    for (final watch in _watches.values) {
      unawaited(watch.cancel());
    }
    _watches.clear();
    _all[client] = null;
    super.dispose();
  }
}

/// Says that somebody sees this computer's camera, and turns it off with one
/// press. It is loud on purpose: red, with a pulsing dot, and it stays for as
/// long as the camera is on, wherever the controller's window is shown. With
/// [slim] it is one line for the bar.
class HostCameraNote extends StatefulWidget {
  const HostCameraNote({
    super.key,
    required this.camera,
    required this.info,
    this.height,
    this.slim = false,
  });

  final HostCamera camera;
  final HostSessionInfo info;

  /// A fixed height, where the window around it is sized by it.
  final double? height;
  final bool slim;

  @override
  State<HostCameraNote> createState() => _HostCameraNoteState();
}

class _HostCameraNoteState extends State<HostCameraNote> {
  bool _closing = false;

  Future<void> _close() async {
    if (_closing) return;
    setState(() => _closing = true);
    try {
      await widget.camera.close(widget.info.sessionId);
    } on Object {
      if (mounted) showKdToast(context, context.l10n.hostCameraCloseFailed);
    } finally {
      if (mounted) setState(() => _closing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final info = widget.info;
    final name = hostControllerName(l, info);
    final state = widget.camera.stateOf(info.sessionId);
    final starting = state?.phase == CameraPhase.starting;
    final which = cameraDisplayName(l, state?.deviceId ?? 0);
    final slim = widget.slim;
    final close = FilledButton(
      key: ValueKey('host-camera-close-${info.sessionId}'),
      style: FilledButton.styleFrom(
        backgroundColor: t.danger,
        foregroundColor: t.isDark ? const Color(0xFF2A0A12) : Colors.white,
        minimumSize: Size(0, slim ? 26 : 32),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        textStyle: text.labelMedium!.copyWith(fontWeight: FontWeight.w700),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: _closing ? null : () => unawaited(_close()),
      child: Text(l.hostCameraClose),
    );
    if (slim) {
      final line = l.hostCameraNoteSlim(name);
      return Semantics(
        container: true,
        liveRegion: true,
        label: line,
        child: Row(
          key: ValueKey('host-camera-note-${info.sessionId}'),
          children: [
            const KdStatusDot(tone: KdTone.danger, pulse: true, size: 8),
            const SizedBox(width: 6),
            Icon(Icons.videocam_rounded, size: 15, color: t.danger),
            const SizedBox(width: 6),
            Expanded(
              child: Tooltip(
                message: l.hostCameraNoteWhich(which),
                child: Text(
                  line,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.labelMedium!.copyWith(
                    color: t.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            close,
          ],
        ),
      );
    }
    final body = starting ? l.hostCameraNoteStarting(name) : l.hostCameraNoteViewedBy(name);
    return Semantics(
      container: true,
      liveRegion: true,
      label: '${l.hostCameraNoteTitle}. $body',
      child: Container(
        key: ValueKey('host-camera-note-${info.sessionId}'),
        height: widget.height,
        padding: const EdgeInsets.fromLTRB(KdTokens.s12, 8, KdTokens.s8, 8),
        decoration: BoxDecoration(
          color: t.dangerSoft,
          borderRadius: BorderRadius.circular(KdTokens.rControl),
          border: Border.all(color: t.danger.withValues(alpha: 0.55), width: 1.5),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const KdStatusDot(tone: KdTone.danger, pulse: true, size: 9),
                const SizedBox(width: KdTokens.s8),
                Icon(Icons.videocam_rounded, size: 18, color: t.danger),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    l.hostCameraNoteTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.titleSmall!.copyWith(color: t.textPrimary),
                  ),
                ),
                close,
              ],
            ),
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.only(left: 26, right: KdTokens.s4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    body,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall!.copyWith(color: t.textSecondary, fontSize: 12),
                  ),
                  Text(
                    l.hostCameraNoteWhich(which),
                    key: ValueKey('host-camera-which-${info.sessionId}'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall!.copyWith(color: t.textSecondary, fontSize: 12),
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
