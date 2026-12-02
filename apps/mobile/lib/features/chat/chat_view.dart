import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../collab/collab_avatar.dart';
import '../collab/collab_labels.dart';
import 'chat_feed.dart';
import 'chat_unread.dart';

/// Messages closer together than this from the same sender share one group.
const Duration _groupGap = Duration(minutes: 3);

/// Width taken by the avatar column of other people's messages in a group chat: the avatar and
/// the space after it.
const double _faceSlot = 36;
const double _faceSize = 28;

/// How long the note about sending too fast stays.
const Duration _limitedLife = Duration(seconds: 3);

/// Text chat of one session: message list on top, composer at the bottom.
///
/// With several people on the computer it is a group chat: every message of somebody else
/// shows who wrote it. Needs a bounded height. While it is on screen, incoming messages count as
/// read ([unread] is marked read on every change).
class ChatView extends StatefulWidget {
  /// The chat of [chat] alone, or of [feed] when that is given.
  const ChatView({super.key, this.chat, this.feed, required this.peerName, this.unread})
    : assert(chat != null || feed != null, 'a chat or a feed to show');

  final Chat? chat;
  final ChatFeed? feed;

  /// Name of the remote device, for screen readers.
  final String peerName;
  final ChatUnread? unread;

  @override
  State<ChatView> createState() => _ChatViewState();
}

class _ChatViewState extends State<ChatView> {
  late final ChatFeed _feed = widget.feed ?? ChatFeed.legacy(widget.chat!);
  final ScrollController _scroll = ScrollController();
  final TextEditingController _input = TextEditingController();
  StreamSubscription<ChatEntry>? _sub;
  int _unseen = 0;
  bool _sendFailed = false;
  bool _limited = false;
  bool _copied = false;
  Timer? _copiedTimer;
  Timer? _limitedTimer;

  @override
  void initState() {
    super.initState();
    _sub = _feed.arrivals.listen(_onArrival);
    _feed.addListener(_onFeed);
    // What is waiting counts as read once the sheet is up: told after this frame, because the
    // badge and the note it clears are being built in this one.
    widget.unread?.opened();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.unread?.markRead();
    });
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    _feed.removeListener(_onFeed);
    if (widget.feed == null) _feed.dispose();
    _copiedTimer?.cancel();
    _limitedTimer?.cancel();
    widget.unread?.closed();
    _scroll.dispose();
    _input.dispose();
    super.dispose();
  }

  /// True when the list is scrolled away from the newest message.
  bool get _scrolledUp => _scroll.hasClients && _scroll.offset > 40;

  void _onFeed() {
    if (mounted) setState(() {});
  }

  void _onArrival(ChatEntry entry) {
    if (!mounted) return;
    if (_scrolledUp && !entry.fromMe) setState(() => _unseen++);
    widget.unread?.markRead();
    if (entry.fromMe) _scrollToBottom();
  }

  void _scrollToBottom() {
    if (!_scroll.hasClients) return;
    setState(() => _unseen = 0);
    unawaited(_scroll.animateTo(0, duration: KdTokens.medium, curve: KdTokens.curve));
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    _input.clear();
    _limitedTimer?.cancel();
    setState(() {
      _sendFailed = false;
      _limited = false;
    });
    try {
      await _feed.send(text);
    } catch (error) {
      if (!mounted) return;
      // The words go back where they came from, so that nothing typed is lost.
      if (_input.text.isEmpty) {
        _input.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
      }
      if (error is KdError && error.code == KdErrorCode.rateLimited) {
        setState(() => _limited = true);
        _limitedTimer = Timer(_limitedLife, () {
          if (mounted) setState(() => _limited = false);
        });
      } else {
        setState(() => _sendFailed = true);
      }
    }
  }

  void _copy(ChatEntry m) {
    unawaited(Clipboard.setData(ClipboardData(text: m.text)));
    unawaited(HapticFeedback.selectionClick());
    setState(() => _copied = true);
    _copiedTimer?.cancel();
    _copiedTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l10n = context.l10n;
    final entries = _feed.entries;
    final group = _feed.group;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(color: t.outline),
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: entries.isEmpty
                    ? _EmptyChat(group: group)
                    : _MessageList(
                        entries: entries,
                        group: group,
                        controller: _scroll,
                        peerName: widget.peerName,
                        onCopy: _copy,
                      ),
              ),
              if (_copied)
                Positioned(
                  left: 0,
                  right: 0,
                  top: KdTokens.s8,
                  child: Center(
                    child: KdStatusPill(
                      label: l10n.actionCopied,
                      tone: KdTone.success,
                      icon: Icons.check_rounded,
                    ),
                  ),
                ),
              if (_unseen > 0)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: KdTokens.s8,
                  child: Center(
                    child: FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(minimumSize: const Size(0, kdMinTouchTarget)),
                      onPressed: _scrollToBottom,
                      icon: const Icon(Icons.arrow_downward_rounded, size: 18),
                      label: Text(l10n.chatNewMessages),
                    ),
                  ),
                ),
            ],
          ),
        ),
        _Composer(
          controller: _input,
          failed: _sendFailed,
          limited: _limited,
          onSend: () => unawaited(_send()),
        ),
      ],
    );
  }
}

/// The sentence that says messages from before joining are not there.
class _BeforeJoinNote extends StatelessWidget {
  const _BeforeJoinNote();

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Text(
      context.l10n.chatGroupBeforeJoin,
      key: const ValueKey('chat-before-join'),
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.labelSmall!.copyWith(
        color: t.textTertiary,
        fontWeight: FontWeight.w400,
      ),
    );
  }
}

/// Placeholder for a chat without messages; shrinks to one line when the
/// keyboard leaves little room.
class _EmptyChat extends StatelessWidget {
  const _EmptyChat({required this.group});

  final bool group;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final t = context.kd;
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxHeight >= 170) {
          final empty = KdEmptyState(
            icon: group ? Icons.forum_outlined : Icons.chat_bubble_outline_rounded,
            title: l10n.chatEmptyTitle,
            message: group ? l10n.chatGroupEmptyBody : l10n.chatEmptyBody,
          );
          if (!group) return empty;
          return Column(
            children: [
              Expanded(child: empty),
              const Padding(
                padding: EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s8),
                child: _BeforeJoinNote(),
              ),
            ],
          );
        }
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                l10n.chatEmptyTitle,
                style: Theme.of(context).textTheme.titleSmall!.copyWith(color: t.textTertiary),
              ),
              if (group) const _BeforeJoinNote(),
            ],
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Message list
// ---------------------------------------------------------------------------

sealed class _Item {}

class _DayItem extends _Item {
  _DayItem(this.day);
  final DateTime day;
}

class _NoteItem extends _Item {}

class _BubbleItem extends _Item {
  _BubbleItem(this.message, {required this.firstInGroup, required this.lastInGroup});
  final ChatEntry message;
  final bool firstInGroup;
  final bool lastInGroup;
}

List<_Item> _buildItems(List<ChatEntry> messages, {required bool group}) {
  // The oldest end of the list: in a group, what is not there says so.
  final items = <_Item>[if (group) _NoteItem()];
  for (var i = 0; i < messages.length; i++) {
    final m = messages[i];
    final prev = i > 0 ? messages[i - 1] : null;
    final next = i + 1 < messages.length ? messages[i + 1] : null;
    final newDay = prev == null || !_sameDay(prev.at, m.at);
    if (newDay) items.add(_DayItem(m.at));
    bool joins(ChatEntry a, ChatEntry b) =>
        a.fromMe == b.fromMe &&
        a.sender?.id == b.sender?.id &&
        _sameDay(a.at, b.at) &&
        b.at.difference(a.at) < _groupGap;
    items.add(
      _BubbleItem(
        m,
        firstInGroup: newDay || !joins(prev, m),
        lastInGroup: next == null || !joins(m, next),
      ),
    );
  }
  return items;
}

bool _sameDay(DateTime a, DateTime b) {
  final x = a.toLocal();
  final y = b.toLocal();
  return x.year == y.year && x.month == y.month && x.day == y.day;
}

class _MessageList extends StatelessWidget {
  const _MessageList({
    required this.entries,
    required this.group,
    required this.controller,
    required this.peerName,
    required this.onCopy,
  });

  final List<ChatEntry> entries;
  final bool group;
  final ScrollController controller;
  final String peerName;
  final ValueChanged<ChatEntry> onCopy;

  @override
  Widget build(BuildContext context) {
    final items = _buildItems(entries, group: group);
    return LayoutBuilder(
      builder: (context, box) => ListView.builder(
        controller: controller,
        // Newest message at the bottom; offset 0 is the bottom edge, so the
        // list stays pinned there while the user has not scrolled up.
        reverse: true,
        padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s12, KdTokens.s16, KdTokens.s12),
        itemCount: items.length,
        itemBuilder: (context, index) {
          final item = items[items.length - 1 - index];
          return switch (item) {
            _DayItem() => _DayDivider(day: item.day),
            _NoteItem() => const Padding(
              padding: EdgeInsets.only(top: 2, bottom: 2),
              child: _BeforeJoinNote(),
            ),
            _BubbleItem() => _Bubble(
              item: item,
              maxWidth: box.maxWidth * 0.8,
              group: group,
              peerName: peerName,
              onCopy: onCopy,
            ),
          };
        },
      ),
    );
  }
}

class _DayDivider extends StatelessWidget {
  const _DayDivider({required this.day});

  final DateTime day;

  String _label(BuildContext context) {
    final l10n = context.l10n;
    final now = DateTime.now();
    if (_sameDay(day, now)) return l10n.chatToday;
    if (_sameDay(day, now.subtract(const Duration(days: 1)))) return l10n.chatYesterday;
    return DateFormat('yyyy-MM-dd').format(day.toLocal());
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: BoxDecoration(
            color: t.surfaceSunken,
            borderRadius: BorderRadius.circular(99),
          ),
          child: Text(
            _label(context),
            style: Theme.of(context).textTheme.labelSmall!.copyWith(color: t.textTertiary),
          ),
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.item,
    required this.maxWidth,
    required this.group,
    required this.peerName,
    required this.onCopy,
  });

  final _BubbleItem item;
  final double maxWidth;

  /// Messages of others come with a face and a name.
  final bool group;
  final String peerName;
  final ValueChanged<ChatEntry> onCopy;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final l10n = context.l10n;
    final m = item.message;
    final mine = m.fromMe;
    final sender = m.sender;
    final withFace = group && !mine && sender != null;
    final author = sender == null ? peerName : participantName(l10n, sender);
    const r = Radius.circular(18);
    const tail = Radius.circular(5);
    final radius = BorderRadius.only(
      topLeft: r,
      topRight: r,
      bottomLeft: !mine && item.lastInGroup ? tail : r,
      bottomRight: mine && item.lastInGroup ? tail : r,
    );
    final bubble = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Semantics(
        container: true,
        label: '${mine ? l10n.chatFromYou : l10n.chatFromPeer(author)}: ${m.text}',
        onLongPressHint: l10n.chatCopyMessage,
        onLongPress: () => onCopy(m),
        child: Material(
          color: mine ? t.accentSoft : t.surfaceSunken,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(color: mine ? t.accent.withValues(alpha: 0.28) : t.outline),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onLongPress: () => onCopy(m),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              child: Text(
                m.text,
                style: text.bodyLarge!.copyWith(color: t.textPrimary, height: 1.35),
              ),
            ),
          ),
        ),
      ),
    );
    final time = item.lastInGroup
        ? Padding(
            padding: const EdgeInsets.only(top: 3, left: 4, right: 4),
            child: Text(
              DateFormat.Hm().format(m.at.toLocal()),
              style: text.labelSmall!.copyWith(
                color: t.textTertiary,
                fontWeight: FontWeight.w400,
                fontFeatures: KdTheme.tabularFigures,
              ),
            ),
          )
        : null;
    final body = Column(
      crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [bubble, ?time],
    );
    return Padding(
      padding: EdgeInsets.only(top: item.firstInGroup ? 8 : 2),
      child: Column(
        crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          if (withFace && item.firstInGroup) _SenderLine(sender: sender, maxWidth: maxWidth),
          if (withFace)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // The avatar sits level with the top of the first bubble of the run; the
                // others of the run keep the room, so that the bubbles line up.
                SizedBox(
                  width: _faceSlot,
                  child: item.firstInGroup
                      ? Align(
                          alignment: Alignment.topLeft,
                          child: ParticipantAvatar(
                            participant: sender,
                            size: _faceSize,
                            bare: true,
                          ),
                        )
                      : null,
                ),
                Flexible(child: body),
              ],
            )
          else
            body,
        ],
      ),
    );
  }
}

/// The name above the first bubble of a run, with a tag for the person at the computer and for
/// an agent.
class _SenderLine extends StatelessWidget {
  const _SenderLine({required this.sender, required this.maxWidth});

  final CollaborationParticipant sender;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    final local = sender.kind == CollaborationParticipantKind.local;
    final agent = sender.kind == CollaborationParticipantKind.agent;
    // The person at the computer has no name of their own: the tag says who it is.
    return Padding(
      padding: const EdgeInsets.only(left: _faceSlot + 2, bottom: 3),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!local)
              Flexible(
                child: Text(
                  participantName(l10n, sender),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.labelMedium!.copyWith(
                    color: t.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            if (local || agent) ...[
              if (!local) const SizedBox(width: KdTokens.s4 + 2),
              _Tag(label: local ? l10n.chatTagLocal : l10n.chatTagAgent),
            ],
          ],
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Flexible(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
        decoration: BoxDecoration(
          color: t.surfaceSunken,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: t.outlineStrong),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall!.copyWith(
            color: t.textSecondary,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Composer
// ---------------------------------------------------------------------------

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.failed,
    required this.limited,
    required this.onSend,
  });

  final TextEditingController controller;
  final bool failed;

  /// The last message was held back for sending too fast.
  final bool limited;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s12, KdTokens.s8, KdTokens.s12, KdTokens.s12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (limited)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Semantics(
                liveRegion: true,
                container: true,
                label: l10n.chatRateLimited,
                excludeSemantics: true,
                child: Row(
                  key: const ValueKey('chat-rate-limited'),
                  children: [
                    Icon(Icons.speed_rounded, size: 16, color: t.warning),
                    const SizedBox(width: KdTokens.s8),
                    Expanded(
                      child: Text(
                        l10n.chatRateLimited,
                        style: text.bodySmall!.copyWith(color: t.textSecondary),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (failed)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Semantics(
                liveRegion: true,
                child: Text(l10n.chatSendFailed, style: text.bodySmall!.copyWith(color: t.danger)),
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  minLines: 1,
                  maxLines: 4,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  textCapitalization: TextCapitalization.sentences,
                  style: text.bodyLarge,
                  decoration: InputDecoration(
                    hintText: l10n.chatComposerHint,
                    fillColor: t.surfaceSunken,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                  ),
                ),
              ),
              const SizedBox(width: KdTokens.s8),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: controller,
                builder: (context, value, _) {
                  final enabled = value.text.trim().isNotEmpty;
                  return Tooltip(
                    message: l10n.chatSend,
                    child: FilledButton(
                      onPressed: enabled ? onSend : null,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.square(48),
                        fixedSize: const Size.square(48),
                        padding: EdgeInsets.zero,
                        shape: const CircleBorder(),
                      ),
                      child: Icon(
                        Icons.arrow_upward_rounded,
                        size: 22,
                        semanticLabel: l10n.chatSend,
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}
