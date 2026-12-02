import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'address_book_controller.dart';
import 'devices_widgets.dart';

/// Splits what the user typed into tags: commas (also full-width ones),
/// semicolons and spaces separate; empty pieces and repeats (any case) drop out.
List<String> parseTags(String input) {
  final seen = <String>{};
  final tags = <String>[];
  for (final piece in input.split(RegExp(r'[,，、;；\s]+'))) {
    final tag = piece.trim();
    if (tag.isNotEmpty && seen.add(tag.toLowerCase())) tags.add(tag);
  }
  return tags;
}

/// Asks for the name of a new address book and creates it.
Future<bool> showAddressBookNameDialog(BuildContext context, AddressBookController controller) =>
    _show(context, AddressBookNameDialog(controller: controller));

/// Adds a device to the chosen book, or edits [entry].
Future<bool> showAddressBookEntryDialog(
  BuildContext context,
  AddressBookController controller, {
  AddressBookEntry? entry,
}) => _show(context, AddressBookEntryDialog(controller: controller, entry: entry));

/// Asks before [run] deletes or removes something; it stays open while [run]
/// works and explains a failure.
Future<bool> showAddressBookConfirmDialog(
  BuildContext context, {
  required String title,
  required String body,
  required String confirmLabel,
  required Future<void> Function() run,
}) => _show(
  context,
  AddressBookConfirmDialog(title: title, body: body, confirmLabel: confirmLabel, run: run),
);

Future<bool> _show(BuildContext context, Widget dialog) async =>
    await showDialog<bool>(context: context, builder: (_) => dialog) ?? false;

/// The primary button of a dialog: a spinner replaces the label while busy.
class _SubmitButton extends StatelessWidget {
  const _SubmitButton({required this.label, required this.busy, required this.onPressed});

  final String label;
  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => FilledButton(
    onPressed: busy ? null : onPressed,
    child: busy
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [const ButtonSpinner(), const SizedBox(width: 8), Text(label)],
          )
        : Text(label),
  );
}

class _InlineError extends StatelessWidget {
  const _InlineError(this.message);

  final String message;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Padding(
      padding: const EdgeInsets.only(top: KdTokens.s12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, size: 16, color: t.danger),
          const SizedBox(width: KdTokens.s8),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.danger),
            ),
          ),
        ],
      ),
    );
  }
}

/// Name of a new address book.
class AddressBookNameDialog extends StatefulWidget {
  const AddressBookNameDialog({super.key, required this.controller});

  final AddressBookController controller;

  @override
  State<AddressBookNameDialog> createState() => _AddressBookNameDialogState();
}

class _AddressBookNameDialogState extends State<AddressBookNameDialog> {
  final TextEditingController _name = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final l = context.l10n;
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = l.addressBookNameRequired);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.controller.create(name);
      if (mounted) Navigator.of(context).pop(true);
    } on KdError catch (e) {
      if (!mounted) return;
      if (e.code == KdErrorCode.notSignedIn) {
        Navigator.of(context).pop(false);
        return;
      }
      setState(() {
        _busy = false;
        _error = e.code == 'invalid_argument' ? l.addressBookNameRequired : l.addressBookFailed;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return KdDialog(
      title: l.addressBookNew,
      icon: Icons.collections_bookmark_outlined,
      maxWidth: 420,
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: Text(l.actionCancel),
        ),
        _SubmitButton(
          label: l.addressBookCreate,
          busy: _busy,
          onPressed: () => unawaited(_submit()),
        ),
      ],
      child: TextField(
        controller: _name,
        autofocus: true,
        enabled: !_busy,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => unawaited(_submit()),
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        decoration: InputDecoration(
          labelText: l.addressBookNameLabel,
          hintText: l.addressBookNameHint,
          errorText: _error,
        ),
      ),
    );
  }
}

/// Device ID, alias, tags and note of an address-book entry.
class AddressBookEntryDialog extends StatefulWidget {
  const AddressBookEntryDialog({super.key, required this.controller, this.entry});

  final AddressBookController controller;

  /// The entry to edit; null adds a new one.
  final AddressBookEntry? entry;

  @override
  State<AddressBookEntryDialog> createState() => _AddressBookEntryDialogState();
}

class _AddressBookEntryDialogState extends State<AddressBookEntryDialog> {
  late final TextEditingController _id = TextEditingController(text: widget.entry?.deviceId);
  late final TextEditingController _alias = TextEditingController(text: widget.entry?.alias);
  late final TextEditingController _tags = TextEditingController(
    text: widget.entry?.tags.join(', '),
  );
  late final TextEditingController _note = TextEditingController(text: widget.entry?.note);
  bool _busy = false;
  String? _idError;
  String? _formError;

  bool get _editing => widget.entry != null;

  @override
  void dispose() {
    _id.dispose();
    _alias.dispose();
    _tags.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final l = context.l10n;
    final id = _id.text.trim();
    if (id.isEmpty) {
      setState(() => _idError = l.addressBookDeviceIdRequired);
      return;
    }
    setState(() {
      _busy = true;
      _idError = null;
      _formError = null;
    });
    final alias = _alias.text.trim();
    final note = _note.text.trim();
    final tags = parseTags(_tags.text);
    try {
      if (_editing) {
        await widget.controller.updateEntry(
          widget.entry!.id,
          alias: alias,
          tags: tags,
          note: note,
        );
      } else {
        await widget.controller.addEntry(
          deviceId: id,
          alias: alias.isEmpty ? null : alias,
          tags: tags,
          note: note.isEmpty ? null : note,
        );
      }
      if (mounted) Navigator.of(context).pop(true);
    } on KdError catch (e) {
      if (!mounted) return;
      if (e.code == KdErrorCode.notSignedIn) {
        Navigator.of(context).pop(false);
        return;
      }
      setState(() {
        _busy = false;
        if (e.code == KdErrorCode.exists) {
          _idError = l.addressBookExists;
        } else if (e.code == 'invalid_argument') {
          _formError = l.addressBookInvalid;
        } else {
          _formError = l.addressBookFailed;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    void clearErrors() {
      if (_idError != null || _formError != null) {
        setState(() {
          _idError = null;
          _formError = null;
        });
      }
    }

    return KdDialog(
      title: _editing ? l.addressBookEditTitle : l.addressBookAddDevice,
      icon: _editing ? Icons.edit_outlined : Icons.add_to_queue_rounded,
      maxWidth: 460,
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: Text(l.actionCancel),
        ),
        _SubmitButton(
          label: _editing ? l.actionSave : l.addressBookAddAction,
          busy: _busy,
          onPressed: () => unawaited(_submit()),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _id,
            autofocus: !_editing,
            enabled: !_busy,
            readOnly: _editing,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.next,
            onChanged: (_) => clearErrors(),
            decoration: InputDecoration(
              labelText: l.addressBookDeviceIdLabel,
              errorText: _idError,
              suffixIcon: _editing
                  ? Icon(Icons.lock_outline_rounded, size: 16, color: t.textTertiary)
                  : null,
            ),
          ),
          const SizedBox(height: KdTokens.s12),
          TextField(
            controller: _alias,
            autofocus: _editing,
            enabled: !_busy,
            textInputAction: TextInputAction.next,
            onChanged: (_) => clearErrors(),
            decoration: InputDecoration(labelText: l.addressBookAliasLabel),
          ),
          const SizedBox(height: KdTokens.s12),
          TextField(
            controller: _tags,
            enabled: !_busy,
            autocorrect: false,
            textInputAction: TextInputAction.next,
            onChanged: (_) => clearErrors(),
            onSubmitted: (_) => unawaited(_submit()),
            decoration: InputDecoration(
              labelText: l.addressBookTagsLabel,
              hintText: l.addressBookTagsHint,
            ),
          ),
          const SizedBox(height: KdTokens.s12),
          TextField(
            controller: _note,
            enabled: !_busy,
            minLines: 1,
            maxLines: 3,
            keyboardType: TextInputType.multiline,
            onChanged: (_) => clearErrors(),
            decoration: InputDecoration(labelText: l.addressBookNoteLabel),
          ),
          const SizedBox(height: KdTokens.s12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(Icons.lock_outline_rounded, size: 14, color: t.textTertiary),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l.addressBookNoPasswords,
                  style: text.bodySmall!.copyWith(color: t.textTertiary),
                ),
              ),
            ],
          ),
          if (_formError != null) _InlineError(_formError!),
        ],
      ),
    );
  }
}

/// Confirmation for deleting a book or removing an entry.
class AddressBookConfirmDialog extends StatefulWidget {
  const AddressBookConfirmDialog({
    super.key,
    required this.title,
    required this.body,
    required this.confirmLabel,
    required this.run,
  });

  final String title;
  final String body;
  final String confirmLabel;
  final Future<void> Function() run;

  @override
  State<AddressBookConfirmDialog> createState() => _AddressBookConfirmDialogState();
}

class _AddressBookConfirmDialogState extends State<AddressBookConfirmDialog> {
  bool _busy = false;
  String? _error;

  Future<void> _confirm() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.run();
      if (mounted) Navigator.of(context).pop(true);
    } on KdError catch (e) {
      if (!mounted) return;
      if (e.code == KdErrorCode.notSignedIn) {
        Navigator.of(context).pop(false);
        return;
      }
      setState(() {
        _busy = false;
        _error = context.l10n.addressBookFailed;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return KdDialog(
      title: widget.title,
      icon: Icons.delete_outline_rounded,
      tone: KdTone.danger,
      maxWidth: 440,
      actions: [
        TextButton(
          autofocus: true,
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: t.danger,
            foregroundColor: t.isDark ? const Color(0xFF2A0A12) : Colors.white,
          ),
          onPressed: _busy ? null : () => unawaited(_confirm()),
          child: _busy
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const ButtonSpinner(),
                    const SizedBox(width: 8),
                    Text(widget.confirmLabel),
                  ],
                )
              : Text(widget.confirmLabel),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            widget.body,
            style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
          ),
          if (_error != null) _InlineError(_error!),
        ],
      ),
    );
  }
}
