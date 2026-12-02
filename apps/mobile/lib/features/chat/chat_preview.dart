import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../collab/collab_avatar.dart';
import '../collab/collab_labels.dart';
import 'chat_feed.dart';
import 'chat_unread.dart';

/// A small note on top of the picture for the latest message while the chat is closed: who
/// wrote it, and the first lines. It stays a few seconds, and a tap opens the chat. Only its own
/// area takes touches; the picture below stays in reach.
class ChatPreviewBanner extends StatelessWidget {
  const ChatPreviewBanner({
    super.key,
    required this.unread,
    required this.peerName,
    required this.onOpen,
  });

  final ChatUnread unread;

  /// Who writes in a chat that has no senders of its own.
  final String peerName;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: unread,
    builder: (context, _) {
      final entry = unread.preview;
      final instant = MediaQuery.disableAnimationsOf(context);
      return AnimatedSize(
        duration: instant ? Duration.zero : KdTokens.medium,
        curve: KdTokens.curve,
        alignment: Alignment.topCenter,
        child: AnimatedSwitcher(
          duration: instant ? Duration.zero : KdTokens.medium,
          switchInCurve: KdTokens.curve,
          child: entry == null
              ? const SizedBox(key: ValueKey('chat-no-preview'), width: double.infinity)
              : Padding(
                  key: ValueKey('chat-preview-${entry.id}'),
                  padding: const EdgeInsets.only(top: KdTokens.s8),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 440),
                    child: _Banner(
                      entry: entry,
                      peerName: peerName,
                      group: unread.feed.group,
                      onOpen: onOpen,
                    ),
                  ),
                ),
        ),
      );
    },
  );
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.entry,
    required this.peerName,
    required this.group,
    required this.onOpen,
  });

  final ChatEntry entry;
  final String peerName;

  /// Several people are in the chat: the writer comes with a face. In a chat of two there is
  /// only the other side, which is the computer.
  final bool group;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    final sender = group ? entry.sender : null;
    final name = sender == null ? peerName : participantName(l, sender);
    return Semantics(
      button: true,
      liveRegion: true,
      label: l.chatPreviewReading(name, entry.text),
      onTapHint: l.chatPreviewOpenHint,
      excludeSemantics: true,
      onTap: onOpen,
      child: Material(
        key: const ValueKey('chat-preview'),
        color: t.surfaceRaised.withValues(alpha: 0.96),
        elevation: 6,
        shadowColor: Colors.black54,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KdTokens.rCard + 4),
          side: BorderSide(color: t.outline),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onOpen,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: kdMinTouchTarget),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                KdTokens.s12,
                KdTokens.s8,
                KdTokens.s16,
                KdTokens.s8,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (sender != null)
                    ParticipantAvatar(participant: sender, size: 28, bare: true)
                  else
                    Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(color: t.accentSoft, shape: BoxShape.circle),
                      child: Icon(Icons.chat_bubble_outline_rounded, size: 15, color: t.accent),
                    ),
                  const SizedBox(width: KdTokens.s12),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.labelMedium!.copyWith(
                            color: t.textSecondary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          entry.text,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodyMedium!.copyWith(color: t.textPrimary, height: 1.3),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
