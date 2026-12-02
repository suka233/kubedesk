import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../collab/collab_avatar.dart';
import 'chat_feed.dart';
import 'chat_unread.dart';
import 'chat_view.dart';

export 'chat_feed.dart';
export 'chat_unread.dart';
export 'chat_view.dart' show ChatView;

/// Below this sheet height the title row is dropped so that the composer
/// stays usable (landscape with the keyboard up).
const double _compactHeight = 300;

/// Opens the chat of [session] as a sheet over the session page: the group chat of the computer
/// while several people are on it, else the chat of this session alone.
///
/// With [unread] given, messages that arrive while the sheet is open do not
/// count as unread. Completes when the sheet is closed.
Future<void> showChatSheet(BuildContext context, RemoteSession session, {ChatUnread? unread}) {
  final t = context.kd;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: t.surfaceRaised,
    barrierColor: t.scrim,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(KdTokens.rDialog)),
    ),
    builder: (_) => _ChatSheet(session: session, unread: unread),
  );
}

class _ChatSheet extends StatefulWidget {
  const _ChatSheet({required this.session, required this.unread});

  final RemoteSession session;
  final ChatUnread? unread;

  @override
  State<_ChatSheet> createState() => _ChatSheetState();
}

class _ChatSheetState extends State<_ChatSheet> {
  late final ChatFeed _feed = ChatFeed.session(widget.session);

  RemoteSession get session => widget.session;

  @override
  void dispose() {
    _feed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l10n = context.l10n;
    final media = MediaQuery.of(context);
    // The keyboard covers the home-indicator area, so only the larger of the
    // two is kept free at the bottom.
    final bottom = math.max(media.viewInsets.bottom, media.padding.bottom);
    return LayoutBuilder(
      builder: (context, box) {
        final height = math.min(box.maxHeight * 0.9, box.maxHeight - bottom);
        final compact = height < _compactHeight;
        return AnimatedPadding(
          duration: KdTokens.fast,
          padding: EdgeInsets.only(bottom: bottom),
          child: SizedBox(
            height: height,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: EdgeInsets.only(
                      top: KdTokens.s8,
                      bottom: compact ? KdTokens.s4 : KdTokens.s8,
                    ),
                    decoration: BoxDecoration(
                      color: t.outlineStrong,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                if (!compact)
                  Padding(
                    padding: const EdgeInsets.only(left: KdTokens.s20, right: KdTokens.s8),
                    child: Row(
                      children: [
                        Expanded(
                          child: _Title(feed: _feed, peerName: session.peerName),
                        ),
                        KdIconButton(
                          icon: Icons.close_rounded,
                          tooltip: l10n.actionClose,
                          size: kdMinTouchTarget,
                          iconSize: 22,
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                  ),
                Expanded(
                  child: ChatView(
                    feed: _feed,
                    peerName: session.peerName,
                    unread: widget.unread,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// The title of the sheet: the computer's name for a chat of two, "Group chat" with the number of
/// people (and their faces, as many as there is room for) for a group.
class _Title extends StatelessWidget {
  const _Title({required this.feed, required this.peerName});

  final ChatFeed feed;
  final String peerName;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l10n = context.l10n;
    return ListenableBuilder(
      listenable: feed,
      builder: (context, _) {
        final style = Theme.of(context).textTheme.titleLarge!.copyWith(color: t.textPrimary);
        if (!feed.group) {
          return Text(
            l10n.chatTitle(peerName),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          );
        }
        final people = feed.members;
        final name = l10n.chatGroupTitleName;
        final count = l10n.chatGroupTitleCount(people.length);
        return LayoutBuilder(
          builder: (context, box) {
            double measure(String text) => (TextPainter(
              text: TextSpan(text: text, style: style),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
              maxLines: 1,
            )..layout()).width;
            // The words come first; faces take what is left, as many as fit.
            final words = measure(name) + measure(count) + 2 * _dotGap + _dotSize;
            var faces = 0;
            for (final n in [4, 3, 2]) {
              final shown = math.min(n, people.length);
              final width = AvatarStack.widthOf(people.length, size: 24, limit: shown);
              if (words + KdTokens.s12 + width <= box.maxWidth) {
                faces = shown;
                break;
              }
            }
            return Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    label: l10n.chatGroupTitle(people.length),
                    excludeSemantics: true,
                    // Never cut: on a narrow screen the whole title shrinks a little instead.
                    child: FittedBox(
                      key: const ValueKey('chat-group-title'),
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(name, maxLines: 1, style: style),
                          const SizedBox(width: _dotGap),
                          Container(
                            width: _dotSize,
                            height: _dotSize,
                            decoration: BoxDecoration(
                              color: t.textTertiary,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: _dotGap),
                          Text(count, maxLines: 1, style: style),
                        ],
                      ),
                    ),
                  ),
                ),
                if (faces > 0) ...[
                  const SizedBox(width: KdTokens.s12),
                  AvatarStack(people: people, size: 24, limit: faces, gap: t.surfaceRaised),
                ],
              ],
            );
          },
        );
      },
    );
  }
}

/// The dot between the name and the number is drawn, so that the space either side of it does not
/// depend on the font.
const double _dotSize = 4;
const double _dotGap = 8;
