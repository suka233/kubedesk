import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'settings_errors.dart';

/// The settings lock as the interface sees it: one shared state per client,
/// so every page that unlocks or locks agrees on what is shown. Everything is
/// read from the core; its notifications only tell the widgets to look again.
class SettingsLock extends ChangeNotifier {
  SettingsLock._(this._access) {
    // The stream ends with the client; nothing else has to cancel it.
    _access.settingsLockStateChanges.listen((_) => notifyListeners());
  }

  static final Expando<SettingsLock> _cache = Expando('SettingsLock');

  /// The lock of [client], or null when the client has no settings lock.
  static SettingsLock? of(KubeDeskClient client) {
    final access = client.hostSecurityAccess;
    if (access == null) return null;
    return _cache[client] ??= SettingsLock._(access);
  }

  final HostSecurityAccess _access;

  bool get hasPin => _access.hasSettingsPin;
  bool get locked => _access.settingsLocked;

  /// Time left before the unlock runs out, or null while locked, without a PIN,
  /// or when the core does not report a deadline.
  Duration? remaining(DateTime now) {
    final until = _access.settingsUnlockedUntil;
    if (locked || !hasPin || until == null) return null;
    final left = until.difference(now);
    return left > Duration.zero ? left : null;
  }

  void lockNow() => _access.lockSettings();
}

/// Makes sure the settings are unlocked before something that cannot be
/// retried halfway (a dialog) opens. Returns false when the user gave up.
Future<bool> ensureUnlocked(BuildContext context) async {
  final lock = SettingsLock.of(KubeDeskClient.instance);
  if (lock == null || !lock.locked) return true;
  return showSettingsUnlockDialog(context);
}

/// Runs [action]. If the core reports that the settings are locked, asks for
/// the PIN once and runs it again. Returns false when the user gave up
/// unlocking; every other error is rethrown.
Future<bool> runUnlocked(BuildContext context, Future<void> Function() action) async {
  try {
    await action();
    return true;
  } on KdError catch (error) {
    if (error.code != KdErrorCode.settingsLocked) rethrow;
  }
  if (!context.mounted || !await showSettingsUnlockDialog(context)) return false;
  await action();
  return true;
}

/// Asks for the PIN and unlocks. Returns whether the settings are unlocked now.
Future<bool> showSettingsUnlockDialog(BuildContext context) async {
  final ok = await showDialog<bool>(context: context, builder: (_) => const _UnlockDialog());
  return ok == true;
}

class _UnlockDialog extends StatefulWidget {
  const _UnlockDialog();

  @override
  State<_UnlockDialog> createState() => _UnlockDialogState();
}

class _UnlockDialogState extends State<_UnlockDialog> {
  final TextEditingController _pin = TextEditingController();
  bool _busy = false;
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || _pin.text.isEmpty) return;
    final access = KubeDeskClient.instance.hostSecurityAccess;
    if (access == null) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await access.unlockSettings(_pin.text);
      if (mounted) Navigator.of(context).pop(true);
    } on KdError catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = settingsErrorText(context.l10n, error);
        if (error.code == KdErrorCode.wrongPassword) _pin.clear();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return KdDialog(
      title: l.settingsUnlockTitle,
      icon: Icons.lock_open_rounded,
      maxWidth: 400,
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          key: const ValueKey('settings-unlock-submit'),
          onPressed: _busy || _pin.text.isEmpty ? null : () => unawaited(_submit()),
          child: _busy
              ? SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2.2, color: t.textTertiary),
                )
              : Text(l.settingsUnlockAction),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            l.settingsUnlockBody,
            style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
          ),
          const SizedBox(height: KdTokens.s16),
          TextField(
            key: const ValueKey('settings-unlock-pin'),
            controller: _pin,
            autofocus: true,
            enabled: !_busy,
            obscureText: _obscure,
            keyboardType: TextInputType.number,
            enableSuggestions: false,
            autocorrect: false,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(12),
            ],
            textInputAction: TextInputAction.done,
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: (_) => unawaited(_submit()),
            decoration: InputDecoration(
              labelText: l.settingsLockPinLabel,
              errorText: _error,
              suffixIcon: IconButton(
                tooltip: _obscure ? l.actionShow : l.actionHide,
                onPressed: () => setState(() => _obscure = !_obscure),
                icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A banner at the top of the settings page while the settings are locked.
class SettingsLockBanner extends StatelessWidget {
  const SettingsLockBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final lock = SettingsLock.of(KubeDeskClient.instance);
    if (lock == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: lock,
      builder: (context, _) {
        if (!lock.locked) return const SizedBox.shrink();
        final l = context.l10n;
        return Padding(
          padding: const EdgeInsets.only(bottom: KdTokens.s16),
          child: KdBanner(
            key: const ValueKey('settings-lock-banner'),
            tone: KdTone.warning,
            icon: Icons.lock_outline_rounded,
            title: l.settingsLockedBannerTitle,
            message: l.settingsLockedBannerBody,
            actions: [
              FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(64, KdTokens.compactControlHeight),
                ),
                onPressed: () => unawaited(showSettingsUnlockDialog(context)),
                child: Text(l.settingsUnlockAction),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// A small lock shown next to settings that need the PIN while it is locked.
class ProtectedMark extends StatelessWidget {
  const ProtectedMark({super.key});

  @override
  Widget build(BuildContext context) {
    final lock = SettingsLock.of(KubeDeskClient.instance);
    if (lock == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: lock,
      builder: (context, _) {
        if (!lock.locked) return const SizedBox.shrink();
        final l = context.l10n;
        return Tooltip(
          message: l.settingsLockedMarkTip,
          child: Semantics(
            label: l.settingsLockedMarkTip,
            child: Icon(Icons.lock_outline_rounded, size: 15, color: context.kd.warning),
          ),
        );
      },
    );
  }
}
