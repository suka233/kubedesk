import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import 'device_tile.dart';
import 'home_styles.dart';

/// Rows of height [kCandidateRowHeight] shown at most; more rows scroll.
const int kCandidateMaxRows = 5;

/// Height of one suggestion, large enough for a finger.
const double kCandidateRowHeight = 56;

/// Whether [text] reads like a device ID (letters, digits, `-` and `_`), as
/// opposed to a name or an alias, which may hold spaces and any script.
bool looksLikeDeviceId(String text) => RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(text.trim());

/// The ID to connect to for [text] when no device matched: digits typed in
/// groups ("482 907 133") count as one ID, anything else is used as typed.
String typedPeerId(String text) {
  final trimmed = text.trim();
  return RegExp(r'^[0-9 ]+$').hasMatch(trimmed) ? trimmed.replaceAll(' ', '') : trimmed;
}

/// What "go" does with the typed text.
enum EnterOutcome {
  /// Connect to the one device whose ID, alias or name is what was typed.
  device,

  /// Connect with the typed text as the ID.
  typedId,

  /// Keep the list and ask the user to tap a device.
  choose,

  /// Nothing matches and the text is no ID.
  notFound,
}

/// The decision for "go". [exact] is the device to connect to when the answer
/// is [EnterOutcome.device].
///
/// A device is connected without a tap only when the lookup says the text is
/// exactly its ID, alias or name ([ConnectCandidate.matchKind], which ignores
/// case and the spaces around the text) and no other device matched exactly
/// too. A match of the beginning only never is: it may be another device than
/// the one meant. Then an ID-like text is connected as typed, and anything else
/// is left to the user to pick from the list.
({EnterOutcome outcome, ConnectCandidate? exact}) decideEnter(
  String text,
  List<ConnectCandidate> found,
) {
  final exact = [
    for (final c in found)
      if (c.matchKind == ConnectMatchKind.exact) c,
  ];
  if (exact.length == 1) return (outcome: EnterOutcome.device, exact: exact.single);
  if (exact.length > 1) return (outcome: EnterOutcome.choose, exact: null);
  if (looksLikeDeviceId(text) || RegExp(r'^[0-9 ]+$').hasMatch(text.trim())) {
    return (outcome: EnterOutcome.typedId, exact: null);
  }
  return (
    outcome: found.isEmpty ? EnterOutcome.notFound : EnterOutcome.choose,
    exact: null,
  );
}

/// Looks up the devices that match the text of the ID field while the user
/// types, and answers what pressing "go" should do.
class ConnectCandidates extends ChangeNotifier {
  ConnectCandidates(this._field, {this.debounce = const Duration(milliseconds: 150)}) {
    _field.addListener(_onText);
    _onText();
  }

  final TextEditingController _field;
  final Duration debounce;

  Timer? _timer;
  int _generation = 0;
  String _query = '';
  String? _suppressed;
  ({String text, Future<List<ConnectCandidate>> result})? _pending;
  bool _disposed = false;

  /// What matched [resolvedFor]; empty while nothing was looked up.
  List<ConnectCandidate> items = const [];

  /// The text [items] belong to, or null while a lookup is due or running.
  String? resolvedFor;

  /// The text the user typed, trimmed.
  String get query => _query;

  void _onText() {
    final text = _field.text.trim();
    if (text == _query) return;
    _query = text;
    _timer?.cancel();
    _generation++;
    if (text == _suppressed) {
      _clear();
      return;
    }
    _suppressed = null;
    if (text.isEmpty || GuestShare.looksLikeLink(text)) {
      _clear();
      return;
    }
    // Keep the old suggestions on screen while the next lookup is due, so the
    // list does not blink on every key.
    resolvedFor = null;
    notifyListeners();
    _timer = Timer(debounce, () => unawaited(_lookup(text)));
  }

  void _clear() {
    if (items.isEmpty && resolvedFor == null) return;
    items = const [];
    resolvedFor = null;
    notifyListeners();
  }

  Future<List<ConnectCandidate>> _fetch(String text) async {
    try {
      return await KubeDeskClient.instance.connectTargets.resolveConnectTarget(text);
    } on Object {
      // No lookup available (offline account, unsupported client): the user
      // can still connect with what was typed.
      return const [];
    }
  }

  Future<List<ConnectCandidate>> _lookup(String text) {
    final generation = _generation;
    final result = _fetch(text);
    _pending = (text: text, result: result);
    unawaited(
      result.then((found) {
        if (_disposed || generation != _generation || _query != text) return;
        items = found;
        resolvedFor = text;
        _pending = null;
        notifyListeners();
      }),
    );
    return result;
  }

  /// The devices matching [text] right now: the answer already on screen, the
  /// lookup under way, or a new lookup that skips the wait for more typing.
  Future<List<ConnectCandidate>> candidatesFor(String text) {
    final trimmed = text.trim();
    if (resolvedFor == trimmed) return Future.value(items);
    final pending = _pending;
    if (pending != null && pending.text == trimmed) return pending.result;
    _timer?.cancel();
    return _lookup(trimmed);
  }

  /// Puts [id] into the field without suggesting anything for it: the user has
  /// just chosen it.
  void choose(String id) {
    final text = id.trim();
    _timer?.cancel();
    _generation++;
    _suppressed = text;
    _query = text;
    _field.value = TextEditingValue(
      text: id,
      selection: TextSelection.collapsed(offset: id.length),
    );
    _clear();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _field.removeListener(_onText);
    super.dispose();
  }
}

/// The suggestions under the ID field: a caption and one row per device, or a
/// calm line when nothing matches.
class ConnectCandidateList extends StatelessWidget {
  const ConnectCandidateList({
    super.key,
    required this.candidates,
    required this.onPick,
    this.notFound = false,
    this.pickHint = false,
    this.maxRows = kCandidateMaxRows,
  });

  final ConnectCandidates candidates;
  final ValueChanged<ConnectCandidate> onPick;

  /// The user pressed Connect with a name that matches nothing.
  final bool notFound;

  /// The user pressed Go and the choice among the matches is theirs.
  final bool pickHint;
  final int maxRows;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final items = candidates.items;
    final query = candidates.query;
    Widget? child;
    if (items.isNotEmpty) {
      final rows = items.length < maxRows ? items.length : maxRows;
      final scrolls = items.length > maxRows;
      child = _Panel(
        key: const ValueKey('candidate-list'),
        child: Semantics(
          container: true,
          label: l.targetsCandList,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    KdTokens.s12,
                    KdTokens.s8,
                    KdTokens.s12,
                    KdTokens.s4,
                  ),
                  child: Text(
                    pickHint
                        ? (items.length > 1 ? l.targetsCandPick : l.targetsCandPickOne)
                        : l.targetsCandCount(items.length),
                    style: text.labelMedium!.copyWith(
                      color: pickHint ? t.accent : t.textTertiary,
                      fontWeight: pickHint ? FontWeight.w600 : null,
                    ),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: rows * kCandidateRowHeight),
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  physics: scrolls
                      ? const ClampingScrollPhysics()
                      : const NeverScrollableScrollPhysics(),
                  itemCount: items.length,
                  separatorBuilder: (_, _) =>
                      Divider(height: 1, indent: KdTokens.s12, color: t.outline),
                  itemBuilder: (context, i) => _CandidateRow(
                    key: ValueKey('candidate-${items[i].deviceId}'),
                    candidate: items[i],
                    onTap: () => onPick(items[i]),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    } else if (candidates.resolvedFor == query && query.isNotEmpty) {
      final idLike = looksLikeDeviceId(query);
      final message = notFound && !idLike
          ? l.targetsCandNotFound(query)
          : (idLike ? l.targetsCandNone : l.targetsCandNoneName);
      final warn = notFound && !idLike;
      child = Semantics(
        liveRegion: warn,
        child: Padding(
          key: const ValueKey('candidate-none'),
          padding: const EdgeInsets.symmetric(horizontal: KdTokens.s4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  warn ? Icons.error_outline_rounded : Icons.search_off_rounded,
                  size: 16,
                  color: warn ? t.danger : t.textTertiary,
                ),
              ),
              const SizedBox(width: KdTokens.s8),
              Expanded(
                child: Text(
                  message,
                  style: text.bodySmall!.copyWith(color: warn ? t.danger : t.textTertiary),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return AnimatedSize(
      duration: KdTokens.medium,
      curve: KdTokens.curve,
      alignment: Alignment.topCenter,
      child: child == null
          ? const SizedBox(width: double.infinity)
          : Padding(
              padding: const EdgeInsets.only(top: KdTokens.s8),
              child: child,
            ),
    );
  }
}

/// A sunken, outlined surface that also hosts the ink of its rows.
class _Panel extends StatelessWidget {
  const _Panel({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Material(
      color: t.surfaceSunken,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
        side: BorderSide(color: t.outline),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

class _CandidateRow extends StatelessWidget {
  const _CandidateRow({super.key, required this.candidate, required this.onTap});

  final ConnectCandidate candidate;
  final VoidCallback onTap;

  static String? _sourceLabel(AppLocalizations l, String source) => switch (source) {
    'id' => l.targetsCandSourceId,
    'alias' => l.targetsCandSourceAlias,
    'addressBook' => l.targetsCandSourceAddressBook,
    'myDevice' => l.targetsCandSourceMyDevice,
    'recent' => l.targetsCandSourceRecent,
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final id = candidate.deviceId;
    final named = hasDistinctName(candidate.label, id);
    final source = _sourceLabel(l, candidate.source);
    final online = candidate.online;
    final platform = candidate.platform;
    final status = online == null ? null : (online ? l.homeRecentOnline : l.homeRecentOffline);
    final idStyle = monoStyle(
      context,
      size: 12,
      weight: FontWeight.w400,
      color: t.textSecondary,
      letterSpacing: 0,
    );
    return Semantics(
      button: true,
      excludeSemantics: true,
      onTap: onTap,
      label: [
        if (named) candidate.label.trim(),
        id,
        if (platform != null) platformName(l, platform),
        ?source,
        ?status,
      ].join(', '),
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: kCandidateRowHeight),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              KdTokens.s12,
              KdTokens.s4,
              KdTokens.s12,
              KdTokens.s4,
            ),
            child: Row(
              children: [
                DeviceTile(
                  icon: platformIcon(platform ?? DevicePlatform.unknown),
                  online: online,
                  ring: t.surfaceSunken,
                  fill: t.surface,
                ),
                const SizedBox(width: KdTokens.s12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        named ? candidate.label.trim() : id,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: named
                            ? text.bodyLarge!.copyWith(fontWeight: FontWeight.w600)
                            : monoStyle(context, size: 15, weight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          if (named)
                            Flexible(
                              child: Text(
                                id,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: idStyle,
                              ),
                            ),
                          if (named && source != null) const SizedBox(width: KdTokens.s8),
                          if (source != null) _SourceTag(label: source),
                        ],
                      ),
                    ],
                  ),
                ),
                if (status != null) ...[
                  const SizedBox(width: KdTokens.s8),
                  Text(
                    status,
                    style: text.labelMedium!.copyWith(
                      color: online! ? t.success : t.textTertiary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SourceTag extends StatelessWidget {
  const _SourceTag({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: t.surface,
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
