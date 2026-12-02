import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'session_notice.dart';

/// What the person controlling sees of a request to swap who controls whom, on
/// the session it was asked on.
///
/// The session itself is not touched while the request is out: the notice says
/// how it goes, and a request that fails leaves it as it was. Once the other
/// side has taken over, [completed] is true and the session closes by itself.
class ControlSwitchLive extends ChangeNotifier {
  ControlSwitchLive(this.access, this.sessionId) {
    _sub = access.controlSwitchEvents
        .where((e) => e.sessionId == sessionId && e.phase != ControlSwitchPhase.incoming)
        .listen(_onEvent);
    unawaited(refresh());
  }

  /// How long the notice about a refused or failed request stays.
  static const Duration problemNotice = Duration(seconds: 12);

  final ControlSwitchAccess access;
  final String sessionId;
  late final StreamSubscription<ControlSwitchEvent> _sub;
  ControlSwitchAvailability? _availability;
  ControlSwitchPhase? _phase;
  ControlSwitchReason? _failure;
  bool _requesting = false;
  bool _noticeShown = false;
  bool _disposed = false;
  Timer? _timer;

  /// Null until the first answer; then whether a request can be made now, and
  /// if not, why.
  ControlSwitchAvailability? get availability => _availability;

  ControlSwitchPhase? get phase => _phase;

  /// Why the latest request failed; null while it did not.
  ControlSwitchReason? get failure => _failure;

  /// A request is out: sent, or agreed to and being connected.
  bool get busy =>
      _requesting ||
      _phase == ControlSwitchPhase.requested ||
      _phase == ControlSwitchPhase.connecting;

  /// The other side has taken over; this session closes by itself.
  bool get completed => _phase == ControlSwitchPhase.completed;

  /// The notice under the toolbar is up.
  bool get noticeShown => _noticeShown;

  /// Why the entry of the menu cannot be used right now, or null when it can.
  ControlSwitchReason? get unavailableReason {
    if (busy) return ControlSwitchReason.busy;
    return _availability?.reason;
  }

  /// Asks the other side to swap. A request that cannot be made throws the
  /// bridge's error, whose code is a [ControlSwitchReason]; how an accepted one
  /// goes is told through [phase].
  Future<void> request() async {
    if (busy || completed) return;
    _requesting = true;
    _failure = null;
    _phase = null;
    _arm();
    _notify();
    try {
      await access.requestControlSwitch(sessionId);
    } on Object {
      _requesting = false;
      _noticeShown = false;
      _notify();
      unawaited(refresh());
      rethrow;
    }
  }

  /// Asks the core whether a request can be made now.
  Future<void> refresh() async {
    try {
      _availability = await access.controlSwitchAvailability(sessionId);
    } on Object {
      _availability = const ControlSwitchAvailability(ControlSwitchReason.unavailable);
    }
    _notify();
  }

  /// Hides the notice about a request that did not go through.
  void dismiss() {
    _timer?.cancel();
    if (!_noticeShown) return;
    _noticeShown = false;
    _notify();
  }

  void _onEvent(ControlSwitchEvent event) {
    _requesting = false;
    _phase = event.phase;
    _failure = event.phase == ControlSwitchPhase.failed
        ? (event.reason ?? ControlSwitchReason.connectionFailed)
        : null;
    _arm();
    _notify();
    if (event.phase == ControlSwitchPhase.failed) unawaited(refresh());
  }

  void _arm() {
    _timer?.cancel();
    _noticeShown = _requesting || _phase != null;
    if (_phase == ControlSwitchPhase.failed) {
      _timer = Timer(problemNotice, () {
        _noticeShown = false;
        _notify();
      });
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    unawaited(_sub.cancel());
    super.dispose();
  }
}

/// Says why swapping cannot be used, for the menu entry.
String controlSwitchWhyText(AppLocalizations l, ControlSwitchReason reason) => switch (reason) {
  ControlSwitchReason.peerUnsupported => l.controlSwitchWhyPeerUnsupported,
  ControlSwitchReason.hostUnavailable => l.controlSwitchWhyHostUnavailable,
  ControlSwitchReason.unsupportedPlatform => l.controlSwitchWhyUnsupportedPlatform,
  ControlSwitchReason.busy => l.controlSwitchWhyBusy,
  _ => l.controlSwitchWhyUnavailable,
};

/// Says why a request did not go through, for the person who sent it. The
/// session is untouched in every case, and the words say so.
String controlSwitchFailureText(AppLocalizations l, ControlSwitchReason reason, String name) =>
    switch (reason) {
      ControlSwitchReason.declined => l.controlSwitchDeclined(name),
      ControlSwitchReason.timedOut => l.controlSwitchTimedOut(name),
      ControlSwitchReason.peerUnsupported ||
      ControlSwitchReason.hostUnavailable ||
      ControlSwitchReason.unsupportedPlatform ||
      ControlSwitchReason.busy ||
      ControlSwitchReason.unavailable => controlSwitchWhyText(l, reason),
      _ => l.controlSwitchFailed,
    };

/// The error of a request that could not even be sent, in words.
String controlSwitchErrorText(AppLocalizations l, Object error) {
  if (error is KdError) {
    final reason = ControlSwitchReason.values.where((r) => r.code == error.code).firstOrNull;
    if (reason != null && reason != ControlSwitchReason.connectionFailed) {
      return controlSwitchWhyText(l, reason);
    }
  }
  return l.controlSwitchRequestFailed;
}

/// The entry of the "more" menu that asks the other side to swap. It is greyed
/// out when swapping is not possible; hovering it, or pressing it, says why.
class ControlSwitchMenuEntry extends StatelessWidget {
  const ControlSwitchMenuEntry({
    super.key,
    required this.live,
    required this.onRequest,
    required this.toastContext,
    this.blockedWhy,
    this.note,
  });

  final ControlSwitchLive live;
  final VoidCallback onRequest;

  /// A line under the entry that says why it is out of reach, where the reason
  /// should not wait for a hover; used with [blockedWhy].
  final String? note;

  /// Why swapping cannot be used in the Windows session that is selected, or
  /// null when it can. It comes before what the core says.
  final String? blockedWhy;

  /// A context that outlives the menu, for the toast that says why.
  final BuildContext toastContext;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: live,
      builder: (context, _) {
        final reason = live.unavailableReason;
        final waiting = live.availability == null && !live.busy;
        final why =
            blockedWhy ??
            (waiting
                ? l.controlSwitchChecking
                : reason == null
                ? null
                : controlSwitchWhyText(l, reason));
        final t = context.kd;
        final entry = MenuItemButton(
          leadingIcon: const Icon(Icons.sync_alt_rounded),
          onPressed: why == null ? onRequest : null,
          // The toolbar's menu theme colours every row alike; a row that cannot
          // be used has to look it.
          style: why == null
              ? null
              : ButtonStyle(
                  foregroundColor: WidgetStatePropertyAll(t.textTertiary),
                  iconColor: WidgetStatePropertyAll(t.textTertiary),
                ),
          child: note != null && why != null
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(l.controlSwitchEntry),
                    Text(
                      note!,
                      style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textTertiary),
                    ),
                  ],
                )
              : Text(l.controlSwitchEntry),
        );
        if (why == null) return Tooltip(message: l.controlSwitchEntryHint, child: entry);
        return Tooltip(
          message: why,
          // A greyed-out row takes no press itself; this one says why.
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => showKdToast(toastContext, why),
            child: entry,
          ),
        );
      },
    );
  }
}

/// The notice under the toolbar that tells how the request goes: waiting for
/// the other side, setting up the new connection, refused or failed, or done.
class ControlSwitchNotice extends StatelessWidget {
  const ControlSwitchNotice({super.key, required this.live, required this.peerName});

  final ControlSwitchLive live;
  final String peerName;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: live,
    builder: (context, _) {
      Widget? card;
      if (live.noticeShown) {
        final kind = live.phase?.name ?? 'requested';
        card = _Card(
          key: ValueKey('session-switch-notice-$kind'),
          phase: live.phase ?? ControlSwitchPhase.requested,
          failure: live.failure,
          peerName: peerName,
          onDismiss: live.dismiss,
        );
      }
      return SessionNoticeSwitcher(child: card);
    },
  );
}

class _Card extends StatelessWidget {
  const _Card({
    super.key,
    required this.phase,
    required this.failure,
    required this.peerName,
    required this.onDismiss,
  });

  final ControlSwitchPhase phase;
  final ControlSwitchReason? failure;
  final String peerName;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final (text, tone, working) = switch (phase) {
      ControlSwitchPhase.connecting => (l.controlSwitchConnecting(peerName), KdTone.accent, true),
      ControlSwitchPhase.completed => (l.controlSwitchDone(peerName), KdTone.success, false),
      ControlSwitchPhase.failed => (
        controlSwitchFailureText(l, failure ?? ControlSwitchReason.connectionFailed, peerName),
        failure == ControlSwitchReason.declined || failure == ControlSwitchReason.timedOut
            ? KdTone.warning
            : KdTone.danger,
        false,
      ),
      _ => (l.controlSwitchWaiting(peerName), KdTone.accent, true),
    };
    final color = tone.foreground(t);
    final closable = phase == ControlSwitchPhase.failed;
    return Semantics(
      container: true,
      liveRegion: true,
      label: text,
      child: SessionNoticeCard(
        tone: tone,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: working
                  ? CircularProgressIndicator(strokeWidth: 2.2, color: color)
                  : Icon(
                      phase == ControlSwitchPhase.completed
                          ? Icons.sync_alt_rounded
                          : Icons.info_outline_rounded,
                      size: 18,
                      color: color,
                    ),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: closable ? 6 : 4),
                child: Text(
                  text,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
            ),
            if (closable)
              KdIconButton(
                key: const ValueKey('session-switch-dismiss'),
                icon: Icons.close_rounded,
                tooltip: l.actionClose,
                onPressed: onDismiss,
              )
            else
              const SizedBox(width: 6),
          ],
        ),
      ),
    );
  }
}
