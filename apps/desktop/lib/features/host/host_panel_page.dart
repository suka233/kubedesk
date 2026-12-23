import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../../util/line_separator.dart';
import '../../util/second_clock.dart';
import '../collaboration/participant_style.dart';
import '../files/format_utils.dart';
import '../home/home_styles.dart';
import 'host_admin_mode.dart';
import 'host_annotation.dart';
import 'host_app_view.dart';
import 'host_camera.dart';
import 'host_collaboration.dart';
import 'host_disconnect_button.dart';
import 'host_live.dart';
import 'host_match_window.dart';
import 'host_panel_controller.dart';
import 'host_session_widgets.dart';
import 'host_virtual_display.dart';
import 'host_voice.dart';
import 'host_voice_group.dart';

/// Content of the small always-on-top window that tells somebody controls this
/// computer. A slim bar while collapsed; expanded it shows who it is and a
/// switch for each thing they may do, with a button to disconnect.
class HostPanelPage extends StatefulWidget {
  const HostPanelPage({super.key, required this.controller});

  final HostPanelController controller;

  @override
  State<HostPanelPage> createState() => _HostPanelPageState();
}

class _HostPanelPageState extends State<HostPanelPage> {
  HostPanelController get _c => widget.controller;

  Future<void> _toggle(HostSessionInfo s, SessionPermission p, bool on) async {
    final ok = await _c.editor.toggle(s, p, on);
    if (!ok && mounted) showKdToast(context, context.l10n.hostSessionsChangeFailed);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Scaffold(
      backgroundColor: t.canvas,
      body: ListenableBuilder(
        listenable: Listenable.merge([
          _c,
          _c.editor,
          _c.live,
          _c.voice,
          _c.camera,
          _c.collaboration,
        ]),
        builder: (context, _) {
          final selected = _c.selectedSession;
          if (selected == null) return const SizedBox.shrink();
          return _c.collapsed
              ? _CollapsedBar(controller: _c)
              : _ExpandedPanel(controller: _c, session: selected, onToggle: _toggle);
        },
      ),
    );
  }
}

/// Takes control back to this computer, and says if that did not work.
Future<void> _reclaim(
  BuildContext context,
  HostPanelController controller,
  HostCollaborationDesktop desktop,
) async {
  final ok = await controller.collaboration?.reclaim(desktop.id) ?? false;
  if (!ok && context.mounted) showKdToast(context, context.l10n.hostCollabActionFailed);
}

String _title(AppLocalizations l, List<HostSessionInfo> sessions) {
  final first = hostControllerName(l, sessions.first);
  final others = sessions.length - 1;
  return others == 0 ? l.hostBannerOne(first) : l.hostBannerMany(first, others);
}

/// The slim bar: who is in control, for how long, and Disconnect. A new chat
/// message replaces the second line for a few seconds, so it is noticed
/// without the window taking the keyboard.
class _CollapsedBar extends StatelessWidget {
  const _CollapsedBar({required this.controller});

  final HostPanelController controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final sessions = controller.sessions;
    final first = sessions.first;
    final title = _title(l, sessions);
    final live = controller.live;
    final name = hostControllerName(l, first);
    final unread = live.unread;
    return Semantics(
      container: true,
      liveRegion: true,
      label: title,
      child: Container(
        decoration: BoxDecoration(
          color: t.warningSoft,
          border: Border(bottom: BorderSide(color: t.warning.withValues(alpha: 0.35))),
        ),
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s8, 0),
                child: Row(
                  children: [
                    const KdStatusDot(tone: KdTone.warning, pulse: true, size: 9),
                    const SizedBox(width: KdTokens.s12),
                    Expanded(
                      child: Tooltip(
                        message: title,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              sessions.length == 1 ? name : '$name +${sessions.length - 1}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: text.titleSmall!.copyWith(color: t.textPrimary),
                            ),
                            if (controller.missingPermission != null)
                              Text(
                                l.hostPanelPermissionShort,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.bodySmall!.copyWith(color: t.danger),
                              )
                            else
                              SecondTicker(
                                builder: (context, now) {
                                  final preview = live.preview;
                                  final showPreview =
                                      preview != null &&
                                      live.unread > 0 &&
                                      now.difference(preview.receivedAt) < HostLive.previewWindow;
                                  if (showPreview) return _MessagePreview(preview: preview);
                                  return Row(
                                    children: [
                                      Flexible(
                                        child: Text.rich(
                                          TextSpan(
                                            text: l.hostSessionsTitle,
                                            children: [
                                              factSeparator(context),
                                              TextSpan(
                                                text: formatDuration(
                                                  l,
                                                  now.difference(first.startedAt),
                                                ),
                                              ),
                                            ],
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: text.bodySmall!.copyWith(
                                            color: t.textSecondary,
                                            fontFeatures: KdTheme.tabularFigures,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      HostActivityPill(
                                        live: live,
                                        sessionIds: [for (final s in sessions) s.sessionId],
                                        compact: true,
                                      ),
                                    ],
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: KdTokens.s8),
                    if (controller.voiceOf(first) case final voice?)
                      HostVoiceCallButton(live: voice),
                    if (controller.chatSupported)
                      KdIconButton(
                        key: const ValueKey('host-panel-chat'),
                        icon: Icons.chat_bubble_outline_rounded,
                        tooltip: unread > 0 ? l.hostChatUnread(unread) : l.hostPanelTabChat,
                        badge: unread > 0 ? KdCountBadge(unread) : null,
                        onPressed: controller.openChat,
                      ),
                    HostDisconnectButton(sessions: sessions, client: controller.client),
                    const SizedBox(width: 2),
                    KdIconButton(
                      icon: Icons.expand_more_rounded,
                      tooltip: l.hostPanelExpand,
                      onPressed: controller.toggleCollapsed,
                    ),
                  ],
                ),
              ),
            ),
            // Several people control this computer: who has the mouse, and a
            // button to take it back.
            if (controller.sharedDesktop case final desktop?)
              Padding(
                padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s8, 8),
                child: HostCollaborationLine(
                  key: const ValueKey('host-panel-collab'),
                  desktop: desktop,
                  onReclaim: () => _reclaim(context, controller, desktop),
                ),
              ),
            // The voice call of several controllers, in one line: how many are in
            // it, and this computer's switches or the button to join it.
            if (controller.voiceGroup case final group?)
              Padding(
                padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s8, 8),
                child: HostVoiceGroupBar(
                  key: const ValueKey('host-panel-voice-bar'),
                  collaboration: group.collaboration,
                  desktop: group.desktop,
                ),
              ),
            // A line of its own, so that the buttons do not take its width.
            if (controller.barAdjustment case final adjustment?)
              Padding(
                padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, 6),
                child: HostWorkspaceNote(
                  key: const ValueKey('host-panel-workspace-note'),
                  adjustment: adjustment,
                  slim: true,
                ),
              ),
            if (controller.administrator && controller.elevation != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s8, 6),
                child: HostAdminModeNote(access: controller.elevation!, slim: true),
              ),
            // The camera is on: red, one line for each controller who sees it.
            if (controller.camera case final camera?)
              for (final info in controller.cameraSessions)
                Padding(
                  padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s8, 6),
                  child: HostCameraNote(camera: camera, info: info, slim: true),
                ),
            // A controller works on a virtual display nobody here can see.
            for (final info in controller.virtualDisplaySessions)
              Padding(
                padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s8, 6),
                child: HostVirtualDisplayNote(client: controller.client, info: info, slim: true),
              ),
            // A controller has this screen match its window: the windows here
            // were moved to a screen nobody here looks at.
            for (final info in controller.matchWindowSessions)
              Padding(
                padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s8, 6),
                child: HostMatchWindowNote(client: controller.client, info: info, slim: true),
              ),
            // A controller uses one app of this computer in a window of its own: its
            // windows were moved to a screen nobody here looks at.
            for (final info in controller.appViewSessions)
              Padding(
                padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s8, 6),
                child: HostAppViewNote(client: controller.client, info: info, slim: true),
              ),
            // Somebody draws on this screen: one line, with the two ways to stop it.
            if (controller.annotation case final access?
                when controller.annotatingSessions.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s8, 8),
                child: HostAnnotationNote(
                  access: access,
                  sessions: controller.annotatingSessions,
                  slim: true,
                ),
              ),
            if (controller.barVoice case final call?)
              Padding(
                padding: const EdgeInsets.fromLTRB(KdTokens.s12, 0, KdTokens.s12, 8),
                child: HostVoiceNote(
                  live: call.live,
                  name: hostControllerName(l, call.info),
                  height: HostPanelController.voiceNoteHeight(call.live),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// "Alex: Can you see my screen?" in the accent colour, in place of the
/// duration line while a new message is fresh.
class _MessagePreview extends StatelessWidget {
  const _MessagePreview({required this.preview});

  final HostChatPreview preview;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final sender = preview.sender;
    final name = sender == null ? '' : participantName(l, sender);
    return Row(
      children: [
        Icon(Icons.chat_bubble_rounded, size: 12, color: t.accent),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            l.chatIncomingPreview(name, preview.text),
            key: const ValueKey('host-panel-preview'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(
              context,
            ).textTheme.bodySmall!.copyWith(color: t.accent, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }
}

/// The full panel for one session (the selected one when several run).
class _ExpandedPanel extends StatelessWidget {
  const _ExpandedPanel({required this.controller, required this.session, required this.onToggle});

  final HostPanelController controller;
  final HostSessionInfo session;
  final Future<void> Function(HostSessionInfo, SessionPermission, bool) onToggle;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final sessions = controller.sessions;
    final live = controller.live;
    final chatSupported = controller.chatSupported;
    final tab = chatSupported ? controller.tab : HostPanelTab.permissions;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Header: the same warning colours as the bar, so it is clearly the
        // same thing opened up.
        Container(
          padding: const EdgeInsets.fromLTRB(KdTokens.s16, 8, KdTokens.s8, 8),
          decoration: BoxDecoration(
            color: t.warningSoft,
            border: Border(bottom: BorderSide(color: t.warning.withValues(alpha: 0.35))),
          ),
          child: Row(
            children: [
              const KdStatusDot(tone: KdTone.warning, pulse: true, size: 9),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Text(
                  l.hostSessionsTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.labelLarge!.copyWith(color: t.textPrimary),
                ),
              ),
              if (controller.voiceOf(session) case final voice?) HostVoiceCallButton(live: voice),
              KdIconButton(
                icon: Icons.expand_less_rounded,
                tooltip: l.hostPanelCollapse,
                onPressed: controller.toggleCollapsed,
              ),
            ],
          ),
        ),
        if (sessions.length > 1)
          SizedBox(
            height: HostPanelController.selectorHeight,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 6),
              children: [
                for (final s in sessions)
                  Padding(
                    padding: const EdgeInsets.only(right: KdTokens.s8),
                    child: ChoiceChip(
                      key: ValueKey('host-panel-session-${s.sessionId}'),
                      label: Text(hostControllerName(l, s)),
                      selected: s.sessionId == session.sessionId,
                      onSelected: (_) => controller.select(s.sessionId),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s12, KdTokens.s16, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              HostControllerIcon(info: session),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // A fixed height, so the details do not move when the
                    // activity lights up.
                    SizedBox(
                      height: 24,
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              hostControllerName(l, session),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: text.titleSmall,
                            ),
                          ),
                          const SizedBox(width: KdTokens.s8),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 170),
                            child: HostActivityPill(live: live, sessionIds: [session.sessionId]),
                          ),
                        ],
                      ),
                    ),
                    SecondTicker(
                      builder: (context, now) => Text.rich(
                        TextSpan(
                          children: joinFacts(context, [
                            TextSpan(text: session.controllerId),
                            TextSpan(
                              text: l.hostConnectedFor(
                                formatDuration(l, now.difference(session.startedAt)),
                              ),
                              style: text.bodySmall!.copyWith(color: t.textTertiary),
                            ),
                          ]),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: monoStyle(
                          context,
                          size: 12,
                          weight: FontWeight.w400,
                          color: t.textTertiary,
                        ),
                      ),
                    ),
                    const SizedBox(height: 2),
                    HostSessionSourceLine(info: session),
                    const SizedBox(height: 2),
                    HostSessionTrafficLine(info: session),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (controller.sharedDesktop case final desktop?)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              KdTokens.s16,
              HostPanelController.collaborationNoteGap,
              KdTokens.s16,
              0,
            ),
            child: HostCollaborationLine(
              key: const ValueKey('host-panel-collab'),
              desktop: desktop,
              framed: true,
              onReclaim: () => _reclaim(context, controller, desktop),
            ),
          ),
        // The voice call of several controllers: who is in it, who talks, and what
        // can be done about it from here.
        if (controller.voiceGroup case final group?)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              KdTokens.s16,
              HostPanelController.voiceGroupGap,
              KdTokens.s16,
              0,
            ),
            child: HostVoiceGroupZone(
              key: const ValueKey('host-panel-voice-group'),
              collaboration: group.collaboration,
              desktop: group.desktop,
              maxRows: HostVoiceGroupZone.panelRows,
            ),
          ),
        if (controller.administrator && controller.elevation != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s12, KdTokens.s16, 0),
            child: HostAdminModeNote(access: controller.elevation!),
          ),
        // Every camera that is on shows here, not only the selected session's:
        // it is never folded away.
        if (controller.camera case final camera?)
          for (final info in controller.cameraSessions)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                KdTokens.s16,
                HostPanelController.cameraNoteGap,
                KdTokens.s16,
                0,
              ),
              child: HostCameraNote(
                camera: camera,
                info: info,
                height: HostPanelController.cameraNoteHeight - HostPanelController.cameraNoteGap,
              ),
            ),
        for (final info in controller.virtualDisplaySessions)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              KdTokens.s16,
              HostPanelController.virtualDisplayNoteGap,
              KdTokens.s16,
              0,
            ),
            child: HostVirtualDisplayNote(
              client: controller.client,
              info: info,
              height:
                  HostPanelController.virtualDisplayNoteHeight -
                  HostPanelController.virtualDisplayNoteGap,
            ),
          ),
        for (final info in controller.matchWindowSessions)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              KdTokens.s16,
              HostPanelController.matchWindowNoteGap,
              KdTokens.s16,
              0,
            ),
            child: HostMatchWindowNote(
              client: controller.client,
              info: info,
              height:
                  HostPanelController.matchWindowNoteHeight -
                  HostPanelController.matchWindowNoteGap,
            ),
          ),
        for (final info in controller.appViewSessions)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              KdTokens.s16,
              HostPanelController.appViewNoteGap,
              KdTokens.s16,
              0,
            ),
            child: HostAppViewNote(
              client: controller.client,
              info: info,
              height: HostPanelController.appViewNoteHeight - HostPanelController.appViewNoteGap,
            ),
          ),
        if (controller.annotation case final access? when controller.annotatingSessions.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              KdTokens.s16,
              HostPanelController.annotationNoteGap,
              KdTokens.s16,
              0,
            ),
            child: HostAnnotationNote(
              access: access,
              sessions: controller.annotatingSessions,
              height:
                  HostPanelController.annotationNoteHeight - HostPanelController.annotationNoteGap,
            ),
          ),
        if (controller.panelVoice case final call?)
          Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s12, KdTokens.s16, 0),
            child: HostVoiceNote(
              live: call.live,
              name: hostControllerName(l, call.info),
              height: HostPanelController.voiceNoteHeight(call.live),
            ),
          ),
        if (session.workspaceAdjustment case final adjustment?)
          Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s12, KdTokens.s16, 0),
            child: SizedBox(
              height: HostPanelController.workspaceNoteHeight - KdTokens.s12,
              child: HostWorkspaceNote(
                key: const ValueKey('host-panel-workspace-note'),
                adjustment: adjustment,
              ),
            ),
          ),
        if (controller.missingPermission case final missing?)
          Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s12, KdTokens.s16, 0),
            child: _PermissionNotice(
              permission: missing,
              onOpen: () => unawaited(controller.openMissingPermissionSettings()),
            ),
          ),
        const SizedBox(height: KdTokens.s12),
        Divider(height: 1, color: t.outline),
        if (chatSupported)
          Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s12, KdTokens.s16, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: KdSegmented<HostPanelTab>(
                value: tab,
                onChanged: controller.setTab,
                options: [
                  KdSegment(HostPanelTab.permissions, l.hostPanelTabPermissions),
                  KdSegment(
                    HostPanelTab.chat,
                    (live.chat?.grouped ?? false) ? l.chatGroupTitle : l.hostPanelTabChat,
                    badgeCount: tab == HostPanelTab.chat ? 0 : live.unread,
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: tab == HostPanelTab.chat
              ? Padding(
                  padding: const EdgeInsets.only(top: KdTokens.s12),
                  child: HostChatArea(live: live),
                )
              : _PermissionArea(controller: controller, session: session, onToggle: onToggle),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
          child: FilledButton.icon(
            key: const ValueKey('host-panel-disconnect'),
            style: FilledButton.styleFrom(
              backgroundColor: t.danger,
              foregroundColor: t.isDark ? const Color(0xFF2A0A12) : Colors.white,
              minimumSize: const Size.fromHeight(40),
            ),
            onPressed: () => unawaited(controller.client.disconnectHostSession(session.sessionId)),
            icon: const Icon(Icons.link_off_rounded, size: 18),
            label: Text(
              sessions.length > 1
                  ? l.hostBannerDisconnectName(hostControllerName(l, session))
                  : l.actionDisconnect,
            ),
          ),
        ),
      ],
    );
  }
}

/// The permission switches of one session with the summary and, where some
/// items are outside what was approved, the reason they are greyed out.
class _PermissionArea extends StatelessWidget {
  const _PermissionArea({
    required this.controller,
    required this.session,
    required this.onToggle,
  });

  final HostPanelController controller;
  final HostSessionInfo session;
  final Future<void> Function(HostSessionInfo, SessionPermission, bool) onToggle;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final busy = controller.editor.isBusy(session.sessionId);
    final canEdit = controller.editor.canEdit;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s12, KdTokens.s16, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  l.hostPanelAllowedTitle,
                  style: text.labelLarge!.copyWith(color: t.textSecondary),
                ),
              ),
              Flexible(
                child: Text(
                  hostPermissionSummary(l, session),
                  key: const ValueKey('host-panel-summary'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodySmall!.copyWith(color: t.textTertiary),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              KdTokens.s16,
              KdTokens.s8,
              KdTokens.s16,
              KdTokens.s8,
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                const gap = 6.0;
                final chipWidth = (constraints.maxWidth - gap) / 2;
                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final p in sessionTogglePermissions)
                      SizedBox(
                        width: chipWidth,
                        child: _PermissionChip(
                          permission: p,
                          value: session.sessionPermissions.contains(p),
                          withinApproved: session.maxPermissions.contains(p),
                          enabled: canEdit && !busy,
                          onChanged: (on) => unawaited(onToggle(session, p, on)),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
        if (hostHasUnapprovedPermissions(session))
          Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s8),
            child: SizedBox(
              height: HostPanelController.outsideNoteHeight - KdTokens.s8,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(Icons.info_outline_rounded, size: 14, color: t.textTertiary),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      l.hostPanelOutsideNote,
                      key: const ValueKey('host-panel-outside-note'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall!.copyWith(color: t.textTertiary, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// One thing the other side may do, as a toggle that shows its state with
/// more than colour: the label is struck through while it is off.
class _PermissionChip extends StatelessWidget {
  const _PermissionChip({
    required this.permission,
    required this.value,
    required this.withinApproved,
    required this.enabled,
    required this.onChanged,
  });

  final SessionPermission permission;
  final bool value;

  /// False for an item the host never approved: it cannot be switched on.
  final bool withinApproved;

  /// A change is not in flight and the core accepts changes at all.
  final bool enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final label = sessionPermissionLabel(l, permission);
    // An item outside the approved set can only be on the way off.
    final active = enabled && (withinApproved || value);
    final chip = MergeSemantics(
      child: Semantics(
        toggled: value,
        enabled: active,
        child: Opacity(
          opacity: withinApproved || value ? 1 : 0.5,
          child: Material(
            color: value ? t.accentSoft : t.surfaceSunken,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(KdTokens.rControl),
              side: BorderSide(color: value ? t.accent.withValues(alpha: 0.45) : t.outline),
            ),
            child: InkWell(
              key: ValueKey('host-permission-${permission.name}'),
              borderRadius: BorderRadius.circular(KdTokens.rControl),
              onTap: active ? () => onChanged(!value) : null,
              mouseCursor: active ? SystemMouseCursors.click : SystemMouseCursors.basic,
              child: SizedBox(
                height: 34,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      Icon(
                        sessionPermissionIcon(permission),
                        size: 16,
                        color: value ? t.accent : t.textTertiary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall!.copyWith(
                            fontSize: 12.5,
                            color: value ? t.textPrimary : t.textSecondary,
                            decoration: value ? null : TextDecoration.lineThrough,
                            decorationColor: t.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return Tooltip(
      message: withinApproved ? label : '$label\n${l.hostSessionsOutsideApproved}',
      waitDuration: const Duration(milliseconds: 400),
      child: chip,
    );
  }
}

/// Says that this computer has not given the system permission the other side
/// needs, and opens the page where it is given.
class _PermissionNotice extends StatelessWidget {
  const _PermissionNotice({required this.permission, required this.onOpen});

  final SystemPermission permission;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final screen = permission == SystemPermission.screenRecording;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        height: HostPanelController.permissionNoticeHeight - KdTokens.s12,
        padding: const EdgeInsets.fromLTRB(KdTokens.s12, 8, KdTokens.s8, 8),
        decoration: BoxDecoration(
          color: t.dangerSoft,
          borderRadius: BorderRadius.circular(KdTokens.rControl),
          border: Border.all(color: t.danger.withValues(alpha: 0.3)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(Icons.warning_amber_rounded, size: 18, color: t.danger),
            const SizedBox(width: KdTokens.s8),
            Expanded(
              child: Text(
                screen ? l.hostPanelNeedsScreenRecording : l.hostPanelNeedsAccessibility,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall!.copyWith(color: t.textPrimary, fontSize: 12),
              ),
            ),
            TextButton(
              key: const ValueKey('host-panel-open-settings'),
              style: TextButton.styleFrom(
                foregroundColor: t.danger,
                minimumSize: const Size(0, 30),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: onOpen,
              child: Text(l.hostPanelOpenSettings),
            ),
          ],
        ),
      ),
    );
  }
}
