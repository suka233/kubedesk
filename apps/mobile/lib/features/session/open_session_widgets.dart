import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/routes.dart';
import '../../util/labels.dart';
import 'open_session.dart';
import 'open_sessions.dart';
import 'remote_picture.dart';
import 'session_sheets.dart' show confirmDisconnect;

/// The last picture of a session, small. It is the texture of the session itself, so it is
/// there at once and moves along while the session is the current one.
class SessionThumbnail extends StatelessWidget {
  const SessionThumbnail({super.key, required this.open});

  final OpenSession open;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: ColoredBox(
        color: context.kd.videoBackdrop,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final box = constraints.biggest;
            return Stack(
              fit: StackFit.expand,
              children: [
                Icon(
                  platformIcon(open.session.peerPlatform),
                  size: box.shortestSide * 0.36,
                  color: Colors.white38,
                ),
                RemotePicture(
                  session: open.session,
                  live: open.live,
                  repaint: open.live.activeDisplay,
                  rect: () => Alignment.center.inscribe(
                    applyBoxFit(BoxFit.contain, open.view.remote, box).destination,
                    Offset.zero & box,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Whether the session is connected, coming back or over.
class OpenSessionPill extends StatelessWidget {
  const OpenSessionPill({super.key, required this.open});

  final OpenSession open;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final live = open.live;
    return ListenableBuilder(
      listenable: Listenable.merge([live.state, live.link]),
      builder: (context, _) => open.ended
          ? KdStatusPill(label: l.openSessionEnded, tone: KdTone.danger)
          : live.connected && !live.linkDown
          ? KdStatusPill(label: l.openSessionConnected, tone: KdTone.success)
          : KdStatusPill(label: l.openSessionReconnecting, tone: KdTone.warning, pulse: true),
    );
  }
}

/// Disconnects [open], after a confirmation unless it has ended by itself. True when done.
Future<bool> _disconnect(BuildContext context, OpenSession open) async {
  if (!open.ended && !await confirmDisconnect(context, open.name)) return false;
  OpenSessions.instance.close(open);
  return true;
}

/// The sessions that are open, at the top of the home page; nothing without any. A tap
/// returns to one.
class OpenSessionsSection extends StatelessWidget {
  const OpenSessionsSection({super.key, required this.gap});

  /// Space below the section, drawn only while it shows something.
  final double gap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final sessions = OpenSessions.instance;
    return ListenableBuilder(
      listenable: sessions,
      builder: (context, _) {
        final all = sessions.all;
        if (all.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: EdgeInsets.only(bottom: gap),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              KdSectionHeader(l.openSessionsTitle),
              KdListGroup(
                children: [for (final s in all) _OpenSessionRow(key: ObjectKey(s), open: s)],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _OpenSessionRow extends StatelessWidget {
  const _OpenSessionRow({super.key, required this.open});

  final OpenSession open;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Semantics(
      button: true,
      child: InkWell(
        onTap: () => unawaited(AppRoutes.showSession(context, open)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            KdTokens.s12,
            KdTokens.s12,
            KdTokens.s4,
            KdTokens.s12,
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(KdTokens.rSmall),
                child: SizedBox(width: 96, height: 54, child: SessionThumbnail(open: open)),
              ),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      open.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(
                        context,
                      ).textTheme.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: KdTokens.s4),
                    OpenSessionPill(open: open),
                  ],
                ),
              ),
              KdIconButton(
                icon: Icons.close_rounded,
                tooltip: open.ended
                    ? l.openSessionDismiss(open.name)
                    : l.openSessionDisconnect(open.name),
                size: kdMinTouchTarget,
                iconSize: 20,
                onPressed: () => unawaited(_disconnect(context, open)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Shows the open sessions as cards to pick another one from. Completes with true when the
/// user disconnected the current one, which its page has to see through.
Future<bool> showSessionSwitcher(BuildContext context, {required OpenSession current}) async {
  final order = OpenSessions.instance.all;
  final leave = await showKdSheet<bool>(
    context,
    title: context.l10n.switchTitle,
    builder: (_) => _SwitcherSheet(current: current, order: order),
  );
  return leave ?? false;
}

class _SwitcherSheet extends StatelessWidget {
  const _SwitcherSheet({required this.current, required this.order});

  final OpenSession current;

  /// The sessions as they stood when the sheet came up. A tap moves the chosen one to the
  /// front of the list, and the cards must not change places while the sheet goes away.
  final List<OpenSession> order;

  Future<void> _close(BuildContext context, OpenSession open) async {
    if (open != current) {
      await _disconnect(context, open);
    } else if (open.ended || await confirmDisconnect(context, open.name)) {
      if (context.mounted) Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final sessions = OpenSessions.instance;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
      child: ListenableBuilder(
        listenable: sessions,
        builder: (context, _) => LayoutBuilder(
          builder: (context, constraints) {
            final all = sessions.all;
            final cards = [
              ...order.where(all.contains),
              ...all.where((s) => !order.contains(s)),
            ];
            const gap = KdTokens.s12;
            // Two in a row on an upright phone; all of them, and what is below them, on one
            // that lies down.
            final wide = constraints.maxWidth >= 560;
            final columns = wide ? OpenSessions.limit : 2;
            final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
            final hint = sessions.previous == null
                ? null
                : Text(
                    l.switchHint,
                    style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textTertiary),
                  );
            final other = OutlinedButton.icon(
              onPressed: () => Navigator.of(context).popUntil((route) => route.isFirst),
              icon: const Icon(Icons.add_rounded, size: 20),
              label: Text(l.switchConnectOther),
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final s in cards)
                      SizedBox(
                        key: ObjectKey(s),
                        width: width,
                        child: _SessionCard(
                          open: s,
                          current: s == current,
                          onTap: () => s == current
                              ? Navigator.of(context).pop()
                              : unawaited(AppRoutes.showSession(context, s)),
                          onClose: () => unawaited(_close(context, s)),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: gap),
                if (wide)
                  Row(
                    children: [
                      Expanded(child: hint ?? const SizedBox.shrink()),
                      const SizedBox(width: gap),
                      other,
                    ],
                  )
                else ...[
                  if (hint != null) ...[hint, const SizedBox(height: gap)],
                  other,
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _SessionCard extends StatelessWidget {
  const _SessionCard({
    required this.open,
    required this.current,
    required this.onTap,
    required this.onClose,
  });

  final OpenSession open;
  final bool current;
  final VoidCallback onTap;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Semantics(
      button: true,
      selected: current,
      child: Material(
        color: t.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KdTokens.rCard),
          side: BorderSide(color: current ? t.accent : t.outline, width: current ? 2 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Stack(
                children: [
                  AspectRatio(
                    aspectRatio: 16 / 9,
                    child: SessionThumbnail(open: open),
                  ),
                  if (current)
                    Positioned(
                      left: KdTokens.s8,
                      top: KdTokens.s8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: KdTokens.s8,
                          vertical: KdTokens.s4,
                        ),
                        decoration: BoxDecoration(
                          color: t.accent,
                          borderRadius: BorderRadius.circular(KdTokens.rSmall),
                        ),
                        child: Text(
                          l.openSessionCurrent,
                          style: text.labelMedium!.copyWith(color: t.onAccent),
                        ),
                      ),
                    ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(KdTokens.s12, KdTokens.s4, 0, KdTokens.s12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            open.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                        KdIconButton(
                          icon: Icons.close_rounded,
                          tooltip: open.ended
                              ? l.openSessionDismiss(open.name)
                              : l.openSessionDisconnect(open.name),
                          size: kdMinTouchTarget,
                          iconSize: 20,
                          onPressed: onClose,
                        ),
                      ],
                    ),
                    OpenSessionPill(open: open),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Says that no other session fits and lets the user disconnect one. True once there is room.
Future<bool> makeRoomForSession(BuildContext context) async {
  final sessions = OpenSessions.instance;
  if (!sessions.full) return true;
  final l = context.l10n;
  final made = await showKdSheet<bool>(
    context,
    title: l.sessionLimitTitle(OpenSessions.limit),
    builder: (sheet) => SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l.sessionLimitBody,
            style: Theme.of(sheet).textTheme.bodyMedium!.copyWith(color: sheet.kd.textSecondary),
          ),
          const SizedBox(height: KdTokens.s16),
          KdListGroup(
            children: [
              for (final s in sessions.all.where((s) => !s.ended))
                KdNavRow(
                  icon: platformIcon(s.session.peerPlatform),
                  title: s.name,
                  trailing: TextButton(
                    style: TextButton.styleFrom(foregroundColor: sheet.kd.danger),
                    onPressed: () {
                      sessions.close(s);
                      Navigator.of(sheet).pop(true);
                    },
                    child: Text(l.sessionLimitDisconnect),
                  ),
                ),
            ],
          ),
        ],
      ),
    ),
  );
  return made ?? false;
}
