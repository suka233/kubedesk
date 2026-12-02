import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// State of the fixed passwords this device remembers for other devices.
abstract final class SavedPasswords {
  /// Counts the changes (a password was saved, rejected or forgotten), so lists
  /// that show whether one exists look again.
  static final ValueNotifier<int> changes = ValueNotifier(0);

  static void changed() => changes.value++;

  /// Whether a password is saved for [peerId]. Only decides whether a menu
  /// entry shows, so a client that cannot tell (or fails) counts as "no".
  static Future<bool> has(String peerId) async {
    try {
      return await KubeDeskClient.instance.hasSavedPassword(peerId);
    } on Object {
      return false;
    }
  }
}

/// Whether [target] is a device ID (letters, digits, hyphens and underscores)
/// rather than an address such as `host:port`. Only passwords of device IDs
/// are ever saved.
bool isDeviceId(String target) => RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(target.trim());

/// Asks once, then forgets the saved password of [peerId] and says so.
Future<void> forgetSavedPassword(
  BuildContext context, {
  required String peerId,
  required String name,
}) async {
  final l = context.l10n;
  final sure = await showDialog<bool>(
    context: context,
    builder: (_) => _ForgetPasswordDialog(name: name),
  );
  if (sure != true) return;
  String message;
  try {
    await KubeDeskClient.instance.forgetPassword(peerId);
    SavedPasswords.changed();
    message = l.forgetPasswordDone;
  } on KdError {
    message = l.forgetPasswordFailed;
  }
  if (context.mounted) showKdToast(context, message);
}

class _ForgetPasswordDialog extends StatelessWidget {
  const _ForgetPasswordDialog({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return KdDialog(
      title: l.forgetPasswordTitle(name),
      icon: Icons.key_off_outlined,
      tone: KdTone.danger,
      maxWidth: 440,
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context, false),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: t.danger,
            foregroundColor: Theme.of(context).colorScheme.onError,
          ),
          onPressed: () => Navigator.pop(context, true),
          child: Text(l.forgetPasswordAction),
        ),
      ],
      child: Text(
        l.forgetPasswordBody,
        style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: t.textPrimary),
      ),
    );
  }
}

/// The "Forget password" entry of a device menu; it appears once the client
/// confirms that a password is saved for [peerId]. [onForget] runs on the
/// owner's context, which outlives the menu.
class SavedPasswordMenuItem extends StatefulWidget {
  const SavedPasswordMenuItem({super.key, required this.peerId, required this.onForget});

  final String peerId;
  final VoidCallback onForget;

  @override
  State<SavedPasswordMenuItem> createState() => _SavedPasswordMenuItemState();
}

class _SavedPasswordMenuItemState extends State<SavedPasswordMenuItem> {
  bool _saved = false;

  @override
  void initState() {
    super.initState();
    unawaited(
      SavedPasswords.has(widget.peerId).then((saved) {
        if (mounted && saved) setState(() => _saved = true);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_saved) return const SizedBox.shrink();
    return MenuItemButton(
      key: const ValueKey('menu-forget-password'),
      leadingIcon: const Icon(Icons.key_off_outlined, size: 18),
      onPressed: widget.onForget,
      child: Text(context.l10n.forgetPasswordAction),
    );
  }
}

/// A "..." button for a device that has a password saved; hidden otherwise.
/// Its menu offers to forget the password. Looks again whenever
/// [SavedPasswords.changes] fires.
class SavedPasswordMenuButton extends StatefulWidget {
  const SavedPasswordMenuButton({super.key, required this.peerId, required this.name});

  final String peerId;

  /// How the device is called in the confirmation.
  final String name;

  @override
  State<SavedPasswordMenuButton> createState() => _SavedPasswordMenuButtonState();
}

class _SavedPasswordMenuButtonState extends State<SavedPasswordMenuButton> {
  bool _saved = false;

  @override
  void initState() {
    super.initState();
    SavedPasswords.changes.addListener(_look);
    unawaited(_look());
  }

  @override
  void dispose() {
    SavedPasswords.changes.removeListener(_look);
    super.dispose();
  }

  Future<void> _look() async {
    final saved = await SavedPasswords.has(widget.peerId);
    if (mounted && saved != _saved) setState(() => _saved = saved);
  }

  @override
  Widget build(BuildContext context) {
    if (!_saved) return const SizedBox.shrink();
    final l = context.l10n;
    return MenuAnchor(
      menuChildren: [
        MenuItemButton(
          key: const ValueKey('menu-forget-password'),
          leadingIcon: const Icon(Icons.key_off_outlined, size: 18),
          onPressed: () =>
              unawaited(forgetSavedPassword(context, peerId: widget.peerId, name: widget.name)),
          child: Text(l.forgetPasswordAction),
        ),
      ],
      builder: (context, controller, _) => KdIconButton(
        key: const ValueKey('saved-password-more'),
        icon: Icons.more_horiz_rounded,
        tooltip: l.addressBookMore,
        onPressed: () => controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }
}
