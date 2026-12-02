import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/home_styles.dart';
import '../home/recent_actions.dart';
import 'address_book_controller.dart';
import 'devices_widgets.dart';

/// Lets the user pick devices from the recent connections and adds them to the
/// book the [controller] shows. Completes with how many devices were added.
Future<int> showAddFromRecentDialog(
  BuildContext context,
  AddressBookController controller,
) async =>
    await showDialog<int>(
      context: context,
      builder: (_) => AddFromRecentDialog(controller: controller),
    ) ??
    0;

enum _Outcome { added, failed }

class AddFromRecentDialog extends StatefulWidget {
  const AddFromRecentDialog({super.key, required this.controller});

  final AddressBookController controller;

  @override
  State<AddFromRecentDialog> createState() => _AddFromRecentDialogState();
}

class _AddFromRecentDialogState extends State<AddFromRecentDialog> {
  late final List<RecentConnection> _recents = sortedRecents(
    KubeDeskClient.instance.currentRecentConnections,
  );
  late final Set<String> _inBook = {
    for (final e in widget.controller.entries ?? const <AddressBookEntry>[])
      e.deviceId.toLowerCase(),
  };
  final Set<String> _picked = {};
  final Map<String, _Outcome> _outcomes = {};
  bool _busy = false;
  String? _message;
  int _added = 0;

  String _key(RecentConnection r) => r.peerId.toLowerCase();

  bool _available(RecentConnection r) => !_inBook.contains(_key(r));

  Iterable<RecentConnection> get _choices => _recents.where(_available);

  void _toggle(RecentConnection r, bool on) => setState(() {
    on ? _picked.add(_key(r)) : _picked.remove(_key(r));
    _message = null;
  });

  Future<void> _add() async {
    if (_busy || _picked.isEmpty) return;
    final l = context.l10n;
    setState(() {
      _busy = true;
      _message = null;
    });
    final chosen = [
      for (final r in _recents)
        if (_picked.contains(_key(r))) r,
    ];
    for (final r in chosen) {
      try {
        await widget.controller.addEntry(
          deviceId: r.peerId,
          alias: r.alias.trim().isEmpty ? null : r.alias.trim(),
        );
        _outcomes[_key(r)] = _Outcome.added;
        _inBook.add(_key(r));
        _picked.remove(_key(r));
        _added++;
      } on KdError catch (e) {
        if (!mounted) return;
        if (e.code == KdErrorCode.notSignedIn) {
          Navigator.of(context).pop(_added);
          return;
        }
        if (e.code == KdErrorCode.exists) {
          _inBook.add(_key(r));
          _picked.remove(_key(r));
        } else {
          _outcomes[_key(r)] = _Outcome.failed;
        }
      }
      if (!mounted) return;
      setState(() {});
    }
    if (!mounted) return;
    final failed = _picked.length;
    if (failed == 0) {
      Navigator.of(context).pop(_added);
      return;
    }
    setState(() {
      _busy = false;
      _message = l.bookPickerPartial(_added, failed);
    });
  }

  String _addLabel(AppLocalizations l) =>
      _picked.isEmpty ? l.addressBookAddAction : l.bookPickerAdd(_picked.length);

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final book = widget.controller.selected;
    final choices = _choices.toList();
    final allPicked = choices.isNotEmpty && choices.every((r) => _picked.contains(_key(r)));
    return KdDialog(
      title: l.bookPickerTitle,
      icon: Icons.history_rounded,
      maxWidth: 480,
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(_added),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          onPressed: _busy || _picked.isEmpty ? null : () => unawaited(_add()),
          child: _busy
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const ButtonSpinner(),
                    const SizedBox(width: 8),
                    Text(_addLabel(l)),
                  ],
                )
              : Text(_addLabel(l)),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (book != null)
            Padding(
              padding: const EdgeInsets.only(bottom: KdTokens.s12),
              child: Text(
                l.bookPickerSubtitle(book.name),
                style: text.bodyMedium!.copyWith(color: t.textSecondary),
              ),
            ),
          if (_recents.isEmpty || choices.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
              child: KdEmptyState(
                icon: Icons.history_rounded,
                title: l.bookPickerEmptyTitle,
                message: _recents.isEmpty ? l.bookPickerNoRecentBody : l.bookPickerEmptyBody,
              ),
            )
          else ...[
            if (choices.length > 1)
              _PickRow(
                key: const ValueKey('picker-select-all'),
                title: l.bookPickerSelectAll,
                checked: allPicked,
                enabled: !_busy,
                onChanged: (on) => setState(() {
                  for (final r in choices) {
                    on ? _picked.add(_key(r)) : _picked.remove(_key(r));
                  }
                  _message = null;
                }),
              ),
            for (final r in _recents)
              _PickRow(
                key: ValueKey('picker-${r.peerId}'),
                entry: r,
                checked: _picked.contains(_key(r)),
                enabled: !_busy && _available(r),
                note: switch (_outcomes[_key(r)]) {
                  _Outcome.added => (l.bookPickerAdded, false),
                  _Outcome.failed => (l.bookPickerFailed, true),
                  null => _available(r) ? null : (l.bookPickerAlready, false),
                },
                onChanged: (on) => _toggle(r, on),
              ),
            if (_picked.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: KdTokens.s8, left: KdTokens.s8),
                child: Text(
                  l.bookPickerSelected(_picked.length),
                  style: text.bodySmall!.copyWith(color: t.textTertiary),
                ),
              ),
          ],
          if (_message != null)
            Padding(
              padding: const EdgeInsets.only(top: KdTokens.s12),
              child: Semantics(
                liveRegion: true,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.error_outline_rounded, size: 16, color: t.danger),
                    const SizedBox(width: KdTokens.s8),
                    Expanded(
                      child: Text(_message!, style: text.bodySmall!.copyWith(color: t.danger)),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A checkbox row for one recent device, or the "select all" row when [entry]
/// is null. [note] is a short status at the end (text, whether it is an error).
class _PickRow extends StatelessWidget {
  const _PickRow({
    super.key,
    this.entry,
    this.title,
    required this.checked,
    required this.enabled,
    required this.onChanged,
    this.note,
  });

  final RecentConnection? entry;
  final String? title;
  final bool checked;
  final bool enabled;
  final ValueChanged<bool> onChanged;
  final (String, bool)? note;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final r = entry;
    final label = r == null ? title! : recentTitle(l, r);
    return Semantics(
      checked: checked,
      enabled: enabled,
      label: r == null ? label : '$label, ${r.peerId}${note == null ? '' : ', ${note!.$1}'}',
      child: ExcludeSemantics(
        child: InkWell(
          borderRadius: BorderRadius.circular(KdTokens.rControl),
          onTap: enabled ? () => onChanged(!checked) : null,
          child: Container(
            constraints: BoxConstraints(minHeight: r == null ? 40 : 56),
            padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8, vertical: 4),
            child: Row(
              children: [
                Checkbox(
                  value: checked,
                  onChanged: enabled ? (v) => onChanged(v ?? false) : null,
                ),
                const SizedBox(width: KdTokens.s4),
                if (r != null) ...[
                  DeviceAvatar(platform: r.platform, online: r.online, dimmed: !enabled),
                  const SizedBox(width: KdTokens.s12),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodyLarge!.copyWith(
                          fontSize: 14,
                          fontWeight: r == null ? FontWeight.w500 : FontWeight.w600,
                          color: enabled ? t.textPrimary : t.textTertiary,
                        ),
                      ),
                      if (r != null)
                        Text(
                          r.peerId,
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
                if (note != null) ...[
                  const SizedBox(width: KdTokens.s8),
                  Text(
                    note!.$1,
                    style: text.bodySmall!.copyWith(color: note!.$2 ? t.danger : t.textTertiary),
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
