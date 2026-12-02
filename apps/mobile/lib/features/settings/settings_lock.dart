import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'pin_sheets.dart';

/// The settings lock of the running client; null when it has none.
HostSecurityAccess? get settingsLockAccess => KubeDeskClient.instance.hostSecurityAccess;

/// Where the countdown of an unlock reads the time. Tests replace it.
abstract final class SettingsLockClock {
  static DateTime Function() now = DateTime.now;
}

/// Asks for the PIN when the settings are locked. True when the settings are
/// open afterwards, false when the user cancelled.
Future<bool> ensureUnlocked(BuildContext context) async {
  final access = settingsLockAccess;
  if (access == null || !access.settingsLocked) return true;
  return await showUnlockSheet(context) ?? false;
}

/// Runs a protected change: unlocks first when needed and, if the unlock ran out
/// while the change was prepared, asks again and retries once. Returns false
/// when the user cancelled the unlock; other errors reach the caller.
Future<bool> runUnlocked(BuildContext context, Future<void> Function() action) async {
  if (!await ensureUnlocked(context)) return false;
  try {
    await action();
    return true;
  } on KdError catch (e) {
    if (e.code != KdErrorCode.settingsLocked) rethrow;
    if (!context.mounted || !await ensureUnlocked(context)) return false;
    await action();
    return true;
  }
}

/// Lock state for the widgets of the settings page: whether a PIN exists,
/// whether the settings are locked right now and when an unlock runs out. All
/// of it is read from the core; its notifications (including each PIN write)
/// only tell the widgets to look again.
class SettingsLockView extends ChangeNotifier {
  SettingsLockView() : _access = settingsLockAccess {
    _sub = _access?.settingsLockStateChanges.listen((_) => notifyListeners());
  }

  final HostSecurityAccess? _access;
  StreamSubscription<SettingsLockState>? _sub;

  bool get available => _access != null;
  bool get hasPin => _access?.hasSettingsPin ?? false;
  bool get locked => _access?.settingsLocked ?? false;

  /// Time left before the unlock runs out, or null while locked, without a PIN,
  /// or when the core does not report a deadline.
  Duration? remaining(DateTime now) {
    final until = _access?.settingsUnlockedUntil;
    if (!hasPin || locked || until == null) return null;
    final left = until.difference(now);
    return left > Duration.zero ? left : null;
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }
}

/// Small "Locked" tag for the title of a protected group.
class LockedBadge extends StatelessWidget {
  const LockedBadge({super.key});

  @override
  Widget build(BuildContext context) => KdStatusPill(
    key: const ValueKey('locked-badge'),
    label: context.l10n.settingsLockedBadge,
    icon: Icons.lock_outline_rounded,
    tone: KdTone.warning,
  );
}

/// Top-of-page notice while the settings are locked.
class SettingsLockBanner extends StatelessWidget {
  const SettingsLockBanner({super.key, required this.view});

  final SettingsLockView view;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: view,
      builder: (context, _) => AnimatedSize(
        duration: KdTokens.medium,
        curve: KdTokens.curve,
        alignment: Alignment.topCenter,
        child: !(view.hasPin && view.locked)
            ? const SizedBox(width: double.infinity)
            : Padding(
                padding: const EdgeInsets.only(bottom: KdTokens.s16),
                child: KdBanner(
                  key: const ValueKey('settings-lock-banner'),
                  tone: KdTone.warning,
                  icon: Icons.lock_outline_rounded,
                  title: l.settingsLockBannerTitle,
                  message: l.settingsLockBannerBody,
                  actions: [
                    FilledButton(
                      key: const ValueKey('settings-lock-banner-unlock'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(96, kdMinTouchTarget),
                      ),
                      onPressed: () => unawaited(_unlock(context)),
                      child: Text(l.settingsLockUnlock),
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  Future<void> _unlock(BuildContext context) async {
    await ensureUnlocked(context);
  }
}

/// Status of the settings lock with the actions to set, change, remove or
/// apply it.
class SettingsLockSection extends StatelessWidget {
  const SettingsLockSection({super.key, required this.view});

  final SettingsLockView view;

  Future<void> _setPin(BuildContext context, {required bool changing}) async {
    // Changing the PIN needs the old one first.
    if (changing && !await ensureUnlocked(context)) return;
    if (!context.mounted) return;
    final saved = await showPinSheet(context, changing: changing);
    if (saved == true && context.mounted) {
      showKdToast(context, context.l10n.settingsLockPinSaved);
    }
  }

  Future<void> _removePin(BuildContext context) async {
    if (!await ensureUnlocked(context) || !context.mounted) return;
    final removed = await showRemovePinSheet(context);
    if (removed == true && context.mounted) {
      showKdToast(context, context.l10n.settingsLockPinRemoved);
    }
  }

  void _lockNow(BuildContext context) {
    settingsLockAccess?.lockSettings();
    showKdToast(context, context.l10n.settingsLockLockedToast);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return ListenableBuilder(
      listenable: view,
      builder: (context, _) {
        final locked = view.hasPin && view.locked;
        final trailing = !view.hasPin
            ? null
            : locked
            ? FilledButton(
                key: const ValueKey('settings-lock-unlock'),
                style: FilledButton.styleFrom(minimumSize: const Size(88, 40)),
                onPressed: () => unawaited(ensureUnlocked(context)),
                child: Text(l.settingsLockUnlock),
              )
            : OutlinedButton(
                key: const ValueKey('settings-lock-now'),
                style: OutlinedButton.styleFrom(minimumSize: const Size(88, 40)),
                onPressed: () => _lockNow(context),
                child: Text(l.settingsLockNow),
              );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: KdTokens.s4),
              child: KdSectionHeader(l.settingsLockTitle),
            ),
            KdListGroup(
              children: [
                _LockStatusRow(
                  key: const ValueKey('settings-lock-status'),
                  view: view,
                  trailing: trailing,
                ),
                if (!view.hasPin)
                  KdNavRow(
                    key: const ValueKey('settings-lock-set'),
                    icon: Icons.pin_outlined,
                    title: l.settingsLockSet,
                    onTap: () => unawaited(_setPin(context, changing: false)),
                  )
                else ...[
                  KdNavRow(
                    key: const ValueKey('settings-lock-change'),
                    icon: Icons.pin_outlined,
                    title: l.settingsLockChange,
                    onTap: () => unawaited(_setPin(context, changing: true)),
                  ),
                  KdNavRow(
                    key: const ValueKey('settings-lock-remove'),
                    icon: Icons.no_encryption_outlined,
                    tone: KdTone.danger,
                    title: l.settingsLockRemove,
                    onTap: () => unawaited(_removePin(context)),
                  ),
                ],
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(KdTokens.s4, KdTokens.s8, KdTokens.s4, 0),
              child: Text(
                l.settingsLockHint,
                style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textTertiary),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Icon, status text (with the time left while unlocked) and the lock/unlock
/// button.
class _LockStatusRow extends StatefulWidget {
  const _LockStatusRow({super.key, required this.view, required this.trailing});

  final SettingsLockView view;
  final Widget? trailing;

  @override
  State<_LockStatusRow> createState() => _LockStatusRowState();
}

class _LockStatusRowState extends State<_LockStatusRow> {
  Timer? _timer;
  String _shown = '';

  @override
  void initState() {
    super.initState();
    // Repaints only when the text changes, so a still clock costs no frames.
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _label(context.l10n) != _shown) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _label(AppLocalizations l) {
    final view = widget.view;
    if (!view.hasPin) return l.settingsLockStatusNone;
    if (view.locked) return l.settingsLockStatusLocked;
    final left = view.remaining(SettingsLockClock.now());
    if (left == null) return l.settingsLockStatusUnlocked;
    final seconds = left.inSeconds;
    final time = '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
    return l.settingsLockStatusUnlockedLeft(time);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final hasPin = widget.view.hasPin;
    final locked = widget.view.locked;
    final tone = !hasPin
        ? KdTone.neutral
        : locked
        ? KdTone.warning
        : KdTone.success;
    _shown = _label(context.l10n);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 64),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s8),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: tone.background(t),
                borderRadius: BorderRadius.circular(KdTokens.rControl - 2),
              ),
              child: Icon(
                hasPin && !locked ? Icons.lock_open_rounded : Icons.lock_outline_rounded,
                size: 20,
                color: tone == KdTone.neutral ? t.textSecondary : tone.foreground(t),
              ),
            ),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _shown,
                  style: Theme.of(context).textTheme.bodyLarge!.copyWith(
                    fontWeight: FontWeight.w500,
                    fontFeatures: KdTheme.tabularFigures,
                  ),
                ),
              ),
            ),
            if (widget.trailing != null) ...[const SizedBox(width: KdTokens.s12), widget.trailing!],
          ],
        ),
      ),
    );
  }
}
