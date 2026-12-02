import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../collab/collab_avatar.dart';
import '../collab/collab_labels.dart';
import '../collab/collab_palette.dart';
import '../collab/collab_sheet.dart' show RoleChip;

/// Who is connected to this phone, once there are two or more of them: who has
/// the control, and the buttons to hand it over, take it back or unlock it. One
/// controller alone has no list here, as before.
class HostControllersCard extends StatefulWidget {
  const HostControllersCard({super.key, this.access});

  /// The collaboration of the running client when null.
  final HostCollaborationAccess? access;

  @override
  State<HostControllersCard> createState() => _HostControllersCardState();
}

class _HostControllersCardState extends State<HostControllersCard> {
  StreamSubscription<List<HostCollaborationDesktop>>? _sub;
  List<HostCollaborationDesktop> _desktops = const [];
  bool _busy = false;
  bool _failed = false;

  HostCollaborationAccess? get _access =>
      widget.access ?? KubeDeskClient.instance.hostCollaboration;

  @override
  void initState() {
    super.initState();
    final access = _access;
    if (access == null) return;
    _desktops = access.desktops;
    _sub = access.changes.listen((list) {
      if (mounted) setState(() => _desktops = list);
    });
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  Future<void> _do(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await action();
    } on Object {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final access = _access;
    if (access == null) return const SizedBox.shrink();
    final shown = [
      for (final desktop in _desktops)
        if (_controllers(desktop).length >= 2) desktop,
    ];
    if (shown.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: KdTokens.s12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final desktop in shown)
            _DesktopCard(
              desktop: desktop,
              busy: _busy,
              failed: _failed,
              onReclaim: () => _do(() => access.reclaim(desktop.id)),
              onUnlock: () => _do(() => access.unlock(desktop.id)),
              onTransfer: (id) => _do(() => access.transfer(desktop.id, id)),
            ),
        ],
      ),
    );
  }
}

List<CollaborationParticipant> _controllers(HostCollaborationDesktop desktop) => [
  for (final p in desktop.state.participants)
    if (p.kind != CollaborationParticipantKind.local) p,
];

class _DesktopCard extends StatelessWidget {
  const _DesktopCard({
    required this.desktop,
    required this.busy,
    required this.failed,
    required this.onReclaim,
    required this.onUnlock,
    required this.onTransfer,
  });

  final HostCollaborationDesktop desktop;
  final bool busy;
  final bool failed;
  final VoidCallback onReclaim;
  final VoidCallback onUnlock;
  final ValueChanged<int> onTransfer;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final state = desktop.state;
    final people = _controllers(desktop);
    final holder = state.participants.where((p) => p.id == state.holderId).firstOrNull;
    final localActive = state.mode == CollaborationMode.local;
    final locked = state.mode == CollaborationMode.locked;
    final String status;
    if (localActive) {
      status = l.collabHostStatusLocalSelf;
    } else if (holder == null || state.mode == CollaborationMode.idle) {
      status = l.collabHostStatusIdle;
    } else if (locked) {
      status = l.collabStatusLocked(participantName(l, holder));
    } else {
      status = l.collabStatusOperating(participantName(l, holder));
    }
    return KdCard(
      key: ValueKey('host-controllers-${desktop.id}'),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              KdTokens.s16,
              KdTokens.s16,
              KdTokens.s16,
              KdTokens.s8,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(l.collabHostTitle, style: text.titleMedium),
                  ),
                ),
                Text(
                  '${people.length}',
                  style: text.titleMedium!.copyWith(color: t.textTertiary),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s12),
            child: _StatusLine(
              key: const ValueKey('host-controllers-status'),
              text: status,
              icon: localActive
                  ? Icons.phone_android_rounded
                  : locked
                  ? Icons.lock_rounded
                  : holder == null
                  ? Icons.pan_tool_alt_outlined
                  : Icons.mouse_rounded,
              color: holder == null || localActive
                  ? null
                  : ParticipantLook.of(holder, t.brightness).fill,
            ),
          ),
          for (final person in people) ...[
            Divider(height: 1, indent: KdTokens.s16, color: t.outline),
            _ControllerRow(
              person: person,
              holderId: state.holderId,
              locked: locked,
              localActive: localActive,
              busy: busy,
              onReclaim: onReclaim,
              onUnlock: onUnlock,
              onTransfer: () => onTransfer(person.id),
            ),
          ],
          if (failed)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                KdTokens.s16,
                KdTokens.s4,
                KdTokens.s16,
                KdTokens.s12,
              ),
              child: Text(
                l.collabFailed,
                style: text.bodySmall!.copyWith(color: t.danger),
              ),
            ),
        ],
      ),
    );
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({super.key, required this.text, required this.icon, this.color});

  final String text;
  final IconData icon;

  /// The colour of the person it is about; neutral without.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12, vertical: KdTokens.s12),
        decoration: BoxDecoration(
          color: t.surfaceSunken,
          borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: color ?? t.textSecondary),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Text(
                text,
                style: Theme.of(context).textTheme.labelLarge!.copyWith(color: t.textPrimary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ControllerRow extends StatelessWidget {
  const _ControllerRow({
    required this.person,
    required this.holderId,
    required this.locked,
    required this.localActive,
    required this.busy,
    required this.onReclaim,
    required this.onUnlock,
    required this.onTransfer,
  });

  final CollaborationParticipant person;
  final int? holderId;
  final bool locked;
  final bool localActive;
  final bool busy;
  final VoidCallback onReclaim;
  final VoidCallback onUnlock;
  final VoidCallback onTransfer;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final name = participantName(l, person);
    final isHolder = !localActive && holderId == person.id;
    final role = isHolder
        ? (locked ? CollabRole.locked : CollabRole.operating)
        : !person.canInput
        ? CollabRole.viewOnly
        : person.kind == CollaborationParticipantKind.agent
        ? CollabRole.agent
        : CollabRole.viewing;
    final canHandOver = !isHolder && person.canInput;
    return Semantics(
      container: true,
      label: '$name, ${collabPlatformName(l, person.platform)}, ${roleLabel(l, role)}',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Row(
                children: [
                  ParticipantAvatar(
                    participant: person,
                    size: 36,
                    operating: isHolder,
                    locked: isHolder && locked,
                    gap: t.surface,
                  ),
                  const SizedBox(width: KdTokens.s8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodyLarge!.copyWith(
                            fontWeight: FontWeight.w600,
                            color: t.textPrimary,
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Row(
                            children: [
                              Icon(
                                collabPlatformIcon(person.platform),
                                size: 14,
                                color: t.textTertiary,
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  collabPlatformName(l, person.platform),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: text.bodySmall!.copyWith(color: t.textTertiary),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: KdTokens.s8),
                  RoleChip(person: person, role: role),
                ],
              ),
            ),
            if (isHolder || canHandOver)
              Padding(
                padding: const EdgeInsets.only(top: KdTokens.s4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (isHolder && locked) ...[
                      OutlinedButton(
                        key: ValueKey('host-unlock-${person.id}'),
                        onPressed: busy ? null : onUnlock,
                        style: _compact,
                        child: Semantics(
                          label: l.collabHostUnlockFor(name),
                          excludeSemantics: true,
                          child: Text(l.collabHostUnlock),
                        ),
                      ),
                      const SizedBox(width: KdTokens.s8),
                    ],
                    if (isHolder)
                      OutlinedButton(
                        key: ValueKey('host-reclaim-${person.id}'),
                        onPressed: busy ? null : onReclaim,
                        style: _compact,
                        child: Semantics(
                          label: l.collabHostReclaimFor(name),
                          excludeSemantics: true,
                          child: Text(l.collabHostReclaim),
                        ),
                      )
                    else
                      OutlinedButton(
                        key: ValueKey('host-transfer-${person.id}'),
                        onPressed: busy ? null : onTransfer,
                        style: _compact,
                        child: Semantics(
                          label: l.collabHostTransferFor(name),
                          excludeSemantics: true,
                          child: Text(l.collabHostTransfer),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  static final ButtonStyle _compact = OutlinedButton.styleFrom(
    minimumSize: const Size(72, kdMinTouchTarget),
    padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16),
  );
}
