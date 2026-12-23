import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../../util/second_clock.dart';
import '../collaboration/participant_avatar.dart';
import '../collaboration/participant_style.dart';
import '../files/format_utils.dart';
import '../home/home_styles.dart';
import '../voice/voice_live.dart';
import 'host_admin_mode.dart';
import 'host_annotation.dart';
import 'host_app_view.dart';
import 'host_camera.dart';
import 'host_collaboration.dart';
import 'host_format.dart';
import 'host_live.dart';
import 'host_match_window.dart';
import 'host_permission_editor.dart';
import 'host_session_widgets.dart';
import 'host_virtual_display.dart';
import 'host_voice.dart';
import 'host_voice_group.dart';

/// Sessions in which somebody controls this computer, each with a
/// per-permission switch list. In administrator mode it also says so and offers
/// to end it, even when nobody is connected at the moment. Renders nothing
/// while there is no session and this computer is in normal mode.
class HostSessionsCard extends StatefulWidget {
  const HostSessionsCard({super.key, required this.gap});

  /// Space below the card, drawn only while the card shows something. The card
  /// sits above the device card, where somebody controlling this computer is
  /// seen first.
  final double gap;

  @override
  State<HostSessionsCard> createState() => _HostSessionsCardState();
}

class _HostSessionsCardState extends State<HostSessionsCard> {
  /// Interface-only state; the grants themselves come from the bridge.
  final Set<String> _expanded = {};
  bool _chatOpen = false;

  /// Applies the changes; sessions with one in flight wait for the answer.
  late final HostPermissionEditor _editor = HostPermissionEditor(_client);

  KubeDeskClient get _client => KubeDeskClient.instance;
  late final HostLive _live = HostLive.of(_client);
  late final HostVoice? _voice = HostVoice.of(_client);
  late final HostCamera? _camera = HostCamera.of(_client);
  late final HostCollaboration? _collaboration = HostCollaboration.of(_client);

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  VoiceLive? _callOf(HostSessionInfo info) {
    final voice = _voice;
    return voice != null && voice.callable(info) ? voice.liveOf(info.sessionId) : null;
  }

  Future<void> _toggle(HostSessionInfo s, SessionPermission p, bool on) async {
    final ok = await _editor.toggle(s, p, on);
    if (!ok && mounted) showKdToast(context, context.l10n.hostSessionsChangeFailed);
  }

  @override
  Widget build(BuildContext context) {
    final client = _client;
    return HostAdminModeBuilder(
      client: client,
      builder: (context, elevation, administrator) => StreamBuilder<List<HostSessionInfo>>(
        initialData: client.currentHostSessions,
        stream: client.hostSessions,
        builder: (context, snapshot) {
          final sessions = snapshot.data ?? const <HostSessionInfo>[];
          _expanded.removeWhere((id) => !sessions.any((s) => s.sessionId == id));
          final admin = administrator ? elevation : null;
          if (sessions.isEmpty && admin == null) return const SizedBox.shrink();
          return _card(context, client, sessions, admin);
        },
      ),
    );
  }

  Widget _card(
    BuildContext context,
    KubeDeskClient client,
    List<HostSessionInfo> sessions,
    WindowsElevationAccess? admin,
  ) {
    final l = context.l10n;
    final t = context.kd;
    final canEdit = _editor.canEdit;
    return Padding(
      padding: EdgeInsets.only(bottom: widget.gap),
      child: KdCard(
        padding: const EdgeInsets.fromLTRB(
          KdTokens.s20,
          KdTokens.s20,
          KdTokens.s20,
          KdTokens.s8,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (sessions.isNotEmpty)
              Row(
                children: [
                  // The header carries its own bottom padding; the dot shares it.
                  const Padding(
                    padding: EdgeInsets.only(bottom: KdTokens.s12),
                    child: KdStatusDot(tone: KdTone.warning, pulse: true, size: 9),
                  ),
                  const SizedBox(width: KdTokens.s8),
                  Expanded(child: KdSectionHeader(l.hostSessionsTitle.toUpperCase())),
                ],
              ),
            if (admin != null)
              Padding(
                padding: const EdgeInsets.only(bottom: KdTokens.s12),
                child: HostAdminModeNote(access: admin),
              ),
            // With several controllers: who has the mouse, above the list of them.
            if (_collaboration case final collaboration?)
              ListenableBuilder(
                listenable: collaboration,
                builder: (context, _) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final desktop in collaboration.shared)
                      Padding(
                        padding: const EdgeInsets.only(bottom: KdTokens.s12),
                        child: HostCollaborationLine(
                          key: ValueKey('host-card-collab-${desktop.id}'),
                          desktop: desktop,
                          framed: true,
                        ),
                      ),
                  ],
                ),
              ),
            // While several controllers talk, or one of them does with this computer
            // out of it: who is in the call, who talks, what can be done about it.
            if (_collaboration case final collaboration?)
              ListenableBuilder(
                listenable: Listenable.merge([collaboration, _voice]),
                builder: (context, _) {
                  final zones = HostVoiceZones.of(collaboration, _voice);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final desktop in zones.desktops)
                        Padding(
                          padding: const EdgeInsets.only(bottom: KdTokens.s12),
                          child: HostVoiceGroupZone(
                            key: ValueKey('host-card-voice-${desktop.id}'),
                            collaboration: collaboration,
                            desktop: desktop,
                          ),
                        ),
                    ],
                  );
                },
              ),
            // With several controllers there is one chat for all of them, above their
            // list; with one it stays on that controller's row.
            if (sessions.length > 1 && _live.chatSupported)
              Padding(
                padding: const EdgeInsets.only(bottom: KdTokens.s12),
                child: ListenableBuilder(
                  listenable: _live,
                  builder: (context, _) => HostGroupChatRow(
                    live: _live,
                    open: _chatOpen,
                    onToggle: () => setState(() => _chatOpen = !_chatOpen),
                  ),
                ),
              ),
            for (var i = 0; i < sessions.length; i++) ...[
              if (i > 0) Divider(height: 1, color: t.outline),
              ListenableBuilder(
                key: ValueKey(sessions[i].sessionId),
                listenable: Listenable.merge([_editor, _live, _voice, _camera, _collaboration]),
                builder: (context, _) => _SessionRow(
                  collaboration: _collaboration,
                  info: sessions[i],
                  live: _live,
                  call: _callOf(sessions[i]),
                  voiceCovered: HostVoiceZones.of(
                    _collaboration,
                    _voice,
                  ).covers(sessions[i].sessionId),
                  camera: _camera != null && _camera.isOn(sessions[i].sessionId) ? _camera : null,
                  annotation: client.hostAnnotation,
                  client: client,
                  expanded: _expanded.contains(sessions[i].sessionId),
                  chatOpen: _chatOpen && sessions.length == 1,
                  chatOnRow: sessions.length == 1,
                  busy: _editor.isBusy(sessions[i].sessionId),
                  canEdit: canEdit,
                  onToggleExpanded: () => setState(() {
                    final id = sessions[i].sessionId;
                    if (!_expanded.remove(id)) _expanded.add(id);
                  }),
                  onToggleChat: () => setState(() => _chatOpen = !_chatOpen),
                  onChanged: (p, on) => unawaited(_toggle(sessions[i], p, on)),
                  onDisconnect: () =>
                      unawaited(client.disconnectHostSession(sessions[i].sessionId)),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SessionRow extends StatelessWidget {
  const _SessionRow({
    required this.collaboration,
    required this.info,
    required this.live,
    required this.call,
    required this.voiceCovered,
    required this.camera,
    required this.annotation,
    required this.client,
    required this.expanded,
    required this.chatOpen,
    required this.chatOnRow,
    required this.busy,
    required this.canEdit,
    required this.onToggleExpanded,
    required this.onToggleChat,
    required this.onChanged,
    required this.onDisconnect,
  });

  /// Who controls this computer from where; null where the client has none.
  final HostCollaboration? collaboration;
  final HostSessionInfo info;
  final HostLive live;

  /// The voice call of this controller; null while it cannot be called.
  final VoiceLive? call;

  /// The box about the voice call of several controllers tells this one's call:
  /// the button to place it and the note about it give way.
  final bool voiceCovered;

  /// The camera hub while this controller sees the camera; null otherwise.
  final HostCamera? camera;

  /// The whiteboard actions of this computer; null where there are none.
  final HostAnnotationAccess? annotation;

  /// Where a virtual display of this session is removed.
  final KubeDeskClient client;
  final bool expanded;
  final bool chatOpen;

  /// The chat has its button here: this is the only controller.
  final bool chatOnRow;

  /// A change for this session is in flight.
  final bool busy;
  final bool canEdit;
  final VoidCallback onToggleExpanded;
  final VoidCallback onToggleChat;
  final void Function(SessionPermission permission, bool on) onChanged;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final open = expanded && canEdit;
    final name = hostControllerName(l, info);
    final hasChat = chatOnRow && live.chatSupported;
    final unread = live.unread;
    // While several controllers are connected each one has its colour and its role.
    final slot = collaboration?.slotOf(info.sessionId);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: KdTokens.s12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (slot != null)
                ParticipantAvatar(
                  key: ValueKey('host-card-avatar-${info.sessionId}'),
                  person: slot.person,
                  size: 30,
                  operating:
                      slot.desktop.state.holderId == slot.person.id &&
                      !slot.desktop.state.localOperating,
                  surface: t.surface,
                )
              else
                HostControllerIcon(info: info),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (slot != null)
                      // The role goes under the name where there is no room beside it.
                      LayoutBuilder(
                        builder: (context, box) => Wrap(
                          spacing: 8,
                          runSpacing: 2,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            ConstrainedBox(
                              constraints: BoxConstraints(maxWidth: box.maxWidth),
                              child: Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.titleSmall,
                              ),
                            ),
                            HostRoleChip(
                              key: ValueKey('host-card-role-${info.sessionId}'),
                              person: slot.person,
                              role: slot.desktop.state.roleOf(slot.person),
                            ),
                          ],
                        ),
                      )
                    else
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.titleSmall,
                      ),
                    Text(
                      info.controllerId,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: monoStyle(
                        context,
                        size: 12,
                        weight: FontWeight.w400,
                        color: t.textTertiary,
                      ),
                    ),
                  ],
                ),
              ),
              if (live.supported)
                // A fixed slot, so the name does not move when it lights up.
                SizedBox(
                  width: 24,
                  child: Center(
                    child: HostActivityPill(
                      live: live,
                      sessionIds: [info.sessionId],
                      compact: true,
                    ),
                  ),
                ),
              if (call case final call? when !voiceCovered) HostVoiceCallButton(live: call),
              if (hasChat)
                KdIconButton(
                  key: ValueKey('host-card-chat-${info.sessionId}'),
                  icon: chatOpen ? Icons.chat_bubble_rounded : Icons.chat_bubble_outline_rounded,
                  tooltip: chatOpen
                      ? l.hostChatClose
                      : (unread > 0 ? l.hostChatUnread(unread) : l.hostChatOpen(name)),
                  selected: chatOpen,
                  badge: unread > 0 && !chatOpen ? KdCountBadge(unread) : null,
                  onPressed: onToggleChat,
                ),
              if (canEdit)
                KdIconButton(
                  icon: open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                  tooltip: open ? l.hostSessionsHidePermissions : l.hostSessionsShowPermissions,
                  selected: open,
                  onPressed: onToggleExpanded,
                ),
            ],
          ),
          if (slot != null && collaboration != null) ...[
            const SizedBox(height: KdTokens.s8),
            HostRowActions(collaboration: collaboration!, slot: slot),
          ],
          const SizedBox(height: KdTokens.s8),
          // Who let it in and how it travels: a line of its own, so the
          // Disconnect button does not take its width.
          HostSessionSourceLine(info: info),
          const SizedBox(height: 2),
          HostSessionTrafficLine(info: info),
          if (info.workspaceAdjustment case final adjustment?) ...[
            const SizedBox(height: KdTokens.s4),
            HostWorkspaceNote(
              key: ValueKey('host-card-workspace-note-${info.sessionId}'),
              adjustment: adjustment,
            ),
          ],
          if (camera case final camera?) ...[
            const SizedBox(height: KdTokens.s8),
            HostCameraNote(camera: camera, info: info),
          ],
          if (info.virtualDisplay != null) ...[
            const SizedBox(height: KdTokens.s8),
            HostVirtualDisplayNote(client: client, info: info),
          ],
          if (info.matchedDisplay != null) ...[
            const SizedBox(height: KdTokens.s8),
            HostMatchWindowNote(client: client, info: info),
          ],
          if (info.appView != null) ...[
            const SizedBox(height: KdTokens.s8),
            HostAppViewNote(client: client, info: info),
          ],
          if (annotation case final annotation? when info.annotation?.active ?? false) ...[
            const SizedBox(height: KdTokens.s8),
            HostAnnotationNote(access: annotation, sessions: [info]),
          ],
          if (call case final call? when call.noticeShown || (call.active && !voiceCovered)) ...[
            const SizedBox(height: KdTokens.s8),
            HostVoiceNote(live: call, name: name),
          ],
          const SizedBox(height: 2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SecondTicker(
                      builder: (context, now) => Text(
                        l.hostSessionsSince(
                          formatClock(info.startedAt),
                          formatDuration(l, now.difference(info.startedAt)),
                        ),
                        key: ValueKey('host-card-since-${info.sessionId}'),
                        style: text.bodySmall!.copyWith(
                          color: t.textSecondary,
                          fontFeatures: KdTheme.tabularFigures,
                        ),
                      ),
                    ),
                    Text(
                      hostPermissionSummary(l, info),
                      style: text.bodySmall!.copyWith(color: t.textTertiary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: KdTokens.s8),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: t.danger,
                  side: BorderSide(color: t.danger.withValues(alpha: 0.55)),
                  minimumSize: const Size(0, 30),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
                onPressed: onDisconnect,
                child: Text(l.actionDisconnect),
              ),
            ],
          ),
          if (hasChat && chatOpen) ...[
            const SizedBox(height: KdTokens.s12),
            Container(
              key: ValueKey('host-card-chat-box-${info.sessionId}'),
              height: 260,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(KdTokens.rControl),
                border: Border.all(color: t.outline),
              ),
              child: HostChatArea(live: live, showGroupHeader: false),
            ),
          ],
          if (open) ...[
            const SizedBox(height: KdTokens.s12),
            Text(
              l.hostSessionsPermissionsHint,
              style: text.bodySmall!.copyWith(color: t.textTertiary),
            ),
            if (hostHasUnapprovedPermissions(info)) ...[
              const SizedBox(height: 4),
              Text(
                l.hostPanelOutsideNote,
                style: text.bodySmall!.copyWith(color: t.textTertiary),
              ),
            ],
            const SizedBox(height: KdTokens.s8),
            Semantics(
              container: true,
              label: name,
              child: Column(
                children: [
                  for (final p in sessionTogglePermissions)
                    _PermissionSwitch(
                      permission: p,
                      value: info.sessionPermissions.contains(p),
                      withinApproved: info.maxPermissions.contains(p),
                      busy: busy,
                      onChanged: (on) => onChanged(p, on),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _PermissionSwitch extends StatelessWidget {
  const _PermissionSwitch({
    required this.permission,
    required this.value,
    required this.withinApproved,
    required this.busy,
    required this.onChanged,
  });

  final SessionPermission permission;
  final bool value;

  /// False for an item the host never approved: it cannot be switched on.
  final bool withinApproved;

  /// A change is in flight; the switch waits for the answer.
  final bool busy;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final label = sessionPermissionLabel(l, permission);
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Icon(
            sessionPermissionIcon(permission),
            size: 18,
            color: value ? t.accent : t.textTertiary,
          ),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Text(
              label,
              style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                fontSize: 13,
                color: withinApproved ? t.textPrimary : t.textTertiary,
              ),
            ),
          ),
          Transform.scale(
            scale: 0.8,
            child: Semantics(
              label: label,
              child: Switch(
                key: ValueKey('host-permission-${permission.name}'),
                value: value,
                onChanged: withinApproved && !busy ? onChanged : null,
              ),
            ),
          ),
        ],
      ),
    );
    return withinApproved ? row : Tooltip(message: l.hostSessionsOutsideApproved, child: row);
  }
}
