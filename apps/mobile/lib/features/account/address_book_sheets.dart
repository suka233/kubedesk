import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../home/device_tile.dart';
import '../home/home_styles.dart';
import 'add_to_address_book.dart' show addressBookErrorText;
import 'address_book_controller.dart';

/// Longest alias or book name that can be typed.
const int kBookTextMaxLength = 64;

/// The inline words of a failed write, shown under a form.
class _ErrorLine extends StatelessWidget {
  const _ErrorLine({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Semantics(
      liveRegion: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(Icons.error_outline_rounded, size: 16, color: t.danger),
          ),
          const SizedBox(width: KdTokens.s8),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.danger),
            ),
          ),
        ],
      ),
    );
  }
}

/// Asks to confirm a removal. Completes with true when confirmed.
Future<bool> confirmBookChange(
  BuildContext context, {
  required String title,
  required String body,
  required String action,
}) async {
  final ok = await showKdSheet<bool>(
    context,
    title: title,
    builder: (sheet) => ConfirmChangeBody(
      body: body,
      action: action,
      onCancel: () => Navigator.of(sheet).pop(false),
      onConfirm: () => Navigator.of(sheet).pop(true),
    ),
  );
  return ok == true;
}

/// The content of the question [confirmBookChange] asks: [body], Cancel and the danger-coloured
/// [action].
class ConfirmChangeBody extends StatelessWidget {
  const ConfirmChangeBody({
    super.key,
    required this.body,
    required this.action,
    required this.onCancel,
    required this.onConfirm,
  });

  final String body;
  final String action;
  final VoidCallback onCancel;
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          body,
          style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: context.kd.textSecondary),
        ),
        const SizedBox(height: KdTokens.s20),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: onCancel,
                child: Text(context.l10n.actionCancel),
              ),
            ),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: FilledButton(
                key: const ValueKey('book-confirm'),
                style: FilledButton.styleFrom(backgroundColor: context.kd.danger),
                onPressed: onConfirm,
                child: Text(action),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

/// One text field with Cancel and a primary button; pops with the trimmed text.
/// [submit] does the work and may throw a [KdError], which is shown below.
class BookTextSheet extends StatefulWidget {
  const BookTextSheet({
    super.key,
    required this.label,
    required this.action,
    required this.submit,
    this.initial = '',
    this.hint,
    this.helper,
    this.icon,
    this.allowEmpty = false,
  });

  final String label;
  final String action;
  final String initial;
  final String? hint;
  final String? helper;
  final IconData? icon;

  /// Whether an empty text can be saved (it clears the alias).
  final bool allowEmpty;
  final Future<void> Function(String text) submit;

  @override
  State<BookTextSheet> createState() => _BookTextSheetState();
}

class _BookTextSheetState extends State<BookTextSheet> {
  late final TextEditingController _text = TextEditingController(text: widget.initial);
  bool _busy = false;
  KdError? _error;

  String get _value => _text.text.trim();
  bool get _ready =>
      !_busy && (widget.allowEmpty ? _value != widget.initial.trim() : _value.isNotEmpty);

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() => _error = null));
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_ready) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.submit(_value);
      if (mounted) Navigator.of(context).pop(_value);
    } on KdError catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const ValueKey('book-text'),
            controller: _text,
            enabled: !_busy,
            autofocus: true,
            maxLength: kBookTextMaxLength,
            buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => unawaited(_save()),
            decoration: InputDecoration(
              labelText: widget.label,
              hintText: widget.hint,
              prefixIcon: widget.icon == null ? null : Icon(widget.icon),
            ),
          ),
          if (widget.helper != null) ...[
            const SizedBox(height: KdTokens.s8),
            Text(
              widget.helper!,
              style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textTertiary),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: KdTokens.s12),
            _ErrorLine(key: const ValueKey('book-error'), text: addressBookErrorText(l, _error!)),
          ],
          const SizedBox(height: KdTokens.s20),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : () => Navigator.of(context).pop(),
                  child: Text(l.actionCancel),
                ),
              ),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: FilledButton(
                  key: const ValueKey('book-text-save'),
                  onPressed: _ready ? () => unawaited(_save()) : null,
                  child: _busy
                      ? SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2.2, color: t.textTertiary),
                        )
                      : Text(widget.action),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// What the book sheet asks for.
enum BookSheetResult { create, delete }

/// Content of the sheet that chooses the book to show, with the actions to make
/// a new one or delete the chosen one. Pops with the chosen book, or with a
/// [BookSheetResult].
class BookChoiceSheet extends StatelessWidget {
  const BookChoiceSheet({super.key, required this.controller});

  final AddressBookController controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final books = controller.books ?? const <AddressBook>[];
    final selected = controller.selected;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          KdListGroup(
            children: [
              for (final b in books)
                Semantics(
                  inMutuallyExclusiveGroup: true,
                  selected: b.id == selected?.id,
                  child: KdNavRow(
                    key: ValueKey('book-${b.id}'),
                    icon: Icons.collections_bookmark_outlined,
                    title: b.name,
                    trailing: b.id == selected?.id
                        ? Icon(Icons.check_rounded, color: t.accent)
                        : const SizedBox(width: 24),
                    onTap: () => Navigator.of(context).pop(b),
                  ),
                ),
            ],
          ),
          const SizedBox(height: KdTokens.s12),
          KdListGroup(
            children: [
              KdNavRow(
                key: const ValueKey('book-new'),
                icon: Icons.create_new_folder_outlined,
                title: l.addressBookCreate,
                onTap: () => Navigator.of(context).pop(BookSheetResult.create),
              ),
              if (selected != null)
                KdNavRow(
                  key: const ValueKey('book-delete'),
                  icon: Icons.delete_outline_rounded,
                  tone: KdTone.danger,
                  title: l.addressBookDelete,
                  onTap: () => Navigator.of(context).pop(BookSheetResult.delete),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

enum _Outcome { added, failed }

/// Content of the sheet that picks devices from the recent connections and adds
/// them to the book [controller] shows. Pops with how many were added.
class RecentPickerSheet extends StatefulWidget {
  const RecentPickerSheet({super.key, required this.controller});

  final AddressBookController controller;

  @override
  State<RecentPickerSheet> createState() => _RecentPickerSheetState();
}

class _RecentPickerSheetState extends State<RecentPickerSheet> {
  late final List<RecentConnection> _recents = [
    for (final pinned in [true, false])
      ...KubeDeskClient.instance.currentRecentConnections.where((r) => r.pinned == pinned),
  ];
  late final Set<String> _inBook = {
    for (final e in widget.controller.entries ?? const <AddressBookEntry>[])
      e.deviceId.toLowerCase(),
  };
  final Set<String> _picked = {};
  final Map<String, _Outcome> _outcomes = {};
  bool _busy = false;
  String? _message;
  int _added = 0;

  static String _key(RecentConnection r) => r.peerId.toLowerCase();

  bool _available(RecentConnection r) => !_inBook.contains(_key(r));

  /// The alias to save: the one given locally, else the device's own name when
  /// it says more than the ID.
  static String? _aliasFor(RecentConnection r) {
    final alias = r.alias.trim();
    if (alias.isNotEmpty) return alias;
    return hasDistinctName(r.name, r.peerId) ? r.name.trim() : null;
  }

  Future<void> _add() async {
    if (_busy || _picked.isEmpty) return;
    final l = context.l10n;
    setState(() {
      _busy = true;
      _message = null;
    });
    for (final r in [
      for (final r in _recents)
        if (_picked.contains(_key(r))) r,
    ]) {
      try {
        await widget.controller.addEntry(deviceId: r.peerId, alias: _aliasFor(r));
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
    if (_picked.isEmpty) {
      Navigator.of(context).pop(_added);
      return;
    }
    setState(() {
      _busy = false;
      _message = l.addressBookPickerPartial(_added, _picked.length);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final book = widget.controller.selected;
    final choices = _recents.where(_available).toList();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (book != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s8),
            child: Text(
              l.addressBookPickerSubtitle(book.name),
              style: text.bodyMedium!.copyWith(color: t.textSecondary),
            ),
          ),
        if (choices.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: KdTokens.s16),
            child: KdEmptyState(
              icon: Icons.history_rounded,
              title: l.homeRecentEmptyTitle,
              message: _recents.isEmpty ? l.addressBookPickerNoRecent : l.addressBookPickerAllIn,
            ),
          )
        else
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s8),
              child: KdListGroup(
                children: [
                  for (final r in _recents)
                    _PickRow(
                      key: ValueKey('pick-${r.peerId}'),
                      recent: r,
                      checked: _picked.contains(_key(r)),
                      enabled: !_busy && _available(r),
                      note: switch (_outcomes[_key(r)]) {
                        _Outcome.added => (l.addressBookPickerAdded, false),
                        _Outcome.failed => (l.addressBookPickerFailed, true),
                        null => _available(r) ? null : (l.addressBookPickerAlready, false),
                      },
                      onChanged: (on) => setState(() {
                        on ? _picked.add(_key(r)) : _picked.remove(_key(r));
                        _message = null;
                      }),
                    ),
                ],
              ),
            ),
          ),
        if (_message != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s20, KdTokens.s4, KdTokens.s20, 0),
            child: _ErrorLine(key: const ValueKey('pick-message'), text: _message!),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            KdTokens.s20,
            KdTokens.s12,
            KdTokens.s20,
            KdTokens.s16,
          ),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : () => Navigator.of(context).pop(_added),
                  child: Text(l.actionCancel),
                ),
              ),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: FilledButton(
                  key: const ValueKey('pick-add'),
                  onPressed: _busy || _picked.isEmpty ? null : () => unawaited(_add()),
                  child: _busy
                      ? SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2.2, color: t.textTertiary),
                        )
                      : Text(
                          l.addressBookPickerAdd(_picked.length),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PickRow extends StatelessWidget {
  const _PickRow({
    super.key,
    required this.recent,
    required this.checked,
    required this.enabled,
    required this.onChanged,
    this.note,
  });

  final RecentConnection recent;
  final bool checked;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  /// A short status at the end (text, whether it is an error).
  final (String, bool)? note;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final r = recent;
    final name = r.alias.trim().isNotEmpty
        ? r.alias.trim()
        : deviceDisplayName(l, name: r.name, id: r.peerId, platform: r.platform);
    return Semantics(
      checked: checked,
      enabled: enabled,
      label: '$name, ${r.peerId}${note == null ? '' : ', ${note!.$1}'}',
      excludeSemantics: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: enabled ? () => onChanged(!checked) : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 64),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                KdTokens.s4,
                KdTokens.s8,
                KdTokens.s16,
                KdTokens.s8,
              ),
              child: Row(
                children: [
                  Checkbox(
                    value: checked,
                    onChanged: enabled ? (v) => onChanged(v ?? false) : null,
                  ),
                  DeviceTile(icon: platformIcon(r.platform), online: r.online),
                  const SizedBox(width: KdTokens.s12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodyLarge!.copyWith(
                            fontWeight: FontWeight.w600,
                            color: enabled ? t.textPrimary : t.textTertiary,
                          ),
                        ),
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: r.peerId,
                                style: monoStyle(
                                  context,
                                  size: 12,
                                  weight: FontWeight.w400,
                                  color: t.textTertiary,
                                  letterSpacing: 0,
                                ),
                              ),
                              if (note != null)
                                TextSpan(
                                  text: ' · ${note!.$1}',
                                  style: text.bodySmall!.copyWith(
                                    color: note!.$2 ? t.danger : t.textTertiary,
                                  ),
                                ),
                            ],
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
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
