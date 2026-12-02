import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';

/// Longest alias the dialog accepts.
const int kRecentAliasMaxLength = 64;

/// The client's alias and pin operations, or null when it has none.
ConnectTargets? connectTargetsOrNull() {
  final client = KubeDeskClient.instance;
  return client is ConnectTargets ? client as ConnectTargets : null;
}

/// Recent entries in display order: pinned first, then the most recent
/// connection first. Entries that compare equal keep their order.
List<RecentConnection> sortedRecents(List<RecentConnection> items) {
  final indexed = [for (var i = 0; i < items.length; i++) (i, items[i])];
  indexed.sort((a, b) {
    if (a.$2.pinned != b.$2.pinned) return a.$2.pinned ? -1 : 1;
    final byTime = b.$2.lastConnectedAt.compareTo(a.$2.lastConnectedAt);
    return byTime != 0 ? byTime : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
}

/// What the user sees for [entry]: the local alias, else the device's own name.
String recentTitle(AppLocalizations l, RecentConnection entry) => entry.alias.trim().isNotEmpty
    ? entry.alias.trim()
    : deviceDisplayName(l, name: entry.name, id: entry.peerId, platform: entry.platform);

/// Asks for a local alias for [entry] and saves it; an empty alias removes it.
Future<void> editRecentAlias(BuildContext context, RecentConnection entry) async {
  final targets = connectTargetsOrNull();
  if (targets == null) return;
  final l = context.l10n;
  final saved = await showDialog<String>(
    context: context,
    builder: (_) => _AliasDialog(entry: entry, targets: targets),
  );
  if (saved == null || !context.mounted) return;
  showKdToast(context, saved.isEmpty ? l.recentAliasCleared : l.recentAliasSaved);
}

/// Pins or unpins [entry] and says what went wrong, if anything.
Future<void> toggleRecentPinned(BuildContext context, RecentConnection entry) async {
  final targets = connectTargetsOrNull();
  if (targets == null) return;
  final l = context.l10n;
  try {
    await targets.setRecentPinned(entry.peerId, !entry.pinned);
  } on KdError catch (e) {
    if (context.mounted) {
      showKdToast(
        context,
        e.code == KdErrorCode.notFound ? l.recentGone : l.recentPinFailed,
        tone: KdTone.danger,
      );
    }
  }
}

class _AliasDialog extends StatefulWidget {
  const _AliasDialog({required this.entry, required this.targets});

  final RecentConnection entry;
  final ConnectTargets targets;

  @override
  State<_AliasDialog> createState() => _AliasDialogState();
}

class _AliasDialogState extends State<_AliasDialog> {
  late final TextEditingController _alias = TextEditingController(text: widget.entry.alias);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _alias.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    final l = context.l10n;
    final alias = _alias.text.trim();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.targets.setRecentAlias(widget.entry.peerId, alias);
      if (mounted) Navigator.of(context).pop(alias);
    } on KdError catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = switch (e.code) {
          KdErrorCode.invalidArgument => l.recentAliasInvalid,
          KdErrorCode.notFound => l.recentGone,
          _ => l.recentAliasFailed,
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final e = widget.entry;
    return KdDialog(
      title: l.recentAliasTitle,
      icon: Icons.label_outline_rounded,
      maxWidth: 440,
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          onPressed: _busy ? null : () => unawaited(_save()),
          child: Text(l.actionSave),
        ),
      ],
      child: TextField(
        controller: _alias,
        autofocus: true,
        enabled: !_busy,
        textInputAction: TextInputAction.done,
        inputFormatters: [LengthLimitingTextInputFormatter(kRecentAliasMaxLength)],
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        onSubmitted: (_) => unawaited(_save()),
        decoration: InputDecoration(
          labelText: l.recentAliasLabel,
          helperText: l.recentAliasHelper(
            deviceDisplayName(l, name: e.name, id: e.peerId, platform: e.platform),
            e.peerId,
          ),
          helperMaxLines: 3,
          errorText: _error,
        ),
      ),
    );
  }
}
