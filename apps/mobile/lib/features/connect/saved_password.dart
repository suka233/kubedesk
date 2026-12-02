import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../account/account_support.dart';
import '../account/address_book_sheets.dart' show confirmBookChange;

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
  final messenger = ScaffoldMessenger.maybeOf(context);
  final sure = await confirmBookChange(
    context,
    title: l.forgetPasswordTitle(name),
    body: l.forgetPasswordBody,
    action: l.forgetPasswordAction,
  );
  if (!sure) return;
  try {
    await KubeDeskClient.instance.forgetPassword(peerId);
    SavedPasswords.changed();
    showToastOn(messenger, l.forgetPasswordDone);
  } on KdError {
    showToastOn(messenger, l.forgetPasswordFailed);
  }
}

/// A "..." button for a device that has a password saved; hidden otherwise.
/// Its sheet offers to forget the password. Looks again whenever
/// [SavedPasswords.changes] fires.
class SavedPasswordMenuButton extends StatefulWidget {
  const SavedPasswordMenuButton({super.key, required this.peerId, required this.name});

  final String peerId;

  /// How the device is called in the sheet.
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

  Future<void> _open() async {
    final l = context.l10n;
    final forget = await showKdSheet<bool>(
      context,
      title: widget.name,
      builder: (sheet) => Padding(
        padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
        child: KdListGroup(
          children: [
            KdNavRow(
              key: const ValueKey('action-forget-password'),
              icon: Icons.key_off_outlined,
              title: l.forgetPasswordAction,
              onTap: () => Navigator.pop(sheet, true),
            ),
          ],
        ),
      ),
    );
    if (forget == true && mounted) {
      await forgetSavedPassword(context, peerId: widget.peerId, name: widget.name);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_saved) return const SizedBox.shrink();
    return KdIconButton(
      key: const ValueKey('saved-password-more'),
      icon: Icons.more_horiz_rounded,
      tooltip: context.l10n.homeRecentMore,
      size: kdMinTouchTarget,
      iconSize: 22,
      onPressed: () => unawaited(_open()),
    );
  }
}
