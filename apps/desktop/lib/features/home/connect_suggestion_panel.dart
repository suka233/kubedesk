import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import 'home_styles.dart';

/// Rows the list shows before it scrolls.
const int kSuggestionVisibleRows = 5;
const double _kRowHeight = 56;

/// The floating list under the connect field: matching devices, a footer with
/// the keys, or a calm note when nothing matches.
class ConnectSuggestionPanel extends StatelessWidget {
  const ConnectSuggestionPanel({
    super.key,
    required this.items,
    required this.highlight,
    required this.onPick,
    required this.idLike,
    this.prompt = false,
    this.maxHeight,
  });

  /// Matching devices; empty shows the "no match" note.
  final List<ConnectCandidate> items;

  /// Row picked with the arrow keys.
  final int? highlight;
  final ValueChanged<ConnectCandidate> onPick;

  /// Whether the typed text could be an ID (then Enter still connects).
  final bool idLike;

  /// Enter did not connect because the choice is the user's: the footer asks
  /// to pick one.
  final bool prompt;

  /// Upper bound from the space left in the window.
  final double? maxHeight;

  /// What the footer says: how many devices match, or what to do about it.
  String _footer(AppLocalizations l) {
    if (highlight == null) {
      if (items.length > 1) return l.connectBoxChooseOne;
      if (prompt) return l.connectBoxPickOne;
    }
    return l.connectBoxCount(items.length);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final rows = items.length.clamp(1, kSuggestionVisibleRows);
    var listHeight = rows * _kRowHeight;
    if (maxHeight != null) listHeight = listHeight.clamp(_kRowHeight, maxHeight! - 40);
    return Container(
      decoration: BoxDecoration(
        color: t.surfaceRaised,
        borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
        border: Border.all(color: t.outlineStrong),
        boxShadow: [BoxShadow(color: t.scrim, blurRadius: 28, offset: const Offset(0, 10))],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(KdTokens.rControl + 1),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (items.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: KdTokens.s16,
                  vertical: KdTokens.s16,
                ),
                child: Semantics(
                  liveRegion: true,
                  child: Row(
                    children: [
                      Icon(Icons.search_off_rounded, size: 18, color: t.textTertiary),
                      const SizedBox(width: KdTokens.s12),
                      Expanded(
                        child: Text(
                          idLike ? l.connectBoxNoMatchId : l.connectBoxNoMatchName,
                          style: text.bodyMedium!.copyWith(color: t.textSecondary),
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: listHeight),
                child: Semantics(
                  container: true,
                  label: l.connectBoxListLabel,
                  child: ListView.builder(
                    key: const ValueKey('connect-suggestions-list'),
                    shrinkWrap: true,
                    padding: const EdgeInsets.all(KdTokens.s4),
                    itemExtent: _kRowHeight,
                    itemCount: items.length,
                    itemBuilder: (context, i) => CandidateRow(
                      key: ValueKey('candidate-${items[i].deviceId}'),
                      candidate: items[i],
                      selected: highlight == i,
                      onTap: () => onPick(items[i]),
                    ),
                  ),
                ),
              ),
            if (items.isNotEmpty) Divider(height: 1, color: t.outline),
            if (items.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: KdTokens.s16,
                  vertical: KdTokens.s8,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          _footer(l),
                          key: const ValueKey('connect-suggestions-footer'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodySmall!.copyWith(
                            color: prompt && highlight == null ? t.accent : t.textTertiary,
                            fontWeight: prompt && highlight == null ? FontWeight.w600 : null,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: KdTokens.s12),
                    ExcludeSemantics(
                      child: Text(
                        l.connectBoxKeys,
                        maxLines: 1,
                        style: text.bodySmall!.copyWith(color: t.textTertiary),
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
}

/// One matching device. Focus stays in the text field, so a row is not a
/// keyboard stop of its own; the arrow keys move [selected].
class CandidateRow extends StatefulWidget {
  const CandidateRow({
    super.key,
    required this.candidate,
    required this.selected,
    required this.onTap,
  });

  final ConnectCandidate candidate;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<CandidateRow> createState() => _CandidateRowState();
}

class _CandidateRowState extends State<CandidateRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final c = widget.candidate;
    final named =
        c.label.trim().isNotEmpty && c.label.trim().toLowerCase() != c.deviceId.toLowerCase();
    final source = candidateSourceLabel(l, c.source);
    final platform = c.platform;
    final status = switch (c.online) {
      true => l.homeRecentOnline,
      false => l.homeRecentOffline,
      null => null,
    };
    final fill = widget.selected ? t.accentSoft : (_hovered ? t.surfaceSunken : Colors.transparent);
    return Semantics(
      selected: widget.selected,
      button: true,
      onTap: widget.onTap,
      label: [
        if (named) c.label,
        c.deviceId,
        if (platform != null) platformName(l, platform),
        ?source,
        ?status,
      ].join(', '),
      child: ExcludeSemantics(
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: AnimatedContainer(
              duration: KdTokens.fast,
              padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
              decoration: BoxDecoration(
                color: fill,
                borderRadius: BorderRadius.circular(KdTokens.rControl),
              ),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: widget.selected ? t.surface : t.accentSoft,
                      borderRadius: BorderRadius.circular(KdTokens.rControl - 2),
                    ),
                    child: Icon(
                      platformIcon(platform ?? DevicePlatform.unknown),
                      size: 17,
                      color: t.accent,
                    ),
                  ),
                  const SizedBox(width: KdTokens.s12),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (named)
                          Text(
                            c.label.trim(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodyLarge!.copyWith(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                            ),
                          ),
                        Text(
                          c.deviceId,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: named
                              ? monoStyle(
                                  context,
                                  size: 12,
                                  weight: FontWeight.w400,
                                  color: t.textTertiary,
                                )
                              : monoStyle(context, size: 14, weight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: KdTokens.s12),
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (source != null) _SourceChip(label: source),
                      if (status != null) ...[
                        const SizedBox(height: 3),
                        _Status(label: status, online: c.online!),
                      ],
                    ],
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

class _SourceChip extends StatelessWidget {
  const _SourceChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rSmall),
        border: Border.all(color: t.outline),
      ),
      child: Text(
        label,
        maxLines: 1,
        style: Theme.of(context).textTheme.labelSmall!.copyWith(color: t.textSecondary),
      ),
    );
  }
}

class _Status extends StatelessWidget {
  const _Status({required this.label, required this.online});

  final String label;
  final bool online;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            color: online ? t.success : t.outlineStrong,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          maxLines: 1,
          style: Theme.of(context).textTheme.bodySmall!.copyWith(
            color: online ? t.success : t.textTertiary,
            fontSize: 11.5,
          ),
        ),
      ],
    );
  }
}

/// The word for where a candidate came from; null for a source this version
/// does not know.
String? candidateSourceLabel(AppLocalizations l, String source) => switch (source) {
  'id' => l.connectBoxSourceId,
  'alias' => l.connectBoxSourceAlias,
  'addressBook' => l.connectBoxSourceBook,
  'myDevice' => l.connectBoxSourceMine,
  'recent' => l.connectBoxSourceRecent,
  _ => null,
};
