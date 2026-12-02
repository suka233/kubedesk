import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../collaboration/participant_avatar.dart';
import '../collaboration/participant_style.dart';
import 'chat_feed.dart';

/// Messages closer together than this from the same sender share one group.
const Duration _groupGap = Duration(minutes: 3);

/// How long the note about writing too fast stays.
const Duration _rateNoteTime = Duration(seconds: 3);

/// Text chat: message list on top, composer at the bottom.
///
/// Between two sides it is a plain conversation. Once several people are in it,
/// every message of the others says who wrote it, in their colour, and what one
/// person writes in a row is one group.
class ChatPanel extends StatefulWidget {
  const ChatPanel({
    super.key,
    this.chat,
    this.source,
    this.compact = false,
    this.emptyText,
    this.groupEmptyText,
    this.showGroupHeader = false,
  }) : assert(
         (chat == null) != (source == null),
         'Give the chat between two sides or a source, not both',
       );

  /// A conversation between two sides.
  final Chat? chat;

  /// Where the messages come from, for a chat that may be a group.
  final ChatSource? source;

  /// For a small area: no shortcut hint, and a single line instead of the
  /// illustrated empty state.
  final bool compact;

  /// What the compact empty state says; defaults to the regular empty text.
  final String? emptyText;

  /// The same for a group; defaults to [emptyText].
  final String? groupEmptyText;

  /// A line over the messages that names the group and its people while there
  /// is one, for a place that has no title of its own.
  final bool showGroupHeader;

  @override
  State<ChatPanel> createState() => _ChatPanelState();
}

class _ChatPanelState extends State<ChatPanel> {
  late ChatSource _source;
  PairChatSource? _own;
  final ScrollController _scroll = ScrollController();
  final TextEditingController _input = TextEditingController();
  late final FocusNode _inputFocus = FocusNode(debugLabel: 'chat composer', onKeyEvent: _onKey);
  late List<ChatEntry> _entries;
  int _unseen = 0;
  bool _sendFailed = false;
  bool _tooFast = false;
  Timer? _tooFastTimer;

  @override
  void initState() {
    super.initState();
    _attach();
  }

  void _attach() {
    final chat = widget.chat;
    _own = chat == null ? null : PairChatSource(chat);
    _source = _own ?? widget.source!;
    _entries = _source.entries;
    _source.addListener(_onSource);
    // While the panel is on screen what comes in is read. It is told once the
    // tree is built: reading changes counts elsewhere.
    if (_source case final ChatFeed feed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(feed, _source)) feed.setVisible(true);
      });
    }
  }

  void _detach() {
    _source.removeListener(_onSource);
    if (_source case final ChatFeed feed) feed.setVisible(false);
    _own?.dispose();
    _own = null;
  }

  @override
  void didUpdateWidget(ChatPanel old) {
    super.didUpdateWidget(old);
    if (old.chat != widget.chat || old.source != widget.source) {
      _detach();
      _attach();
    }
  }

  @override
  void dispose() {
    _detach();
    _tooFastTimer?.cancel();
    _scroll.dispose();
    _input.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  /// True when the list is scrolled away from the newest message.
  bool get _scrolledUp => _scroll.hasClients && _scroll.offset > 40;

  void _onSource() {
    if (!mounted) return;
    final list = _source.entries;
    // How many came after the one that was last on the list: the list may be
    // cut at its old end as well, so its length says nothing.
    final lastId = _entries.isEmpty ? null : _entries.last.id;
    final at = lastId == null ? -1 : list.indexWhere((e) => e.id == lastId);
    final added = lastId == null || at >= 0 ? list.length - 1 - at : list.length;
    final lastMine = list.isNotEmpty && list.last.mine;
    setState(() {
      _entries = list;
      if (added > 0 && _scrolledUp && !lastMine) _unseen += added;
    });
    if (added > 0 && lastMine) _scrollToBottom();
  }

  void _scrollToBottom() {
    if (!_scroll.hasClients) return;
    setState(() => _unseen = 0);
    unawaited(_scroll.animateTo(0, duration: KdTokens.medium, curve: KdTokens.curve));
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final k = event.logicalKey;
    if (k != LogicalKeyboardKey.enter && k != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    final kb = HardwareKeyboard.instance;
    // Shift+Enter keeps its normal meaning: a new line.
    if (kb.isShiftPressed) return KeyEventResult.ignored;
    // Enter that confirms an input-method candidate must not send.
    final composing = _input.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    unawaited(_send());
    return KeyEventResult.handled;
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    _input.clear();
    _tooFastTimer?.cancel();
    setState(() {
      _sendFailed = false;
      _tooFast = false;
    });
    try {
      await _source.send(text);
    } on Object catch (error) {
      if (!mounted) return;
      if (_input.text.isEmpty) _input.text = text;
      if (isChatRateLimited(error)) {
        // Not an error of the message: it is kept, and a quiet note says why it
        // did not go.
        setState(() => _tooFast = true);
        _tooFastTimer = Timer(_rateNoteTime, () {
          if (mounted) setState(() => _tooFast = false);
        });
      } else {
        setState(() => _sendFailed = true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l10n = context.l10n;
    final grouped = _source.grouped;
    final emptyBody = grouped
        ? (widget.groupEmptyText ?? widget.emptyText ?? l10n.chatGroupEmptyBody)
        : (widget.emptyText ?? l10n.chatEmptyBody);
    return Container(
      color: t.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (grouped && widget.showGroupHeader) _GroupHeader(members: _source.members),
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: _entries.isEmpty
                      ? _Empty(
                          compact: widget.compact,
                          grouped: grouped,
                          body: emptyBody,
                        )
                      : _MessageList(entries: _entries, grouped: grouped, controller: _scroll),
                ),
                if (_unseen > 0)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 10,
                    child: Center(
                      child: FilledButton.tonalIcon(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 32),
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                        ),
                        onPressed: _scrollToBottom,
                        icon: const Icon(Icons.arrow_downward_rounded, size: 16),
                        label: Text(l10n.chatNewMessages),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Divider(color: t.outline),
          _Composer(
            controller: _input,
            focusNode: _inputFocus,
            failed: _sendFailed,
            tooFast: _tooFast,
            compact: widget.compact,
            onSend: () => unawaited(_send()),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Header
// ---------------------------------------------------------------------------

/// "Group chat", a small dot and the number of people, in the style of the title
/// of the roster. The dot is drawn: the middle dot of a font sits off to one
/// side in Chinese.
class ChatGroupTitle extends StatelessWidget {
  const ChatGroupTitle({super.key, required this.count, this.style});

  final int count;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final style = this.style ?? Theme.of(context).textTheme.titleSmall;
    return Semantics(
      header: true,
      label: l.chatGroupLabel(count),
      excludeSemantics: true,
      child: Row(
        key: const ValueKey('chat-group-title'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              l.chatGroupTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
          Container(
            width: 4,
            height: 4,
            margin: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(shape: BoxShape.circle, color: t.textTertiary),
          ),
          Text(
            l.collabPanelCount(count),
            key: const ValueKey('chat-group-count'),
            maxLines: 1,
            style: style,
          ),
        ],
      ),
    );
  }
}

/// The title of the chat panel while several people are in it: the group, how
/// many, and their faces.
class ChatGroupHeaderRow extends StatelessWidget {
  const ChatGroupHeaderRow({super.key, required this.members, this.selfId, this.style});

  final List<CollaborationParticipant> members;

  /// The viewer among [members], whose face is marked; none for somebody who is
  /// not one of them.
  final int? selfId;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Row(
      children: [
        Flexible(
          child: ChatGroupTitle(count: members.length, style: style),
        ),
        const SizedBox(width: 8),
        ExcludeSemantics(
          child: ParticipantStack(
            key: const ValueKey('chat-group-faces'),
            people: members,
            size: 18,
            limit: 4,
            surface: t.surface,
            selfId: selfId,
          ),
        ),
      ],
    );
  }
}

class _GroupHeader extends StatelessWidget {
  const _GroupHeader({required this.members});

  final List<CollaborationParticipant> members;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      alignment: Alignment.centerLeft,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: t.outline)),
      ),
      child: ChatGroupHeaderRow(members: members),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.compact, required this.grouped, required this.body});

  final bool compact;
  final bool grouped;
  final String body;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l10n = context.l10n;
    final note = grouped ? const _BeforeJoinNote() : null;
    if (!compact && note == null) {
      return KdEmptyState(
        icon: Icons.chat_bubble_outline_rounded,
        title: l10n.chatEmptyTitle,
        message: body,
      );
    }
    if (compact) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: KdTokens.s24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                body,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textTertiary),
              ),
              ?note,
            ],
          ),
        ),
      );
    }
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Flexible(
          child: KdEmptyState(
            icon: Icons.chat_bubble_outline_rounded,
            title: l10n.chatEmptyTitle,
            message: body,
          ),
        ),
        ?note,
        if (note != null) const SizedBox(height: KdTokens.s16),
      ],
    );
  }
}

/// What a person who joins late does not see.
class _BeforeJoinNote extends StatelessWidget {
  const _BeforeJoinNote();

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
      child: Text(
        context.l10n.chatBeforeJoin,
        key: const ValueKey('chat-before-join'),
        textAlign: TextAlign.center,
        style: Theme.of(
          context,
        ).textTheme.labelSmall!.copyWith(color: t.textTertiary, fontWeight: FontWeight.w400),
      ),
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

class _BubbleItem extends _Item {
  _BubbleItem(this.entry, {required this.firstInGroup, required this.lastInGroup});
  final ChatEntry entry;
  final bool firstInGroup;
  final bool lastInGroup;
}

List<_Item> _buildItems(List<ChatEntry> entries, {required bool grouped}) {
  final items = <_Item>[];
  for (var i = 0; i < entries.length; i++) {
    final m = entries[i];
    final prev = i > 0 ? entries[i - 1] : null;
    final next = i + 1 < entries.length ? entries[i + 1] : null;
    final newDay = prev == null || !_sameDay(prev.at, m.at);
    if (newDay) items.add(_DayItem(m.at));
    bool joins(ChatEntry a, ChatEntry b) =>
        a.mine == b.mine &&
        // In a group a run is one person's.
        (!grouped || a.sender?.id == b.sender?.id) &&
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
  const _MessageList({required this.entries, required this.grouped, required this.controller});

  final List<ChatEntry> entries;
  final bool grouped;
  final ScrollController controller;

  @override
  Widget build(BuildContext context) {
    final items = _buildItems(entries, grouped: grouped);
    // The note about what came before is the oldest line of the list.
    final extra = grouped ? 1 : 0;
    return SelectionArea(
      child: LayoutBuilder(
        builder: (context, box) => ListView.builder(
          controller: controller,
          // Newest message at the bottom; offset 0 is the bottom edge, so the
          // list stays pinned there while the user has not scrolled up.
          reverse: true,
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          itemCount: items.length + extra,
          itemBuilder: (context, index) {
            if (index == items.length) return const _BeforeJoinNote();
            final item = items[items.length - 1 - index];
            return switch (item) {
              _DayItem() => _DayDivider(day: item.day),
              _BubbleItem() => _Bubble(
                item: item,
                grouped: grouped,
                maxWidth: box.maxWidth * (grouped ? 0.72 : 0.8),
              ),
            };
          },
        ),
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
    if (_sameDay(day, now.subtract(const Duration(days: 1)))) {
      return l10n.chatYesterday;
    }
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

/// Width of the column the faces of a group stand in.
const double _faceColumn = 32;

class _Bubble extends StatelessWidget {
  const _Bubble({required this.item, required this.grouped, required this.maxWidth});

  final _BubbleItem item;
  final bool grouped;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    final m = item.entry;
    final mine = m.mine;
    final sender = m.sender;
    // Whose it is is told only while several people talk, and only of the others.
    final author = grouped && !mine ? sender : null;
    const r = Radius.circular(16);
    const tail = Radius.circular(4);
    final radius = BorderRadius.only(
      topLeft: r,
      topRight: r,
      bottomLeft: !mine && item.lastInGroup ? tail : r,
      bottomRight: mine && item.lastInGroup ? tail : r,
    );
    final name = author == null ? null : participantName(l10n, author);
    final bubble = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Semantics(
        container: true,
        // Said once, with who said it: the words inside are not read again.
        excludeSemantics: true,
        label: name != null
            ? l10n.chatIncomingPreview(name, m.text)
            : '${mine ? l10n.chatFromYou : ''} ${m.text}'.trim(),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: mine ? t.accent : t.surfaceSunken,
            borderRadius: radius,
            border: mine ? null : Border.all(color: t.outline),
          ),
          child: Text(
            m.text,
            style: text.bodyMedium!.copyWith(
              color: mine ? t.onAccent : t.textPrimary,
              height: 1.4,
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
    final padding = EdgeInsets.only(top: item.firstInGroup ? (author != null ? 12 : 8) : 2);
    if (author == null) {
      return Padding(
        padding: padding,
        child: Column(
          crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [bubble, ?time],
        ),
      );
    }
    return Padding(
      padding: padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // The face stands beside the first of a run; the rest keep its column.
          SizedBox(
            width: _faceColumn,
            child: item.firstInGroup
                ? Align(
                    alignment: Alignment.topLeft,
                    child: ParticipantAvatar(
                      key: ValueKey('chat-face-${author.id}'),
                      person: author,
                      size: 26,
                      surface: t.surface,
                    ),
                  )
                : null,
          ),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (item.firstInGroup)
                  Padding(
                    padding: const EdgeInsets.only(left: 2, bottom: 3, top: 1),
                    child: _AuthorLine(person: author, name: name!),
                  ),
                bubble,
                ?time,
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The name of whoever wrote, with a small label in their colour where they are
/// the person at the computer or an agent. Their face carries the colour.
class _AuthorLine extends StatelessWidget {
  const _AuthorLine({required this.person, required this.name});

  final CollaborationParticipant person;
  final String name;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l10n = context.l10n;
    final style = ParticipantStyle.of(context, person);
    final tag = switch (person.kind) {
      CollaborationParticipantKind.local => l10n.collabCursorOwnerLocal,
      CollaborationParticipantKind.agent => l10n.collabRoleAgent,
      CollaborationParticipantKind.remote => null,
    };
    // The person at the computer is "This computer" already; the tag says it too,
    // so the name is left to the face and the tag.
    final label = person.kind == CollaborationParticipantKind.local ? null : name;
    return Row(
      key: ValueKey('chat-author-${person.id}'),
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label != null)
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style:
                  Theme.of(
                    context,
                  ).textTheme.labelMedium!.copyWith(
                    color: t.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ),
        if (tag != null) ...[
          if (label != null) const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
            decoration: BoxDecoration(
              color: style.wash(t.surface, 0.16),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Text(
              tag,
              maxLines: 1,
              style: Theme.of(context).textTheme.labelSmall!.copyWith(
                color: t.textPrimary,
                fontWeight: FontWeight.w600,
                fontSize: 11,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Composer
// ---------------------------------------------------------------------------

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.focusNode,
    required this.failed,
    required this.tooFast,
    required this.compact,
    required this.onSend,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool failed;
  final bool tooFast;
  final bool compact;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (failed)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(l10n.chatSendFailed, style: text.bodySmall!.copyWith(color: t.danger)),
            ),
          // Not an error: the words are still in the box, the next try is fine.
          AnimatedSize(
            duration: KdTokens.fast,
            alignment: Alignment.bottomCenter,
            child: tooFast
                ? Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Semantics(
                      container: true,
                      liveRegion: true,
                      label: l10n.chatRateLimited,
                      excludeSemantics: true,
                      child: Row(
                        key: const ValueKey('chat-rate-note'),
                        children: [
                          Icon(Icons.hourglass_empty_rounded, size: 14, color: t.warning),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              l10n.chatRateLimited,
                              style: text.bodySmall!.copyWith(color: t.textSecondary),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  focusNode: focusNode,
                  minLines: 1,
                  maxLines: 5,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  style: text.bodyMedium,
                  decoration: InputDecoration(
                    hintText: l10n.chatComposerHint,
                    fillColor: t.surfaceSunken,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: controller,
                builder: (context, value, _) {
                  final enabled = value.text.trim().isNotEmpty;
                  return Tooltip(
                    message: l10n.chatSend,
                    child: FilledButton(
                      onPressed: enabled ? onSend : null,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.square(40),
                        fixedSize: const Size.square(40),
                        padding: EdgeInsets.zero,
                        shape: const CircleBorder(),
                      ),
                      child: Icon(
                        Icons.arrow_upward_rounded,
                        size: 20,
                        semanticLabel: l10n.chatSend,
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
          if (!compact) ...[
            const SizedBox(height: 6),
            Text(
              l10n.chatComposerShortcut,
              style: text.labelSmall!.copyWith(color: t.textTertiary, fontWeight: FontWeight.w400),
            ),
          ],
        ],
      ),
    );
  }
}
