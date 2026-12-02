import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// Latest value of a stream as a [ValueListenable].
class StreamValue<T> extends ChangeNotifier implements ValueListenable<T> {
  StreamValue(Stream<T> stream, this._value) {
    _sub = stream.listen((v) {
      _value = v;
      notifyListeners();
    });
  }

  late final StreamSubscription<T> _sub;
  T _value;

  @override
  T get value => _value;

  @override
  void dispose() {
    unawaited(_sub.cancel());
    super.dispose();
  }
}

/// Notifies once for every frame of the fallback frame stream.
class FrameTicker extends ChangeNotifier {
  FrameTicker(Stream<ui.Image>? frames) {
    _sub = frames?.listen((_) => notifyListeners());
  }

  StreamSubscription<ui.Image>? _sub;

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }
}

/// All the live values of one [RemoteSession] the page needs, bundled so they
/// are created and disposed together.
class SessionLive {
  SessionLive(this.session)
    : state = StreamValue(session.state, session.currentState),
      stats = StreamValue(session.stats, session.currentStats),
      displays = StreamValue(session.displays, session.currentDisplays),
      activeDisplay = StreamValue(
        session.activeDisplayChanges,
        session.activeDisplayId,
      ),
      cursor = StreamValue(session.cursor, session.currentCursor),
      viewOnly = StreamValue(session.viewOnlyChanges, session.viewOnly),
      frames = FrameTicker(session.frames),
      assistance = session is SessionAssistance ? session as SessionAssistance : null {
    final a = assistance;
    if (a != null) {
      assist = StreamValue(a.assistanceChanges, a.assistanceState);
      grants = StreamValue(a.permissionChanges, a.grantedPermissions);
    }
    final h = session.health;
    if (h != null) {
      link = StreamValue(h.linkStatusChanges, h.linkStatus);
      hostInput = StreamValue(h.hostInputStatusChanges, h.hostInputStatus);
    }
  }

  final RemoteSession session;
  final StreamValue<SessionState> state;
  final StreamValue<SessionStats> stats;
  final StreamValue<List<RemoteDisplay>> displays;
  final StreamValue<int?> activeDisplay;
  final StreamValue<RemoteCursor> cursor;
  final StreamValue<bool> viewOnly;
  final FrameTicker frames;

  /// The assistance adapter of the session, null when the implementation has
  /// none (the picture and input work, the assistance entries are absent).
  final SessionAssistance? assistance;

  /// Audio, privacy, recording and restart state; null without [assistance].
  StreamValue<AssistanceState>? assist;

  /// What the other side currently allows; null without [assistance].
  StreamValue<Set<SessionPermission>>? grants;

  /// Link health and what the other computer can apply; null when the session
  /// cannot report them.
  StreamValue<LinkStatus>? link;
  StreamValue<HostInputStatus>? hostInput;

  /// Nothing arrives from the other side right now (stalled or reconnecting).
  bool get linkDown => (link?.value.health ?? LinkHealth.good) != LinkHealth.good;

  /// Why the other computer cannot apply the input it granted; null when it
  /// can or does not say.
  HostInputIssue? get inputIssue => hostInput?.value.issue;

  /// Everything is allowed for a session that reports no grants.
  bool allows(SessionPermission p) => grants?.value.contains(p) ?? true;
  bool get allowsInput => allows(SessionPermission.input);
  bool get allowsClipboard =>
      allows(SessionPermission.clipboardRead) || allows(SessionPermission.clipboardWrite);
  bool get allowsFiles => allows(SessionPermission.fileRead) || allows(SessionPermission.fileWrite);

  AssistanceState get assistState => assist?.value ?? const AssistanceState();

  /// The display currently shown, or null while none is known.
  RemoteDisplay? get currentDisplay {
    final list = displays.value;
    if (list.isEmpty) return null;
    final id = activeDisplay.value;
    for (final d in list) {
      if (d.id == id) return d;
    }
    for (final d in list) {
      if (d.primary) return d;
    }
    return list.first;
  }

  bool get connected => state.value.kind == SessionStateKind.connected;

  void dispose() {
    state.dispose();
    stats.dispose();
    displays.dispose();
    activeDisplay.dispose();
    cursor.dispose();
    viewOnly.dispose();
    frames.dispose();
    assist?.dispose();
    grants?.dispose();
    link?.dispose();
    hostInput?.dispose();
  }
}
