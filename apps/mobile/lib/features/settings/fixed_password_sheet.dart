import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'fraud_note.dart';
import 'settings_errors.dart';
import 'settings_lock.dart';

/// Shortest fixed password the sheet accepts.
const int kMinFixedPasswordLength = 6;

enum _Outcome { saved, removed }

/// Bottom sheet for setting, changing or removing the fixed password. Shows a
/// toast on [context] when something changed.
Future<void> showFixedPasswordSheet(BuildContext context) async {
  final l = context.l10n;
  final outcome = await showKdSheet<_Outcome>(
    context,
    title: l.settingsFixedPasswordDialogTitle,
    builder: (_) => const _FixedPasswordForm(),
  );
  if (outcome == null || !context.mounted) return;
  showKdToast(
    context,
    outcome == _Outcome.saved ? l.settingsFixedPasswordSaved : l.settingsFixedPasswordCleared,
  );
}

class _FixedPasswordForm extends StatefulWidget {
  const _FixedPasswordForm();

  @override
  State<_FixedPasswordForm> createState() => _FixedPasswordFormState();
}

class _FixedPasswordFormState extends State<_FixedPasswordForm> {
  final TextEditingController _password = TextEditingController();
  final TextEditingController _confirm = TextEditingController();
  final FocusNode _confirmFocus = FocusNode();
  bool _obscure = true;
  bool _confirmingRemove = false;
  bool _busy = false;
  String? _failure;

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
  bool get _mismatch => _confirm.text.isNotEmpty && _confirm.text != _password.text;
  bool get _valid =>
      _password.text.length >= kMinFixedPasswordLength && _confirm.text == _password.text;

  /// Runs a fixed-password change behind the settings lock and closes the sheet
  /// with [outcome] once it went through.
  Future<void> _apply(Future<void> Function() change, _Outcome outcome) async {
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      final done = await runUnlocked(context, change);
      if (!mounted) return;
      if (done) {
        Navigator.of(context).pop(outcome);
      } else {
        setState(() => _busy = false);
      }
    } on KdError catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _failure = settingsErrorText(context.l10n, e);
        });
      }
    }
  }

  Future<void> _save() async {
    if (!_valid || _busy) return;
    await _apply(() => _client.setFixedPassword(_password.text), _Outcome.saved);
  }

  Future<void> _remove() => _apply(() => _client.setFixedPassword(null), _Outcome.removed);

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
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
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
            obscureText: _obscure,
            enableSuggestions: false,
            autocorrect: false,
            textInputAction: TextInputAction.next,
            onSubmitted: (_) => _confirmFocus.requestFocus(),
            decoration: InputDecoration(
              labelText: l.settingsFixedPasswordNew,
              errorText: _tooShort
                  ? l.settingsFixedPasswordTooShort(kMinFixedPasswordLength)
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
          if (_failure != null) ...[
            const SizedBox(height: KdTokens.s12),
            Text(
              _failure!,
              key: const ValueKey('fixed-password-failure'),
              style: text.bodyMedium!.copyWith(color: t.danger),
            ),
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
                  key: const ValueKey('fixed-password-save'),
                  onPressed: _valid && !_busy ? () => unawaited(_save()) : null,
                  child: Text(l.actionSave),
                ),
              ),
            ],
          ),
          if (_client.hasFixedPassword) ...[
            const SizedBox(height: KdTokens.s16),
            const Divider(),
            const SizedBox(height: KdTokens.s12),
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
                          key: const ValueKey('remove-confirm-button'),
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
