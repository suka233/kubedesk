import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'settings_errors.dart';
import 'settings_fraud_note.dart';
import 'settings_lock.dart';

/// Shortest fixed password the dialog accepts.
const int kMinFixedPasswordLength = 6;
const _minServicePasswordBytes = 8;
const _maxServicePasswordBytes = 4096;

enum _Outcome { saved, removed }

/// Dialog for setting, changing or removing the fixed password.
Future<void> showFixedPasswordDialog(BuildContext context) async {
  if (!await ensureUnlocked(context) || !context.mounted) return;
  final outcome = await showDialog<_Outcome>(
    context: context,
    builder: (context) => const _FixedPasswordDialog(),
  );
  if (outcome == null || !context.mounted) return;
  final l = context.l10n;
  showKdToast(
    context,
    outcome == _Outcome.saved ? l.settingsFixedPasswordSaved : l.settingsFixedPasswordCleared,
  );
}

/// Asks for confirmation, then clears the fixed password. Returns whether it
/// was cleared.
Future<bool> confirmClearFixedPassword(BuildContext context) async {
  if (!await ensureUnlocked(context) || !context.mounted) return false;
  final l = context.l10n;
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => KdDialog(
      title: l.settingsFixedPasswordClearTitle,
      icon: Icons.lock_reset_rounded,
      tone: KdTone.danger,
      maxWidth: 420,
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(l.actionCancel)),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: context.kd.danger),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l.settingsFixedPasswordClearAction),
        ),
      ],
      child: Text(l.settingsFixedPasswordClearBody),
    ),
  );
  if (ok != true || !context.mounted) return false;
  try {
    if (!await runUnlocked(context, () => KubeDeskClient.instance.setFixedPassword(null))) {
      return false;
    }
  } on KdError catch (error) {
    if (context.mounted) showKdToast(context, settingsErrorText(l, error), tone: KdTone.danger);
    return false;
  }
  if (context.mounted) showKdToast(context, l.settingsFixedPasswordCleared);
  return true;
}

class _FixedPasswordDialog extends StatefulWidget {
  const _FixedPasswordDialog();

  @override
  State<_FixedPasswordDialog> createState() => _FixedPasswordDialogState();
}

class _FixedPasswordDialogState extends State<_FixedPasswordDialog> {
  final TextEditingController _password = TextEditingController();
  final TextEditingController _confirm = TextEditingController();
  final FocusNode _confirmFocus = FocusNode();
  bool _obscure = true;
  bool _confirmingRemove = false;
  bool _busy = false;
  String? _error;

  KubeDeskClient get _client => KubeDeskClient.instance;

  @override
  void initState() {
    super.initState();
    _password.addListener(() => setState(() {}));
    _confirm.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    _confirmFocus.dispose();
    super.dispose();
  }

  bool get _tooShort =>
      _password.text.isNotEmpty && _password.text.length < kMinFixedPasswordLength;
  bool get _invalidServiceLength {
    if (_client.hostPanel?.hostBackend != HostBackend.service) return false;
    final length = utf8.encode(_password.text).length;
    return length < _minServicePasswordBytes || length > _maxServicePasswordBytes;
  }

  bool get _mismatch => _confirm.text.isNotEmpty && _confirm.text != _password.text;
  bool get _valid =>
      _password.text.length >= kMinFixedPasswordLength &&
      _confirm.text == _password.text &&
      !_invalidServiceLength;

  Future<void> _store(String? password, _Outcome outcome) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final done = await runUnlocked(context, () => _client.setFixedPassword(password));
      if (!mounted) return;
      if (done) {
        Navigator.of(context).pop(outcome);
      } else {
        setState(() => _busy = false);
      }
    } on KdError catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = settingsErrorText(context.l10n, error);
        });
      }
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    if (!_valid) {
      setState(() {});
      return;
    }
    await _store(_password.text, _Outcome.saved);
  }

  Future<void> _remove() => _store(null, _Outcome.removed);

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final obscureToggle = IconButton(
      tooltip: _obscure ? l.actionShow : l.actionHide,
      onPressed: () => setState(() => _obscure = !_obscure),
      icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
    );
    return KdDialog(
      title: l.settingsFixedPasswordDialogTitle,
      icon: Icons.password_rounded,
      maxWidth: 440,
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          onPressed: _valid && !_busy ? () => unawaited(_save()) : null,
          child: Text(l.actionSave),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          FraudNote(
            key: const ValueKey('fixed-password-fraud-note'),
            message: l.settingsFraudNoteFixed,
          ),
          const SizedBox(height: KdTokens.s16),
          Text(
            l.settingsFixedPasswordRequirement(kMinFixedPasswordLength),
            style: text.bodyMedium!.copyWith(color: t.textSecondary),
          ),
          const SizedBox(height: KdTokens.s16),
          TextField(
            key: const ValueKey('fixed-password'),
            controller: _password,
            autofocus: true,
            obscureText: _obscure,
            enableSuggestions: false,
            autocorrect: false,
            textInputAction: TextInputAction.next,
            onSubmitted: (_) => _confirmFocus.requestFocus(),
            decoration: InputDecoration(
              labelText: l.settingsFixedPasswordNew,
              errorText: _tooShort
                  ? l.settingsFixedPasswordTooShort(kMinFixedPasswordLength)
                  : _password.text.isNotEmpty && _invalidServiceLength
                  ? l.settingsFixedPasswordServiceLength(
                      _minServicePasswordBytes,
                      _maxServicePasswordBytes,
                    )
                  : null,
              suffixIcon: obscureToggle,
            ),
          ),
          const SizedBox(height: KdTokens.s12),
          TextField(
            key: const ValueKey('fixed-password-confirm'),
            controller: _confirm,
            focusNode: _confirmFocus,
            obscureText: _obscure,
            enableSuggestions: false,
            autocorrect: false,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => unawaited(_save()),
            decoration: InputDecoration(
              labelText: l.settingsFixedPasswordConfirm,
              errorText: _mismatch ? l.settingsFixedPasswordMismatch : null,
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: KdTokens.s12),
            Text(_error!, style: text.bodySmall!.copyWith(color: t.danger)),
          ],
          if (_client.hasFixedPassword) ...[
            const SizedBox(height: KdTokens.s16),
            const Divider(),
            const SizedBox(height: KdTokens.s8),
            AnimatedSwitcher(
              duration: KdTokens.fast,
              child: _confirmingRemove
                  ? KdBanner(
                      key: const ValueKey('remove-confirm'),
                      tone: KdTone.danger,
                      title: l.settingsFixedPasswordClearTitle,
                      message: l.settingsFixedPasswordClearBody,
                      actions: [
                        FilledButton(
                          style: FilledButton.styleFrom(backgroundColor: t.danger),
                          onPressed: _busy ? null : () => unawaited(_remove()),
                          child: Text(l.settingsFixedPasswordClearAction),
                        ),
                        OutlinedButton(
                          onPressed: () => setState(() => _confirmingRemove = false),
                          child: Text(l.settingsFixedPasswordKeep),
                        ),
                      ],
                    )
                  : Align(
                      key: const ValueKey('remove-button'),
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        style: TextButton.styleFrom(foregroundColor: t.danger),
                        onPressed: () => setState(() => _confirmingRemove = true),
                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                        label: Text(l.settingsFixedPasswordRemove),
                      ),
                    ),
            ),
          ],
        ],
      ),
    );
  }
}
