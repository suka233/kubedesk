import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../../l10n/l10n.dart';
import '../../home/home_styles.dart' show Reveal;
import 'kvm_banners.dart';
import 'kvm_hub.dart';
import 'kvm_layout_editor.dart';
import 'kvm_members.dart';
import 'kvm_settings.dart';
import 'kvm_widgets.dart';

/// The body of the keyboard and mouse card of the Nearby devices page: the main switch and what
/// state sharing is in, the system permissions it needs, the devices of the group and the ones
/// that could be invited, how their screens are arranged, and the settings.
class KvmCard extends StatefulWidget {
  const KvmCard({super.key, this.hub, this.settingsOpen = false});

  /// The state of sharing; the running client's when null.
  final KvmHub? hub;

  /// Opens the settings at once (pictures and tests).
  final bool settingsOpen;

  @override
  State<KvmCard> createState() => _KvmCardState();
}

class _KvmCardState extends State<KvmCard> {
  late final KvmHub _hub = widget.hub ?? KvmHub.current;
  Object? _error;
  bool _switching = false;
  final Set<String> _invited = {};

  void _clearError() {
    _hub.incomingError = null;
    setState(() => _error = null);
  }

  /// Runs a call to the core; why it failed is shown at the top of the card.
  Future<void> _run(Future<void> Function() action) async {
    _clearError();
    try {
      await action();
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  Future<void> _setEnabled(bool on) async {
    if (_switching) return;
    setState(() => _switching = true);
    await _run(() => _hub.kvm.setEnabled(on));
    if (mounted) setState(() => _switching = false);
  }

  Future<void> _invite(String deviceId) async {
    _hub.incomingError = null;
    setState(() {
      _invited.add(deviceId);
      _error = null;
    });
    try {
      await _hub.kvm.invite(deviceId);
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _invited.remove(deviceId);
          _error = error;
        });
      }
    }
  }

  Future<bool> _confirm({
    required String title,
    required String body,
    required String action,
  }) async {
    final l = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => KdDialog(
        title: title,
        icon: Icons.warning_amber_rounded,
        tone: KdTone.warning,
        maxWidth: 440,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l.actionCancel),
          ),
          FilledButton(
            key: const ValueKey('kvm-confirm'),
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(action),
          ),
        ],
        child: Text(
          body,
          style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: context.kd.textSecondary),
        ),
      ),
    );
    return ok ?? false;
  }

  Future<void> _remove(KvmMember member) async {
    final l = context.l10n;
    final ok = await _confirm(
      title: l.kvmRemoveConfirmTitle(member.name),
      body: l.kvmRemoveConfirmBody(member.name),
      action: l.kvmRemoveConfirm,
    );
    if (ok && mounted) await _run(() => _hub.kvm.removeMember(member.deviceId));
  }

  Future<void> _leave() async {
    final l = context.l10n;
    final ok = await _confirm(
      title: l.kvmLeaveConfirmTitle,
      body: l.kvmLeaveConfirmBody,
      action: l.kvmLeave,
    );
    if (ok && mounted) await _run(_hub.kvm.leaveGroup);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return ListenableBuilder(
      listenable: _hub,
      builder: (context, _) {
        final state = _hub.state;
        final error = _hub.incomingError ?? _error;
        // Invitations that have been answered are not waiting any more.
        _invited.removeWhere((id) => !_hub.candidates.any((c) => c.deviceId == id));
        final members = state.members;
        final self = _hub.local;
        final peer = _hub.peer;
        final peerName = peer?.name ?? l.kvmPeerUnknown;
        final status = switch (state.role) {
          KvmRole.idle => (l.kvmStatusIdle, KdTone.neutral, false),
          KvmRole.sending => (l.kvmStatusSending(peerName), KdTone.accent, true),
          KvmRole.receiving => (l.kvmStatusReceiving(peerName), KdTone.warning, true),
        };
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            KvmSwitchTile(
              key: const ValueKey('kvm-master-tile'),
              switchKey: const ValueKey('kvm-master-switch'),
              title: l.kvmSwitchTitle,
              body: l.kvmSwitchBody,
              value: state.enabled,
              onChanged: _switching ? null : (on) => unawaited(_setEnabled(on)),
              footer: state.enabled
                  ? Align(
                      alignment: Alignment.centerLeft,
                      child: KdStatusPill(
                        key: const ValueKey('kvm-status'),
                        label: status.$1,
                        tone: status.$2,
                        pulse: status.$3,
                      ),
                    )
                  : null,
            ),
            Reveal(
              show: error != null,
              child: Padding(
                padding: const EdgeInsets.only(top: KdTokens.s12),
                child: error == null
                    ? const SizedBox.shrink()
                    : KvmErrorNote(error: error, onDismiss: _clearError),
              ),
            ),
            Reveal(
              show: !state.enabled,
              child: Padding(
                padding: const EdgeInsets.only(top: KdTokens.s12),
                child: Row(
                  key: const ValueKey('kvm-off-note'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(Icons.visibility_off_outlined, size: 15, color: t.textTertiary),
                    ),
                    const SizedBox(width: KdTokens.s8),
                    Expanded(
                      child: Text(
                        l.kvmOffNote,
                        style: Theme.of(
                          context,
                        ).textTheme.bodySmall!.copyWith(color: t.textTertiary),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Reveal(
              show: state.enabled,
              child: Padding(
                padding: const EdgeInsets.only(top: KdTokens.s16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (state.permission == KvmPermission.needAccessibility ||
                        state.permission == KvmPermission.needInputMonitoring ||
                        state.permission == KvmPermission.needBoth) ...[
                      KvmPermissionBanner(permission: state.permission),
                      const SizedBox(height: KdTokens.s12),
                    ],
                    if (state.secureInputActive) ...[
                      const KvmSecureInputBanner(),
                      const SizedBox(height: KdTokens.s12),
                    ],
                    if (!state.captureSupported) ...[
                      KdBanner(
                        key: const ValueKey('kvm-capture-only'),
                        tone: KdTone.neutral,
                        title: l.kvmCaptureOnlyTitle,
                        message: l.kvmCaptureOnlyBody,
                      ),
                      const SizedBox(height: KdTokens.s12),
                    ],
                    KvmMemberList(
                      hub: _hub,
                      onSwitch: (id) => _run(() => _hub.kvm.switchTo(id)),
                      onRemove: (member) => unawaited(_remove(member)),
                    ),
                    if (members.length >= 2) ...[
                      const SizedBox(height: KdTokens.s16),
                      KvmSectionTitle(l.kvmLayoutTitle),
                      Padding(
                        padding: const EdgeInsets.only(bottom: KdTokens.s8),
                        child: Text(
                          l.kvmLayoutBody,
                          style: Theme.of(
                            context,
                          ).textTheme.bodySmall!.copyWith(color: t.textSecondary),
                        ),
                      ),
                      KvmLayoutEditor(
                        members: members,
                        localId: self?.deviceId,
                        onCommit: _hub.kvm.setLayout,
                        onError: (error) => setState(() => _error = error),
                      ),
                    ],
                    const SizedBox(height: KdTokens.s16),
                    KvmCandidateList(hub: _hub, invited: _invited, onInvite: _invite),
                    const SizedBox(height: KdTokens.s12),
                    KvmSettingsSection(
                      hub: _hub,
                      run: _run,
                      onLeave: () => unawaited(_leave()),
                      initiallyOpen: widget.settingsOpen,
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
