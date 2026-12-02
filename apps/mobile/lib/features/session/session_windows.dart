import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'session_assist.dart';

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
  bool _pickerOpened = false;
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

  /// There is more than one to choose from: the options offer switching.
  bool get multiple => supported && candidates.length > 1;

  /// The connection is authenticated and waits for a choice.
  bool get choosing => phase == WindowsSessionPhase.choosing;

  /// The selected session is a remote desktop whose person has disconnected: the
  /// picture is paused until they come back.
  bool get disconnected => phase == WindowsSessionPhase.disconnected;

  /// The desktop of the selected session is being made ready (or reconnected).
  bool get preparing => phase == WindowsSessionPhase.unavailable;

  /// The list is up: for the first choice, or because the person asked to switch.
  bool get pickerShown => supported && (choosing || _pickerOpened);

  /// The one that is being switched to; null while none is.
  WindowsSessionCandidate? get selecting => _selecting;

  /// Why the latest choice did not work (a bridge error code); null while it did.
  String? get error => _error;

  /// A notice about the selected session is up.
  bool get noticeShown => supported && (disconnected || preparing);

  /// Opens the list to switch to another session.
  void openPicker() {
    if (!multiple || _pickerOpened) return;
    _pickerOpened = true;
    _error = null;
    _notify();
  }

  /// Closes the list that was opened to switch; the first choice cannot be
  /// closed, only the connection can.
  void closePicker() {
    if (!_pickerOpened) return;
    _pickerOpened = false;
    _error = null;
    _notify();
  }

  /// Switches to [candidate]. How the desktop follows shows in [phase]; an error
  /// stays in [error] and the list stays up.
  Future<void> select(WindowsSessionCandidate candidate) async {
    if (_selecting != null) return;
    if (current?.key == candidate.key && phase == WindowsSessionPhase.active) {
      closePicker();
      return;
    }
    _selecting = candidate;
    _error = null;
    _notify();
    try {
      await access.selectWindowsSession(candidate);
      _pickerOpened = false;
    } on KdError catch (e) {
      _error = e.code;
    } on Object {
      _error = 'failed';
    } finally {
      _selecting = null;
      _notify();
    }
  }

  void _onState(WindowsSessionsState next) {
    _state = next;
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

IconData _icon(WindowsSessionCandidate c) => c.kind == WindowsSessionKind.rdp
    ? Icons.cast_connected_rounded
    : c.username == null
    ? Icons.lock_outline_rounded
    : Icons.desktop_windows_outlined;

/// The row of the options sheet that switches to another Windows session. It is
/// there only while there is more than one to choose from.
class WindowsSessionRow extends StatelessWidget {
  const WindowsSessionRow({super.key, required this.live, required this.onTap});

  final WindowsSessionsLive live;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: live,
      builder: (context, _) {
        if (!live.multiple) return const SizedBox.shrink();
        final current = live.current;
        return Dimmed(
          dimmed: live.selecting != null,
          child: KdNavRow(
            key: const ValueKey('session-windows-entry'),
            icon: Icons.switch_account_outlined,
            title: l.winSessionMenuEntry,
            subtitle: current == null ? l.winSessionMenuEntryHint : windowsSessionLabel(l, current),
            onTap: onTap,
          ),
        );
      },
    );
  }
}

/// The pill at the top of the picture that says which Windows session is on.
class WindowsSessionPill extends StatelessWidget {
  const WindowsSessionPill({super.key, required this.live});

  final WindowsSessionsLive live;

  @override
  Widget build(BuildContext context) {
    final current = live.current;
    if (!live.supported || current == null) return const SizedBox.shrink();
    final l = context.l10n;
    final paused = live.disconnected;
    return KdStatusPill(
      key: const ValueKey('session-windows-badge'),
      label: [
        windowsSessionLabel(l, current),
        if (paused) l.winSessionDisconnectedShort,
      ].join(' · '),
      tone: paused ? KdTone.warning : KdTone.accent,
      icon: _icon(current),
    );
  }
}

/// The notice at the top of the picture about the selected session: the person
/// of a remote desktop has disconnected and the picture is paused, or its desktop
/// is being made ready. It goes away by itself once the picture is back.
class WindowsSessionNotice extends StatelessWidget {
  const WindowsSessionNotice({super.key, required this.live});

  final WindowsSessionsLive live;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: live,
    builder: (context, _) => AnimatedSwitcher(
      duration: KdTokens.medium,
      child: live.noticeShown
          ? Padding(
              key: ValueKey('session-windows-notice-${live.phase.name}'),
              padding: const EdgeInsets.only(top: KdTokens.s8),
              child: _NoticeCard(paused: live.disconnected),
            )
          : const SizedBox(key: ValueKey('session-windows-notice-none')),
    ),
  );
}

class _NoticeCard extends StatelessWidget {
  const _NoticeCard({required this.paused});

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
      child: Container(
        constraints: const BoxConstraints(maxWidth: 360),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: t.surfaceRaised.withValues(alpha: 0.96),
          borderRadius: BorderRadius.circular(KdTokens.rCard),
          border: Border.all(color: color.withValues(alpha: 0.45)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: SizedBox(
                width: 18,
                height: 18,
                child: paused
                    ? Icon(Icons.pause_circle_outline_rounded, size: 18, color: color)
                    : CircularProgressIndicator(strokeWidth: 2.2, color: color),
              ),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    line,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: text.labelLarge!.copyWith(color: t.textPrimary),
                  ),
                  if (paused)
                    Text(
                      l.winSessionNoticeDisconnectedHint,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall!.copyWith(color: t.textSecondary),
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

/// The list of Windows sessions over the picture: the first choice, which has no
/// picture behind it yet, or switching to another session later. The ones that
/// are disconnected are listed, greyed out, with the reason.
///
/// [onCancel] is what the person does to leave without choosing: for the first
/// choice that is to disconnect, for a switch it is to put the list away.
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
      final first = live.choosing && live.current == null;
      final error = live.error;
      return Stack(
        fit: StackFit.expand,
        children: [
          // Nothing under the list takes a touch while it is up.
          AbsorbPointer(child: ColoredBox(color: t.scrim)),
          Center(
            child: Semantics(
              container: true,
              explicitChildNodes: true,
              scopesRoute: true,
              namesRoute: true,
              label: first ? l.winSessionPickerTitle : l.winSessionPickerSwitchTitle,
              child: Container(
                key: const ValueKey('windows-session-picker'),
                constraints: const BoxConstraints(maxWidth: 420),
                margin: const EdgeInsets.all(KdTokens.s12),
                decoration: BoxDecoration(
                  color: t.surfaceRaised,
                  borderRadius: BorderRadius.circular(KdTokens.rDialog),
                  border: Border.all(color: t.outline),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        KdTokens.s16,
                        KdTokens.s16,
                        KdTokens.s16,
                        KdTokens.s4,
                      ),
                      child: Text(
                        first ? l.winSessionPickerTitle : l.winSessionPickerSwitchTitle,
                        key: const ValueKey('windows-session-picker-title'),
                        style: text.titleLarge,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        KdTokens.s16,
                        0,
                        KdTokens.s16,
                        KdTokens.s12,
                      ),
                      child: Text(
                        first
                            ? l.winSessionPickerIntro(peerName)
                            : l.winSessionPickerSwitchIntro(peerName),
                        style: text.bodyMedium!.copyWith(color: t.textSecondary),
                      ),
                    ),
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.fromLTRB(
                          KdTokens.s16,
                          0,
                          KdTokens.s16,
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
                        KdTokens.s16,
                        KdTokens.s4,
                        KdTokens.s16,
                        KdTokens.s12,
                      ),
                      child: first
                          ? OutlinedButton(
                              key: const ValueKey('windows-session-disconnect'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: t.danger,
                                side: BorderSide(color: t.danger.withValues(alpha: 0.55)),
                                minimumSize: const Size.fromHeight(46),
                              ),
                              onPressed: onCancel,
                              child: Text(l.actionDisconnect),
                            )
                          : OutlinedButton(
                              key: const ValueKey('windows-session-cancel'),
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size.fromHeight(46),
                              ),
                              onPressed: live.selecting == null ? onCancel : null,
                              child: Text(l.actionCancel),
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
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12, vertical: 12),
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
                            maxLines: 3,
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
