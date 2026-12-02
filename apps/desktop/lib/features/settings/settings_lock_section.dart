import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/second_clock.dart';
import 'settings_errors.dart';
import 'settings_lock.dart';
import 'settings_widgets.dart';

/// "Settings lock": set, change or remove the PIN, and lock again at once.
/// Renders nothing when the client has no settings lock.
class SettingsLockSection extends StatelessWidget {
  const SettingsLockSection({super.key});

  @override
  Widget build(BuildContext context) {
    final lock = SettingsLock.of(KubeDeskClient.instance);
    if (lock == null) return const SizedBox.shrink();
    final l = context.l10n;
    return Padding(
      padding: const EdgeInsets.only(top: KdTokens.s24),
      child: SettingsSection(
        title: l.settingsLockSection,
        children: [_LockTile(lock: lock)],
      ),
    );
  }
}

class _LockTile extends StatelessWidget {
  const _LockTile({required this.lock});

  final SettingsLock lock;

  Future<void> _setPin(BuildContext context) async {
    // Changing an existing PIN needs the current one first.
    if (!await ensureUnlocked(context) || !context.mounted) return;
    final changed = await showSettingsPinDialog(context, changing: lock.hasPin);
    if (changed && context.mounted) {
      showKdToast(context, context.l10n.settingsLockPinSaved);
    }
  }

  Future<void> _clearPin(BuildContext context) async {
    if (!await ensureUnlocked(context) || !context.mounted) return;
    final l = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => KdDialog(
        title: l.settingsLockClearTitle,
        icon: Icons.lock_reset_rounded,
        tone: KdTone.danger,
        maxWidth: 420,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l.actionCancel),
          ),
          FilledButton(
            key: const ValueKey('settings-lock-clear-confirm'),
            style: FilledButton.styleFrom(backgroundColor: context.kd.danger),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l.settingsLockClearAction),
          ),
        ],
        child: Text(l.settingsLockClearBody),
      ),
    );
    if (ok != true || !context.mounted) return;
    final access = KubeDeskClient.instance.hostSecurityAccess!;
    try {
      await runUnlocked(context, () => access.setSettingsPin(null));
      if (context.mounted) showKdToast(context, l.settingsLockPinCleared);
    } on KdError catch (error) {
      if (context.mounted) showKdToast(context, settingsErrorText(l, error), tone: KdTone.danger);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: lock,
    builder: (context, _) {
      final l = context.l10n;
      final t = context.kd;
      final text = Theme.of(context).textTheme;
      final hasPin = lock.hasPin;
      final locked = lock.locked;
      final status = !hasPin
          ? KdStatusPill(
              key: const ValueKey('settings-lock-status'),
              label: l.settingsLockStatusOff,
            )
          : locked
          ? KdStatusPill(
              key: const ValueKey('settings-lock-status'),
              label: l.settingsLockStatusLocked,
              tone: KdTone.warning,
              icon: Icons.lock_outline_rounded,
            )
          : SecondTicker(
              builder: (context, now) {
                final left = lock.remaining(now);
                return KdStatusPill(
                  key: const ValueKey('settings-lock-status'),
                  label: left == null
                      ? l.settingsLockStatusUnlocked
                      : l.settingsLockStatusUnlockedLeft(_clock(left)),
                  tone: KdTone.success,
                  icon: Icons.lock_open_rounded,
                );
              },
            );
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    l.settingsLockTitle,
                    style: text.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w500),
                  ),
                ),
                const SizedBox(width: KdTokens.s12),
                ConstrainedBox(constraints: const BoxConstraints(maxWidth: 240), child: status),
              ],
            ),
            const SizedBox(height: 2),
            Text(l.settingsLockHint, style: text.bodySmall!.copyWith(color: t.textTertiary)),
            const SizedBox(height: KdTokens.s12),
            Wrap(
              spacing: KdTokens.s8,
              runSpacing: KdTokens.s8,
              children: [
                if (!hasPin)
                  FilledButton(
                    key: const ValueKey('settings-lock-set'),
                    onPressed: () => unawaited(_setPin(context)),
                    child: Text(l.settingsLockSetAction),
                  )
                else ...[
                  OutlinedButton(
                    key: const ValueKey('settings-lock-change'),
                    onPressed: () => unawaited(_setPin(context)),
                    child: Text(l.settingsLockChangeAction),
                  ),
                  if (!locked)
                    OutlinedButton.icon(
                      key: const ValueKey('settings-lock-now'),
                      onPressed: () {
                        lock.lockNow();
                        showKdToast(context, l.settingsLockedToast);
                      },
                      icon: const Icon(Icons.lock_outline_rounded, size: 17),
                      label: Text(l.settingsLockNowAction),
                    ),
                  TextButton(
                    key: const ValueKey('settings-lock-clear'),
                    style: TextButton.styleFrom(foregroundColor: t.danger),
                    onPressed: () => unawaited(_clearPin(context)),
                    child: Text(l.settingsLockClearAction),
                  ),
                ],
              ],
            ),
          ],
        ),
      );
    },
  );

  static String _clock(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}

/// The dialog that sets a new PIN, or replaces the current one when [changing].
/// Returns true when a PIN was saved.
Future<bool> showSettingsPinDialog(BuildContext context, {required bool changing}) async {
  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => _PinDialog(changing: changing),
  );
  return saved == true;
}

class _PinDialog extends StatefulWidget {
  const _PinDialog({required this.changing});

  final bool changing;

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final TextEditingController _pin = TextEditingController();
  final TextEditingController _confirm = TextEditingController();
  final FocusNode _confirmFocus = FocusNode();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _pin.addListener(() => setState(() {}));
    _confirm.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _pin.dispose();
    _confirm.dispose();
    _confirmFocus.dispose();
    super.dispose();
  }

  bool get _lengthOk => _pin.text.length >= 4 && _pin.text.length <= 12;
  bool get _tooShort => _pin.text.isNotEmpty && _pin.text.length < 4;
  bool get _mismatch => _confirm.text.isNotEmpty && _confirm.text != _pin.text;
  bool get _valid => _lengthOk && _confirm.text == _pin.text;

  Future<void> _save() async {
    if (!_valid || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final access = KubeDeskClient.instance.hostSecurityAccess!;
    try {
      final done = await runUnlocked(context, () => access.setSettingsPin(_pin.text));
      if (!mounted) return;
      if (done) {
        Navigator.of(context).pop(true);
      } else {
        setState(() => _busy = false);
      }
    } on KdError catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error.code == KdErrorCode.invalidArgument
            ? context.l10n.settingsLockPinInvalid
            : settingsErrorText(context.l10n, error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final formatters = [
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(12),
    ];
    return KdDialog(
      title: widget.changing ? l.settingsLockChangeTitle : l.settingsLockSetTitle,
      icon: Icons.pin_outlined,
      maxWidth: 420,
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          key: const ValueKey('settings-pin-save'),
          onPressed: _valid && !_busy ? () => unawaited(_save()) : null,
          child: Text(l.actionSave),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            l.settingsLockPinRequirement,
            style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
          ),
          const SizedBox(height: KdTokens.s16),
          TextField(
            key: const ValueKey('settings-pin-new'),
            controller: _pin,
            autofocus: true,
            enabled: !_busy,
            obscureText: _obscure,
            keyboardType: TextInputType.number,
            inputFormatters: formatters,
            enableSuggestions: false,
            autocorrect: false,
            textInputAction: TextInputAction.next,
            onSubmitted: (_) => _confirmFocus.requestFocus(),
            decoration: InputDecoration(
              labelText: l.settingsLockPinNew,
              errorText: _tooShort ? l.settingsLockPinInvalid : null,
              suffixIcon: IconButton(
                tooltip: _obscure ? l.actionShow : l.actionHide,
                onPressed: () => setState(() => _obscure = !_obscure),
                icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
              ),
            ),
          ),
          const SizedBox(height: KdTokens.s12),
          TextField(
            key: const ValueKey('settings-pin-confirm'),
            controller: _confirm,
            focusNode: _confirmFocus,
            enabled: !_busy,
            obscureText: _obscure,
            keyboardType: TextInputType.number,
            inputFormatters: formatters,
            enableSuggestions: false,
            autocorrect: false,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => unawaited(_save()),
            decoration: InputDecoration(
              labelText: l.settingsLockPinConfirm,
              errorText: _mismatch ? l.settingsLockPinMismatch : _error,
            ),
          ),
        ],
      ),
    );
  }
}
