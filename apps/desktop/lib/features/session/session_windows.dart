import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'session_notice.dart';

/// The Windows sessions of the other computer as one controller session sees
/// them: which ones can be chosen, which one is on, whether its picture is
/// there, and the choice that is being made.
///
/// A Windows computer can have the console and several remote desktops signed
/// in at once. After the connection is authenticated the person chooses one,
/// and can switch to another later. Where the other side has no such choice the
/// state is `unsupported`, and nothing here shows.
class WindowsSessionsLive extends ChangeNotifier {
  WindowsSessionsLive(this.access) : _state = access.windowsSessions {
    _sub = access.windowsSessionChanges.listen(_onState);
  }

  /// A session that has Windows sessions to choose from, or null when it cannot
  /// have any.
  static WindowsSessionsLive? of(RemoteSession session) {
    final value = session;
    if (value is SessionWindowsAccess) return WindowsSessionsLive(value as SessionWindowsAccess);
    return null;
  }

  final SessionWindowsAccess access;
  late final StreamSubscription<WindowsSessionsState> _sub;
  WindowsSessionsState _state;
  WindowsSessionCandidate? _selecting;
  String? _error;
  bool _disposed = false;

  WindowsSessionsState get state => _state;
  WindowsSessionPhase get phase => _state.phase;

  /// The other side offers Windows sessions at all.
  bool get supported => _state.supported;

  List<WindowsSessionCandidate> get candidates => _state.candidates;

  /// The session whose desktop is shown (also while it is disconnected).
  WindowsSessionCandidate? get current => _state.current;

  /// There is more than one to choose from: the display menu lists them.
  bool get multiple => supported && candidates.length > 1;

  /// The selected session is a remote desktop, not the console: the toolbar
  /// says so, because the picture is somebody else's desktop than the one in
  /// front of the other computer.
  bool get onRemoteDesktop => supported && current?.kind == WindowsSessionKind.rdp;

  /// The connection is authenticated and waits for a choice.
  bool get choosing => phase == WindowsSessionPhase.choosing;

  /// The selected session is a remote desktop whose person has disconnected: the
  /// picture is paused until they come back.
  bool get disconnected => phase == WindowsSessionPhase.disconnected;

  /// The desktop of the selected session is being made ready (or reconnected).
  bool get preparing => phase == WindowsSessionPhase.unavailable;

  /// The list is up: the connection is authenticated and waits for the first choice.
  bool get pickerShown => supported && choosing;

  /// The one that is being switched to; null while none is.
  WindowsSessionCandidate? get selecting => _selecting;

  /// Why the latest choice did not work (a bridge error code); null while it did.
  String? get error => _error;

  /// A notice about the selected session is up.
  bool get noticeShown => supported && (disconnected || preparing);

  /// Switches to [candidate]. How the desktop follows shows in [phase]; an error
  /// stays in [error] until the next choice or [clearError].
  Future<void> select(WindowsSessionCandidate candidate) async {
    if (_selecting != null) return;
    if (current?.key == candidate.key && phase == WindowsSessionPhase.active) return;
    _selecting = candidate;
    _error = null;
    _notify();
    try {
      await access.selectWindowsSession(candidate);
    } on KdError catch (e) {
      _error = e.code;
    } on Object {
      _error = 'failed';
    } finally {
      _selecting = null;
      _notify();
    }
  }

  /// Forgets the error of the latest choice once it was told to the person.
  void clearError() {
    if (_error == null) return;
    _error = null;
    _notify();
  }

  void _onState(WindowsSessionsState next) {
    _state = next;
    // A session that went away from under the list is no longer worth showing
    // an old error for.
    if (_error == 'stale') _error = null;
    _notify();
  }

  /// Why voice calls cannot be used in the selected session, or null when they
  /// can. A remote desktop has no voice, and neither has a console that has
  /// nobody signed in.
  String? voiceBlockedReason(AppLocalizations l) {
    final c = current;
    if (!supported || c == null) return null;
    if (c.kind == WindowsSessionKind.rdp) return l.winSessionWhyVoiceRdp;
    if (c.username == null) return l.winSessionWhyVoiceLogin;
    return null;
  }

  /// Why swapping who controls whom cannot be used in the selected session, or
  /// null when it can.
  String? swapBlockedReason(AppLocalizations l) {
    final c = current;
    if (!supported || c == null) return null;
    return c.kind == WindowsSessionKind.rdp ? l.winSessionWhySwap : null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_sub.cancel());
    super.dispose();
  }
}

/// A session by name: "Remote Desktop · rdptest", "Console · alex", or
/// "Console (login screen)" where nobody is signed in on the console.
String windowsSessionLabel(AppLocalizations l, WindowsSessionCandidate c) {
  final user = c.username;
  if (c.kind == WindowsSessionKind.console && user == null) return l.winSessionConsoleLogin;
  final kind = c.kind == WindowsSessionKind.console ? l.winSessionConsole : l.winSessionRdp;
  return user == null || user.isEmpty ? kind : l.winSessionLabel(kind, user);
}

/// What a failed choice says.
String windowsSessionErrorText(AppLocalizations l, String code) => switch (code) {
  'disconnected' => l.winSessionErrDisconnected,
  'stale' => l.winSessionErrStale,
  'rejected' => l.winSessionErrRejected,
  'busy' => l.winSessionErrBusy,
  'unavailable' => l.winSessionErrUnavailable,
  _ => l.winSessionErrOther,
};

/// A session by its kind and user only, the way the toolbar says it: "Remote
/// Desktop · rdptest". A domain in front of the user name is left out.
String windowsSessionShortLabel(AppLocalizations l, WindowsSessionCandidate c) {
  final user = c.username?.split(r'\').last;
  if (c.kind == WindowsSessionKind.console && c.username == null) return l.winSessionConsoleLogin;
  final kind = c.kind == WindowsSessionKind.console ? l.winSessionConsole : l.winSessionRdp;
  return user == null || user.isEmpty ? kind : l.winSessionLabel(kind, user);
}

/// The small label of the toolbar that says which Windows session is on. It is
/// there only while that is a remote desktop, not the console; nothing says so
/// about the usual case. Where another session can be chosen it is a button,
/// which opens the display menu that lists them.
class WindowsSessionChip extends StatelessWidget {
  const WindowsSessionChip({super.key, required this.live, this.onPressed});

  final WindowsSessionsLive live;

  /// What pressing it does; null where there is nothing to switch to.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: live,
    builder: (context, _) {
      final current = live.current;
      if (current == null || !live.onRemoteDesktop) return const SizedBox.shrink();
      final l = context.l10n;
      final t = context.kd;
      final paused = live.disconnected;
      final tone = paused ? KdTone.warning : KdTone.accent;
      final fg = tone.foreground(t);
      final canSwitch = live.multiple && onPressed != null;
      final spoken = [
        windowsSessionLabel(l, current),
        if (paused) l.winSessionDisconnectedShort,
      ].join(' · ');
      return Padding(
        padding: const EdgeInsetsDirectional.only(end: 4),
        child: Tooltip(
          message: '$spoken\n${canSwitch ? l.winSessionBadgeTipSwitch : l.winSessionBadgeTip}',
          child: Semantics(
            button: canSwitch,
            label: spoken,
            excludeSemantics: true,
            onTap: canSwitch ? onPressed : null,
            child: Material(
              key: const ValueKey('windows-session-chip'),
              color: tone.background(t),
              shape: const StadiumBorder(),
              child: InkWell(
                customBorder: const StadiumBorder(),
                onTap: canSwitch ? onPressed : null,
                mouseCursor: canSwitch ? SystemMouseCursors.click : SystemMouseCursors.basic,
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(9, 0, 8, 0),
                  child: SizedBox(
                    height: 26,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(paused ? Icons.pause_circle_outline_rounded : _icon(current), size: 14, color: fg),
                        const SizedBox(width: 6),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 190),
                          child: Text(
                            windowsSessionShortLabel(l, current),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.labelMedium!.copyWith(color: fg),
                          ),
                        ),
                        if (canSwitch) ...[
                          const SizedBox(width: 2),
                          Icon(Icons.unfold_more_rounded, size: 14, color: fg),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// The "Windows session" section at the top of the display menu: the console
/// and the remote desktops of the other computer, the one that is on ticked.
/// One that has disconnected is greyed out and says why. It is there only while
/// there is more than one to choose from.
///
/// [onChoose] is called with the session that was picked; the menu closes.
List<Widget> windowsSessionMenuEntries(
  BuildContext context,
  WindowsSessionsLive live, {
  required ValueChanged<WindowsSessionCandidate> onChoose,
}) {
  if (!live.multiple) return const [];
  final l = context.l10n;
  final t = context.kd;
  final text = Theme.of(context).textTheme;
  final locked = live.selecting != null;
  return [
    Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
      child: Text(
        l.winSessionSection,
        key: const ValueKey('windows-session-section'),
        style: text.labelMedium!.copyWith(color: t.textTertiary, fontWeight: FontWeight.w600),
      ),
    ),
    for (final c in live.candidates)
      _SessionMenuRow(
        candidate: c,
        current: c.key == live.current?.key,
        switching: c.key == live.selecting?.key,
        locked: locked,
        onChoose: onChoose,
      ),
  ];
}

class _SessionMenuRow extends StatelessWidget {
  const _SessionMenuRow({
    required this.candidate,
    required this.current,
    required this.switching,
    required this.locked,
    required this.onChoose,
  });

  final WindowsSessionCandidate candidate;
  final bool current;
  final bool switching;

  /// A choice is on its way; no other can be made meanwhile.
  final bool locked;
  final ValueChanged<WindowsSessionCandidate> onChoose;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final selectable = candidate.selectable;
    final enabled = selectable && !locked;
    final item = MenuItemButton(
      key: ValueKey('windows-session-item-${candidate.id}'),
      leadingIcon: switching
          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
          : SizedBox(width: 18, child: current ? const Icon(Icons.check_rounded, size: 18) : null),
      onPressed: enabled ? () => onChoose(candidate) : null,
      style: selectable
          ? null
          : ButtonStyle(
              foregroundColor: WidgetStatePropertyAll(t.textTertiary),
              iconColor: WidgetStatePropertyAll(t.textTertiary),
            ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 300),
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: selectable ? 0 : 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Level with the first line, also where there is a second.
              Padding(padding: const EdgeInsets.only(top: 3), child: Icon(_icon(candidate), size: 16)),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      windowsSessionLabel(l, candidate),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (!selectable)
                      Text(
                        l.winSessionMenuWhy,
                        key: ValueKey('windows-session-why-${candidate.id}'),
                        style: text.bodySmall!.copyWith(color: t.textTertiary),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Semantics(selected: current, child: item);
  }
}

IconData _icon(WindowsSessionCandidate c) => c.kind == WindowsSessionKind.rdp
    ? Icons.cast_connected_rounded
    : c.username == null
    ? Icons.lock_outline_rounded
    : Icons.desktop_windows_outlined;

/// The notice under the toolbar about the selected session: the person of a
/// remote desktop has disconnected and the picture is paused, or its desktop is
/// being made ready. It goes away by itself once the picture is back.
class WindowsSessionNotice extends StatelessWidget {
  const WindowsSessionNotice({super.key, required this.live});

  final WindowsSessionsLive live;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: live,
    builder: (context, _) {
      Widget? card;
      if (live.noticeShown) {
        card = _NoticeCard(
          key: ValueKey('session-windows-notice-${live.phase.name}'),
          paused: live.disconnected,
        );
      }
      return SessionNoticeSwitcher(child: card);
    },
  );
}

class _NoticeCard extends StatelessWidget {
  const _NoticeCard({super.key, required this.paused});

  final bool paused;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final tone = paused ? KdTone.warning : KdTone.accent;
    final color = tone.foreground(t);
    final line = paused ? l.winSessionNoticeDisconnected : l.winSessionNoticePreparing;
    return Semantics(
      container: true,
      liveRegion: true,
      label: paused ? '$line ${l.winSessionNoticeDisconnectedHint}' : line,
      child: SessionNoticeCard(
        tone: tone,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 18,
                height: 18,
                child: paused
                    ? Icon(Icons.pause_circle_outline_rounded, size: 18, color: color)
                    : CircularProgressIndicator(strokeWidth: 2.2, color: color),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      line,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: text.labelLarge,
                    ),
                    if (paused)
                      Text(
                        l.winSessionNoticeDisconnectedHint,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall!.copyWith(color: t.textSecondary),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
            ],
          ),
        ),
      ),
    );
  }
}

/// The list of Windows sessions over the picture, for the first choice, which
/// has no picture behind it yet. The ones that are disconnected are listed,
/// greyed out, with the reason. Switching later is done from the display menu.
///
/// [onCancel] is what the person does to leave without choosing: to disconnect.
class WindowsSessionPicker extends StatelessWidget {
  const WindowsSessionPicker({
    super.key,
    required this.live,
    required this.peerName,
    required this.onCancel,
  });

  final WindowsSessionsLive live;
  final String peerName;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: live,
    builder: (context, _) {
      final l = context.l10n;
      final t = context.kd;
      final text = Theme.of(context).textTheme;
      final error = live.error;
      return Stack(
        fit: StackFit.expand,
        children: [
          // Nothing under the list takes a click while it is up.
          AbsorbPointer(child: ColoredBox(color: t.scrim)),
          Center(
            child: Semantics(
              container: true,
              explicitChildNodes: true,
              scopesRoute: true,
              namesRoute: true,
              label: l.winSessionPickerTitle,
              child: Container(
                key: const ValueKey('windows-session-picker'),
                constraints: const BoxConstraints(maxWidth: 460, maxHeight: 560),
                margin: const EdgeInsets.all(KdTokens.s16),
                decoration: BoxDecoration(
                  color: t.surfaceRaised,
                  borderRadius: BorderRadius.circular(KdTokens.rDialog),
                  border: Border.all(color: t.outline),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: t.isDark ? 0.5 : 0.2),
                      blurRadius: 28,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        KdTokens.s20,
                        KdTokens.s20,
                        KdTokens.s20,
                        KdTokens.s8,
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: t.accentSoft,
                              borderRadius: BorderRadius.circular(KdTokens.rControl),
                            ),
                            child: Icon(Icons.switch_account_outlined, size: 20, color: t.accent),
                          ),
                          const SizedBox(width: KdTokens.s12),
                          Expanded(
                            child: Text(
                              l.winSessionPickerTitle,
                              key: const ValueKey('windows-session-picker-title'),
                              style: text.titleLarge,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        KdTokens.s20,
                        0,
                        KdTokens.s20,
                        KdTokens.s12,
                      ),
                      child: Text(
                        l.winSessionPickerIntro(peerName),
                        style: text.bodyMedium!.copyWith(color: t.textSecondary),
                      ),
                    ),
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.fromLTRB(
                          KdTokens.s20,
                          0,
                          KdTokens.s20,
                          KdTokens.s8,
                        ),
                        children: [
                          for (final candidate in live.candidates) ...[
                            _CandidateTile(
                              candidate: candidate,
                              current: candidate.key == live.current?.key,
                              switching: candidate.key == live.selecting?.key,
                              locked: live.selecting != null,
                              onTap: () => unawaited(live.select(candidate)),
                            ),
                            const SizedBox(height: KdTokens.s8),
                          ],
                          if (error != null)
                            Padding(
                              padding: const EdgeInsets.only(bottom: KdTokens.s8),
                              child: KdBanner(
                                key: const ValueKey('windows-session-error'),
                                tone: KdTone.danger,
                                title: windowsSessionErrorText(l, error),
                              ),
                            ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        KdTokens.s20,
                        KdTokens.s4,
                        KdTokens.s20,
                        KdTokens.s16,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          OutlinedButton(
                            key: const ValueKey('windows-session-disconnect'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: t.danger,
                              side: BorderSide(color: t.danger.withValues(alpha: 0.55)),
                            ),
                            onPressed: onCancel,
                            child: Text(l.actionDisconnect),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}

class _CandidateTile extends StatelessWidget {
  const _CandidateTile({
    required this.candidate,
    required this.current,
    required this.switching,
    required this.locked,
    required this.onTap,
  });

  final WindowsSessionCandidate candidate;
  final bool current;
  final bool switching;

  /// A choice is on its way; no other can be made meanwhile.
  final bool locked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final selectable = candidate.selectable;
    final title = windowsSessionLabel(l, candidate);
    final time = candidate.logonTime;
    final facts = <String>[
      selectable ? l.winSessionStatusActive : l.winSessionStatusDisconnected,
      if (time != null)
        l.winSessionLoggedOn(DateFormat('yyyy-MM-dd HH:mm').format(time.toLocal()))
      else if (candidate.username == null)
        l.winSessionNobody,
    ];
    final enabled = selectable && !locked;
    final fg = selectable ? t.textPrimary : t.textTertiary;
    final tile = Material(
      color: current ? t.accentSoft : t.surfaceSunken,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        side: BorderSide(color: current ? t.accent.withValues(alpha: 0.45) : t.outline),
      ),
      child: InkWell(
        key: ValueKey('windows-session-${candidate.id}'),
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        onTap: enabled ? onTap : null,
        mouseCursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12, vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: selectable ? t.accentSoft : t.surface,
                  borderRadius: BorderRadius.circular(KdTokens.rControl),
                ),
                child: Icon(_icon(candidate), size: 20, color: selectable ? t.accent : fg),
              ),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleSmall!.copyWith(color: fg),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        KdStatusDot(tone: selectable ? KdTone.success : KdTone.neutral, size: 7),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            facts.join(' · '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodySmall!.copyWith(color: t.textSecondary),
                          ),
                        ),
                      ],
                    ),
                    if (!selectable) ...[
                      const SizedBox(height: 4),
                      Text(
                        l.winSessionDisconnectedWhy,
                        key: ValueKey('windows-session-why-${candidate.id}'),
                        style: text.bodySmall!.copyWith(color: t.textTertiary),
                      ),
                    ],
                  ],
                ),
              ),
              if (switching)
                const Padding(
                  padding: EdgeInsets.only(left: KdTokens.s8, top: 8),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else if (current)
                Padding(
                  padding: const EdgeInsets.only(left: KdTokens.s8, top: 8),
                  child: Text(
                    l.winSessionCurrent,
                    style: text.labelMedium!.copyWith(color: t.accent),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    return MergeSemantics(
      child: Semantics(selected: current, enabled: enabled, child: tile),
    );
  }
}
