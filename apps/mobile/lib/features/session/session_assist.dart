import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../collab/session_collab.dart';
import 'session_live.dart';

/// Words for a failed assistance call.
String assistErrorText(AppLocalizations l, Object error) {
  if (error is KdError) {
    switch (error.code) {
      case 'unsupported':
        return l.sessionAssistUnsupported;
      case KdErrorCode.permissionDenied || KdErrorCode.rejected:
        return l.sessionAssistNotAllowed;
    }
  }
  return l.sessionAssistFailed;
}

/// One sentence about what the other side just switched, or null when the
/// grants did not change.
String? permissionChangeMessage(
  AppLocalizations l,
  Set<SessionPermission> before,
  Set<SessionPermission> after,
) {
  String names(Iterable<SessionPermission> items) =>
      items.map((p) => sessionPermissionLabel(l, p)).join(l.sessionAssistListSeparator);
  // Enum order keeps the list stable between runs.
  final off = [
    for (final p in SessionPermission.values)
      if (before.contains(p) && !after.contains(p)) p,
  ];
  final on = [
    for (final p in SessionPermission.values)
      if (!before.contains(p) && after.contains(p)) p,
  ];
  final parts = [
    if (off.isNotEmpty) l.sessionAssistPermsOff(names(off)),
    if (on.isNotEmpty) l.sessionAssistPermsOn(names(on)),
  ];
  return parts.isEmpty ? null : parts.join('\n');
}

/// Greys a row out and stops it from reacting.
class Dimmed extends StatelessWidget {
  const Dimmed({super.key, required this.dimmed, required this.child});

  final bool dimmed;
  final Widget child;

  @override
  Widget build(BuildContext context) => dimmed
      ? Opacity(
          opacity: 0.5,
          child: IgnorePointer(child: child),
        )
      : child;
}

/// Runs a power action. [confirmation] is what the computer said the action would
/// disconnect, when several people are connected.
typedef PowerRunner =
    Future<void> Function(
      RemotePowerAction action, {
      required bool reconnect,
      CollaborationPowerConfirmation? confirmation,
    });

/// Audio, privacy mode and power rows of the options sheet, shown only for
/// sessions with an assistance adapter.
class SessionAssistSection extends StatefulWidget {
  const SessionAssistSection({
    super.key,
    required this.session,
    required this.live,
    required this.onPower,
    this.collab,
  });

  final RemoteSession session;
  final SessionLive live;

  /// Runs a power action on the session page (it outlives the sheet).
  final PowerRunner onPower;

  /// The other people on the computer; while several are there, power actions are
  /// the operator's and say how many they would disconnect.
  final SessionCollab? collab;

  @override
  State<SessionAssistSection> createState() => _SessionAssistSectionState();
}

class _SessionAssistSectionState extends State<SessionAssistSection> {
  double? _dragVolume;
  String? _audioError;
  String? _privacyError;

  /// The lock option chosen while privacy mode is off; it is sent when the
  /// mode is switched on. While the mode is on, the session reports it.
  bool _pendingBlock = false;

  SessionAssistance get _assist => widget.live.assistance!;

  bool _lockOf(AssistanceState state) =>
      state.privacyEnabled ? state.privacyBlocksInput : _pendingBlock;

  Future<void> _setAudio({required bool enabled, double? volume}) async {
    setState(() => _audioError = null);
    try {
      await _assist.setAudio(enabled: enabled, volume: volume);
    } catch (e) {
      if (mounted) setState(() => _audioError = assistErrorText(context.l10n, e));
    }
  }

  /// Switches privacy mode, or (while it is on) changes the lock option.
  Future<void> _setPrivacy(bool enabled, {bool? block}) async {
    final state = widget.live.assistState;
    final lock = block ?? _lockOf(state);
    // Remember the choice for the next time the mode is switched on.
    setState(() {
      _privacyError = null;
      _pendingBlock = lock;
    });
    try {
      await _assist.setPrivacy(enabled: enabled, blockLocalInput: lock);
    } on KdError catch (e) {
      if (!mounted) return;
      final l = context.l10n;
      setState(
        () => _privacyError = e.code == 'unsupported'
            ? l.sessionAssistPrivacyUnsupported
            : assistErrorText(l, e),
      );
    }
  }

  /// With privacy mode on the option applies at once; otherwise it is only
  /// remembered until the mode is switched on.
  void _changeLock(AssistanceState state, bool lock) {
    if (state.privacyEnabled) {
      unawaited(_setPrivacy(true, block: lock));
    } else {
      setState(() => _pendingBlock = lock);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final live = widget.live;
    return ListenableBuilder(
      listenable: Listenable.merge([live.assist!, live.grants!, ?widget.collab]),
      builder: (context, _) {
        final state = live.assistState;
        final canAudio = live.allows(SessionPermission.audio);
        final canPrivacy = live.allows(SessionPermission.privacy);
        final allowed = live.allows(SessionPermission.restart);
        // With several people on the computer only the one operating may shut it down.
        final restricted = allowed && (widget.collab?.restrictsShared ?? false);
        final canPower = allowed && !restricted;
        final volume = _dragVolume ?? state.volume;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            KdSectionHeader(l.sessionAssistSection),
            KdListGroup(
              children: [
                Dimmed(
                  dimmed: !canAudio,
                  child: KdNavRow(
                    icon: state.audioEnabled ? Icons.volume_up_rounded : Icons.volume_off_rounded,
                    title: l.sessionAssistAudio,
                    subtitle: canAudio ? l.sessionAssistAudioHint : l.sessionAssistNotAllowed,
                    trailing: Switch(
                      value: state.audioEnabled,
                      onChanged: canAudio ? (v) => unawaited(_setAudio(enabled: v)) : null,
                    ),
                    onTap: canAudio
                        ? () => unawaited(_setAudio(enabled: !state.audioEnabled))
                        : null,
                  ),
                ),
                if (state.audioEnabled && canAudio)
                  _VolumeRow(
                    value: volume,
                    onChanged: (v) => setState(() => _dragVolume = v),
                    onChangeEnd: (v) {
                      setState(() => _dragVolume = null);
                      unawaited(_setAudio(enabled: true, volume: v));
                    },
                  ),
                if (_audioError != null) _ErrorNote(_audioError!),
                Dimmed(
                  dimmed: !canPrivacy,
                  child: KdNavRow(
                    icon: state.privacyEnabled ? Icons.shield_rounded : Icons.shield_outlined,
                    title: l.sessionAssistPrivacy,
                    subtitle: canPrivacy ? l.sessionAssistPrivacyHint : l.sessionAssistNotAllowed,
                    trailing: Switch(
                      value: state.privacyEnabled,
                      onChanged: canPrivacy ? (v) => unawaited(_setPrivacy(v)) : null,
                    ),
                    onTap: canPrivacy ? () => unawaited(_setPrivacy(!state.privacyEnabled)) : null,
                  ),
                ),
                if (canPrivacy)
                  KdNavRow(
                    minHeight: 56,
                    leading: Checkbox(
                      value: _lockOf(state),
                      onChanged: (v) => _changeLock(state, v ?? false),
                    ),
                    title: l.sessionAssistPrivacyBlock,
                    subtitle: l.sessionAssistPrivacyBlockHint,
                    trailing: const SizedBox.shrink(),
                    onTap: () => _changeLock(state, !_lockOf(state)),
                  ),
                if (_privacyError != null) _ErrorNote(_privacyError!),
                Dimmed(
                  dimmed: !canPower,
                  child: KdNavRow(
                    icon: Icons.restart_alt_rounded,
                    title: l.sessionAssistPower,
                    subtitle: restricted
                        ? l.collabSharedRestricted
                        : (canPower ? l.sessionAssistPowerHint : l.sessionAssistNotAllowed),
                    onTap: canPower
                        ? () => unawaited(
                            showPowerSheet(
                              context,
                              peerName: widget.session.peerName,
                              onPower: widget.onPower,
                              collab: widget.collab,
                            ),
                          )
                        : null,
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _VolumeRow extends StatelessWidget {
  const _VolumeRow({required this.value, required this.onChanged, required this.onChangeEnd});

  final double value;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s4, KdTokens.s16, KdTokens.s4),
      child: Row(
        children: [
          Icon(Icons.volume_mute_rounded, size: 20, color: t.textTertiary),
          Expanded(
            child: Slider(
              value: value.clamp(0.0, 1.0),
              label: l.sessionAssistVolumePercent((value * 100).round()),
              divisions: 20,
              semanticFormatterCallback: (v) => l.sessionAssistVolumePercent((v * 100).round()),
              onChanged: onChanged,
              onChangeEnd: onChangeEnd,
            ),
          ),
          SizedBox(
            width: 44,
            child: Text(
              l.sessionAssistVolumePercent((value * 100).round()),
              textAlign: TextAlign.end,
              style: text.bodyMedium!.copyWith(color: t.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorNote extends StatelessWidget {
  const _ErrorNote(this.message);

  final String message;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s8, KdTokens.s16, KdTokens.s8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline_rounded, size: 18, color: t.danger),
            const SizedBox(width: KdTokens.s8),
            Expanded(
              child: Text(
                message,
                style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.danger),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The three power actions; each asks once more before it runs.
Future<void> showPowerSheet(
  BuildContext context, {
  required String peerName,
  required PowerRunner onPower,
  SessionCollab? collab,
}) async {
  final l = context.l10n;
  final picked = await showKdSheet<RemotePowerAction>(
    context,
    title: l.sessionAssistPower,
    builder: (context) => ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
      children: [
        KdListGroup(
          children: [
            for (final action in RemotePowerAction.values)
              KdNavRow(
                icon: switch (action) {
                  RemotePowerAction.lock => Icons.lock_outline_rounded,
                  RemotePowerAction.logout => Icons.logout_rounded,
                  RemotePowerAction.restart => Icons.restart_alt_rounded,
                },
                tone: action == RemotePowerAction.restart ? KdTone.danger : KdTone.neutral,
                title: switch (action) {
                  RemotePowerAction.lock => l.sessionAssistLock,
                  RemotePowerAction.logout => l.sessionAssistLogout,
                  RemotePowerAction.restart => l.sessionAssistRestart,
                },
                onTap: () => Navigator.of(context).pop(action),
              ),
          ],
        ),
      ],
    ),
  );
  if (picked == null || !context.mounted) return;
  // With several people on the computer it first says how many the action would
  // disconnect, so that the question below can name them.
  CollaborationPowerConfirmation? confirmation;
  if (collab != null && collab.multi) {
    try {
      confirmation = await collab.preparePower(picked);
    } on Object catch (e) {
      if (!context.mounted) return;
      showKdToast(
        context,
        e is KdError && e.code == KdErrorCode.controlRequired
            ? l.collabSharedRestricted
            : assistErrorText(l, e),
        tone: KdTone.danger,
      );
      return;
    }
    if (!context.mounted) return;
  }
  final reconnect = await _confirmPower(
    context,
    picked,
    peerName,
    others: confirmation?.otherParticipants ?? 0,
  );
  if (reconnect == null) return;
  // Both sheets are gone before the action starts, so that the waiting
  // overlay of a restart is not hidden behind them.
  if (context.mounted) Navigator.of(context).pop();
  await onPower(picked, reconnect: reconnect, confirmation: confirmation);
}

/// The computer says that the people connected are not the ones the person was told of: the
/// number of controllers an action would disconnect changed after it was asked.
bool isPowerCountChanged(Object error) =>
    error is KdError && error.code == KdErrorCode.confirmationChanged;

/// Runs a power action the person confirmed while several people are on the computer. The
/// computer checks the number it was told once more; when that changed, the number is asked
/// for again and the person confirms again, saying so, and a restart keeps the choice of
/// reconnecting they made. Completes with whether the restart reconnects, or null when the
/// action did not go out (the person cancelled the second question, or control moved on). Any
/// other failure is thrown to the caller.
Future<bool?> runConfirmedPower(
  BuildContext context, {
  required SessionCollab collab,
  required RemotePowerAction action,
  required bool reconnect,
  required CollaborationPowerConfirmation confirmation,
  required String peerName,
}) async {
  var current = confirmation;
  var again = reconnect;
  while (true) {
    try {
      final reconnects = again && action == RemotePowerAction.restart;
      await collab.confirmPower(current, reconnect: reconnects);
      return reconnects;
    } on Object catch (e) {
      if (!isPowerCountChanged(e) || !context.mounted) rethrow;
    }
    try {
      current = await collab.preparePower(action);
    } on KdError catch (e) {
      if (e.code != KdErrorCode.controlRequired) rethrow;
      if (context.mounted) {
        showKdToast(context, context.l10n.collabSharedRestricted, tone: KdTone.danger);
      }
      return null;
    }
    if (!context.mounted) return null;
    final answer = await _confirmPower(
      context,
      action,
      peerName,
      others: current.otherParticipants,
      countChanged: true,
      reconnect: again,
    );
    if (answer == null) return null;
    again = answer;
  }
}

/// Asks before [action] runs. Completes with whether to reconnect after a
/// restart (always false for the other actions), or null when cancelled.
/// [countChanged] says that the number of people was asked for again because it changed;
/// [reconnect] is the choice the reconnect box starts with.
Future<bool?> _confirmPower(
  BuildContext context,
  RemotePowerAction action,
  String peerName, {
  int others = 0,
  bool countChanged = false,
  bool reconnect = true,
}) {
  final l = context.l10n;
  final (title, body, label) = switch (action) {
    RemotePowerAction.lock => (
      l.sessionAssistConfirmLockTitle(peerName),
      l.sessionAssistConfirmLockBody,
      l.sessionAssistLock,
    ),
    RemotePowerAction.logout => (
      l.sessionAssistConfirmLogoutTitle(peerName),
      l.sessionAssistConfirmLogoutBody,
      l.sessionAssistLogout,
    ),
    RemotePowerAction.restart => (
      l.sessionAssistConfirmRestartTitle(peerName),
      l.sessionAssistConfirmRestartBody,
      l.sessionAssistRestart,
    ),
  };
  return showKdSheet<bool>(
    context,
    title: title,
    builder: (context) => _ConfirmPowerBody(
      body: body,
      confirmLabel: label,
      askReconnect: action == RemotePowerAction.restart,
      others: others,
      countChanged: countChanged,
      reconnect: reconnect,
    ),
  );
}

class _ConfirmPowerBody extends StatefulWidget {
  const _ConfirmPowerBody({
    required this.body,
    required this.confirmLabel,
    required this.askReconnect,
    this.others = 0,
    this.countChanged = false,
    this.reconnect = true,
  });

  final String body;
  final String confirmLabel;
  final bool askReconnect;

  /// The number of people was asked for again because it changed: the box says so above
  /// the number.
  final bool countChanged;

  /// Whether the reconnect box starts ticked.
  final bool reconnect;

  /// How many other people the action disconnects; said under the question when
  /// there are any.
  final int others;

  @override
  State<_ConfirmPowerBody> createState() => _ConfirmPowerBodyState();
}

class _ConfirmPowerBodyState extends State<_ConfirmPowerBody> {
  late bool _reconnect = widget.reconnect;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    // Scrolls where the sheet is too short for it: a small screen, large text.
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.body,
            style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
          ),
          if (widget.others > 0 || widget.countChanged) ...[
            const SizedBox(height: KdTokens.s12),
            Semantics(
              liveRegion: true,
              child: Container(
                key: widget.others > 0
                    ? const ValueKey('collab-power-others')
                    : const ValueKey('collab-power-changed-only'),
                padding: const EdgeInsets.all(KdTokens.s12),
                decoration: BoxDecoration(
                  color: t.warningSoft,
                  borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.countChanged)
                      Row(
                        key: const ValueKey('collab-power-changed'),
                        children: [
                          Icon(Icons.info_outline_rounded, size: 20, color: t.warning),
                          const SizedBox(width: KdTokens.s12),
                          Expanded(
                            child: Text(
                              l.powerCountChanged,
                              style: Theme.of(context).textTheme.labelLarge!.copyWith(
                                color: t.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    if (widget.countChanged && widget.others > 0)
                      const SizedBox(height: KdTokens.s8),
                    if (widget.others > 0)
                      Row(
                        children: [
                          Icon(Icons.group_off_outlined, size: 20, color: t.warning),
                          const SizedBox(width: KdTokens.s12),
                          Expanded(
                            child: Text(
                              l.collabPowerOthers(widget.others),
                              style: Theme.of(context).textTheme.labelLarge!.copyWith(
                                color: t.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ],
          if (widget.askReconnect) ...[
            const SizedBox(height: KdTokens.s12),
            KdListGroup(
              children: [
                KdNavRow(
                  leading: Checkbox(
                    value: _reconnect,
                    onChanged: (v) => setState(() => _reconnect = v ?? false),
                  ),
                  title: l.sessionAssistReconnect,
                  subtitle: l.sessionAssistReconnectHint,
                  trailing: const SizedBox.shrink(),
                  onTap: () => setState(() => _reconnect = !_reconnect),
                ),
              ],
            ),
          ],
          const SizedBox(height: KdTokens.s20),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: t.danger,
              foregroundColor: t.isDark ? const Color(0xFF2A0A12) : Colors.white,
            ),
            onPressed: () => Navigator.of(context).pop(widget.askReconnect ? _reconnect : false),
            child: Text(widget.confirmLabel),
          ),
          const SizedBox(height: KdTokens.s8),
          OutlinedButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l.actionCancel),
          ),
        ],
      ),
    );
  }
}
