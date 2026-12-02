import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'settings_errors.dart';
import 'settings_lock.dart';

/// Longest PIN the core accepts.
const int kPinMaxLength = 12;

/// Shortest PIN the core accepts.
const int kPinMinLength = 4;

bool _validPin(String pin) => RegExp('^[0-9]{$kPinMinLength,$kPinMaxLength}\$').hasMatch(pin);

/// Asks for the PIN. True once the settings are unlocked.
Future<bool?> showUnlockSheet(BuildContext context) => showKdSheet<bool>(
  context,
  title: context.l10n.settingsLockUnlockTitle,
  builder: (_) => const _UnlockForm(),
);

/// Sets a new PIN, or changes the existing one (the caller has unlocked
/// already). True when a PIN was saved.
Future<bool?> showPinSheet(BuildContext context, {required bool changing}) => showKdSheet<bool>(
  context,
  title: changing ? context.l10n.settingsLockChangeTitle : context.l10n.settingsLockSetTitle,
  builder: (_) => _SetPinForm(changing: changing),
);

/// Confirms and removes the PIN (the caller has unlocked already).
Future<bool?> showRemovePinSheet(BuildContext context) => showKdSheet<bool>(
  context,
  title: context.l10n.settingsLockRemoveTitle,
  builder: (_) => const _RemovePinForm(),
);

/// Digits only, up to [kPinMaxLength], with a number keypad.
class _PinField extends StatelessWidget {
  const _PinField({
    required this.fieldKey,
    required this.controller,
    required this.label,
    required this.obscure,
    required this.onToggle,
    this.focusNode,
    this.errorText,
    this.helperText,
    this.autofocus = false,
    this.action = TextInputAction.done,
    this.onSubmitted,
    this.enabled = true,
  });

  final Key fieldKey;
  final TextEditingController controller;
  final String label;
  final bool obscure;
  final VoidCallback onToggle;
  final FocusNode? focusNode;
  final String? errorText;
  final String? helperText;
  final bool autofocus;
  final TextInputAction action;
  final ValueChanged<String>? onSubmitted;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return TextField(
      key: fieldKey,
      controller: controller,
      focusNode: focusNode,
      autofocus: autofocus,
      enabled: enabled,
      obscureText: obscure,
      enableSuggestions: false,
      autocorrect: false,
      keyboardType: TextInputType.number,
      textInputAction: action,
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(kPinMaxLength),
      ],
      onSubmitted: onSubmitted,
      decoration: InputDecoration(
        labelText: label,
        helperText: helperText,
        helperMaxLines: 2,
        errorText: errorText,
        errorMaxLines: 3,
        suffixIcon: IconButton(
          tooltip: obscure ? l.actionShow : l.actionHide,
          onPressed: onToggle,
          icon: Icon(obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
        ),
      ),
    );
  }
}

Widget _buttons({
  required BuildContext context,
  required String confirmLabel,
  required VoidCallback? onConfirm,
  required bool busy,
  Key? confirmKey,
  Color? confirmColor,
}) {
  final l = context.l10n;
  return Row(
    children: [
      Expanded(
        child: OutlinedButton(
          onPressed: busy ? null : () => Navigator.of(context).pop(),
          child: Text(l.actionCancel),
        ),
      ),
      const SizedBox(width: KdTokens.s12),
      Expanded(
        child: FilledButton(
          key: confirmKey,
          style: confirmColor == null
              ? null
              : FilledButton.styleFrom(backgroundColor: confirmColor),
          onPressed: onConfirm,
          child: busy
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2.4),
                )
              : Text(confirmLabel),
        ),
      ),
    ],
  );
}

class _UnlockForm extends StatefulWidget {
  const _UnlockForm();

  @override
  State<_UnlockForm> createState() => _UnlockFormState();
}

class _UnlockFormState extends State<_UnlockForm> {
  final TextEditingController _pin = TextEditingController();
  final FocusNode _focus = FocusNode();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _pin.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _pin.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool get _ready => _pin.text.length >= kPinMinLength;

  Future<void> _submit() async {
    final access = settingsLockAccess;
    if (!_ready || _busy || access == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await access.unlockSettings(_pin.text);
      if (mounted) Navigator.of(context).pop(true);
    } on KdError catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = settingsErrorText(context.l10n, e);
        if (e.code == KdErrorCode.wrongPassword) _pin.clear();
      });
      _focus.requestFocus();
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
          Text(
            l.settingsLockUnlockBody,
            style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
          ),
          const SizedBox(height: KdTokens.s16),
          _PinField(
            fieldKey: const ValueKey('unlock-pin'),
            controller: _pin,
            focusNode: _focus,
            label: l.settingsLockPinLabel,
            obscure: _obscure,
            onToggle: () => setState(() => _obscure = !_obscure),
            errorText: _error,
            autofocus: true,
            enabled: !_busy,
            onSubmitted: (_) => unawaited(_submit()),
          ),
          const SizedBox(height: KdTokens.s20),
          _buttons(
            context: context,
            confirmLabel: l.settingsLockUnlock,
            confirmKey: const ValueKey('unlock-submit'),
            onConfirm: _ready && !_busy ? () => unawaited(_submit()) : null,
            busy: _busy,
          ),
        ],
      ),
    );
  }
}

class _SetPinForm extends StatefulWidget {
  const _SetPinForm({required this.changing});

  final bool changing;

  @override
  State<_SetPinForm> createState() => _SetPinFormState();
}

class _SetPinFormState extends State<_SetPinForm> {
  final TextEditingController _pin = TextEditingController();
  final TextEditingController _confirm = TextEditingController();
  final FocusNode _confirmFocus = FocusNode();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _pin.addListener(() => setState(() => _error = null));
    _confirm.addListener(() => setState(() => _error = null));
  }

  @override
  void dispose() {
    _pin.dispose();
    _confirm.dispose();
    _confirmFocus.dispose();
    super.dispose();
  }

  bool get _pinBad => _pin.text.isNotEmpty && !_validPin(_pin.text);
  bool get _mismatch => _confirm.text.isNotEmpty && _confirm.text != _pin.text;
  bool get _valid => _validPin(_pin.text) && _confirm.text == _pin.text;

  Future<void> _save() async {
    final access = settingsLockAccess;
    if (!_valid || _busy || access == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final saved = await runUnlocked(context, () => access.setSettingsPin(_pin.text));
      if (!mounted) return;
      if (saved) {
        Navigator.of(context).pop(true);
      } else {
        setState(() => _busy = false);
      }
    } on KdError catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = settingsErrorText(context.l10n, e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _PinField(
            fieldKey: const ValueKey('new-pin'),
            controller: _pin,
            label: l.settingsLockNewPin,
            helperText: l.settingsLockPinHelp,
            errorText: _pinBad ? l.settingsLockPinInvalid : null,
            obscure: _obscure,
            onToggle: () => setState(() => _obscure = !_obscure),
            autofocus: true,
            enabled: !_busy,
            action: TextInputAction.next,
            onSubmitted: (_) => _confirmFocus.requestFocus(),
          ),
          const SizedBox(height: KdTokens.s12),
          _PinField(
            fieldKey: const ValueKey('confirm-pin'),
            controller: _confirm,
            focusNode: _confirmFocus,
            label: l.settingsLockConfirmPin,
            errorText: _mismatch ? l.settingsLockPinMismatch : _error,
            obscure: _obscure,
            onToggle: () => setState(() => _obscure = !_obscure),
            enabled: !_busy,
            onSubmitted: (_) => unawaited(_save()),
          ),
          const SizedBox(height: KdTokens.s20),
          _buttons(
            context: context,
            confirmLabel: l.actionSave,
            confirmKey: const ValueKey('pin-save'),
            onConfirm: _valid && !_busy ? () => unawaited(_save()) : null,
            busy: _busy,
          ),
        ],
      ),
    );
  }
}

class _RemovePinForm extends StatefulWidget {
  const _RemovePinForm();

  @override
  State<_RemovePinForm> createState() => _RemovePinFormState();
}

class _RemovePinFormState extends State<_RemovePinForm> {
  bool _busy = false;
  String? _error;

  Future<void> _remove() async {
    final access = settingsLockAccess;
    if (_busy || access == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final removed = await runUnlocked(context, () => access.setSettingsPin(null));
      if (!mounted) return;
      if (removed) {
        Navigator.of(context).pop(true);
      } else {
        setState(() => _busy = false);
      }
    } on KdError catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = settingsErrorText(context.l10n, e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l.settingsLockRemoveBody, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
          if (_error != null) ...[
            const SizedBox(height: KdTokens.s12),
            Text(_error!, style: text.bodyMedium!.copyWith(color: t.danger)),
          ],
          const SizedBox(height: KdTokens.s20),
          _buttons(
            context: context,
            confirmLabel: l.settingsLockRemoveAction,
            confirmKey: const ValueKey('pin-remove-confirm'),
            confirmColor: t.danger,
            onConfirm: _busy ? null : () => unawaited(_remove()),
            busy: _busy,
          ),
        ],
      ),
    );
  }
}
