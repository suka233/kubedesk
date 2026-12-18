import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../../l10n/l10n.dart';

/// What to tell about an action of keyboard and mouse sharing that failed: a title, a sentence
/// on what to do, and the look of the message.
@immutable
class KvmErrorInfo {
  const KvmErrorInfo({
    required this.icon,
    required this.tone,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final KdTone tone;
  final String title;
  final String body;
}

/// Describes a sharing error reported by the core.
KvmErrorInfo describeKvmError(AppLocalizations l, Object error) {
  final code = error is KdError ? error.code : null;
  return switch (code) {
    KdErrorCode.remoteSession => KvmErrorInfo(
      icon: Icons.desktop_windows_outlined,
      tone: KdTone.warning,
      title: l.secondSupportRemoteSessionTitle,
      body: l.nearRemoteSessionBody,
    ),
    KdErrorCode.kvmNeedsDirect => KvmErrorInfo(
      icon: Icons.alt_route_rounded,
      tone: KdTone.warning,
      title: l.kvmErrorNeedsDirectTitle,
      body: l.kvmErrorNeedsDirectBody,
    ),
    KdErrorCode.nearAppClosed => KvmErrorInfo(
      icon: Icons.desktop_access_disabled_rounded,
      tone: KdTone.warning,
      title: l.nearAppClosedTitle,
      body: l.nearAppClosedBody,
    ),
    KdErrorCode.kvmPermissionMissing => KvmErrorInfo(
      icon: Icons.lock_outline_rounded,
      tone: KdTone.warning,
      title: l.kvmErrorPermissionTitle,
      body: l.kvmErrorPermissionBody,
    ),
    KdErrorCode.kvmAccessibilityMissing => KvmErrorInfo(
      icon: Icons.lock_outline_rounded,
      tone: KdTone.warning,
      title: l.kvmErrorAccessibilityTitle,
      body: l.kvmErrorAccessibilityBody,
    ),
    KdErrorCode.kvmDesktopUnavailable => KvmErrorInfo(
      icon: Icons.desktop_access_disabled_rounded,
      tone: KdTone.warning,
      title: l.kvmErrorDesktopUnavailableTitle,
      body: l.kvmErrorDesktopUnavailableBody,
    ),
    KdErrorCode.kvmAlreadyGrouped => KvmErrorInfo(
      icon: Icons.group_outlined,
      tone: KdTone.warning,
      title: l.kvmErrorAlreadyGroupedTitle,
      body: l.kvmErrorAlreadyGroupedBody,
    ),
    KdErrorCode.kvmJoinUnavailable => KvmErrorInfo(
      icon: Icons.do_not_disturb_on_outlined,
      tone: KdTone.warning,
      title: l.kvmErrorJoinUnavailableTitle,
      body: l.kvmErrorJoinUnavailableBody,
    ),
    KdErrorCode.kvmInviteDeclined => KvmErrorInfo(
      icon: Icons.front_hand_outlined,
      tone: KdTone.warning,
      title: l.kvmErrorInviteDeclinedTitle,
      body: l.kvmErrorInviteDeclinedBody,
    ),
    KdErrorCode.kvmRejected => KvmErrorInfo(
      icon: Icons.front_hand_outlined,
      tone: KdTone.warning,
      title: l.kvmErrorRejectedTitle,
      body: l.kvmErrorRejectedBody,
    ),
    KdErrorCode.kvmUnsupported => KvmErrorInfo(
      icon: Icons.do_not_disturb_on_outlined,
      tone: KdTone.neutral,
      title: l.kvmErrorUnsupportedTitle,
      body: l.kvmErrorUnsupportedBody,
    ),
    KdErrorCode.kvmPolicyDenied => KvmErrorInfo(
      icon: Icons.policy_outlined,
      tone: KdTone.danger,
      title: l.kvmErrorPolicyTitle,
      body: l.kvmErrorPolicyBody,
    ),
    KdErrorCode.kvmGroupFull => KvmErrorInfo(
      icon: Icons.group_off_outlined,
      tone: KdTone.warning,
      title: l.kvmErrorGroupFullTitle,
      body: l.kvmErrorGroupFullBody,
    ),
    _ => KvmErrorInfo(
      icon: Icons.error_outline_rounded,
      tone: KdTone.danger,
      title: l.kvmErrorUnknownTitle,
      body: l.kvmErrorUnknownBody,
    ),
  };
}

/// The platform of a device named by the wire name that a group member carries.
DevicePlatform kvmPlatform(String name) => DevicePlatform.fromName(name) ?? DevicePlatform.unknown;

/// Whether the keyboards of the two systems differ in the way that Ctrl and Command can be
/// swapped: a Windows computer and a Mac.
bool kvmCanSwapCtrlCommand(String a, String b) {
  final pair = {a, b};
  return pair.length == 2 && pair.contains('windows') && pair.contains('macos');
}

/// The parts of a shortcut such as `Ctrl+Alt+Shift+Esc`, as they are shown on key caps.
List<String> hotkeyParts(String hotkey) => [
  for (final part in hotkey.split('+'))
    if (part.trim().isNotEmpty) part.trim(),
];

/// The name the core knows [key] by in a shortcut, or null when it cannot be part of one.
///
/// Letters and digits are the character, the others are named as the web names them, which is
/// what the core reads (`Esc`, `Space`, `F12`, `ArrowUp`…).
String? hotkeyKeyName(LogicalKeyboardKey key) {
  if (key == LogicalKeyboardKey.escape) return 'Esc';
  if (key == LogicalKeyboardKey.space) return 'Space';
  final label = key.keyLabel;
  if (label.length == 1) {
    final code = label.toUpperCase().codeUnitAt(0);
    final letter = code >= 0x41 && code <= 0x5A;
    final digit = code >= 0x30 && code <= 0x39;
    if (letter || digit) return label.toUpperCase();
  }
  final named = <LogicalKeyboardKey, String>{
    LogicalKeyboardKey.backspace: 'Backspace',
    LogicalKeyboardKey.tab: 'Tab',
    LogicalKeyboardKey.enter: 'Enter',
    LogicalKeyboardKey.delete: 'Delete',
    LogicalKeyboardKey.arrowDown: 'ArrowDown',
    LogicalKeyboardKey.arrowLeft: 'ArrowLeft',
    LogicalKeyboardKey.arrowRight: 'ArrowRight',
    LogicalKeyboardKey.arrowUp: 'ArrowUp',
    LogicalKeyboardKey.end: 'End',
    LogicalKeyboardKey.home: 'Home',
    LogicalKeyboardKey.pageDown: 'PageDown',
    LogicalKeyboardKey.pageUp: 'PageUp',
    LogicalKeyboardKey.insert: 'Insert',
    LogicalKeyboardKey.f1: 'F1',
    LogicalKeyboardKey.f2: 'F2',
    LogicalKeyboardKey.f3: 'F3',
    LogicalKeyboardKey.f4: 'F4',
    LogicalKeyboardKey.f5: 'F5',
    LogicalKeyboardKey.f6: 'F6',
    LogicalKeyboardKey.f7: 'F7',
    LogicalKeyboardKey.f8: 'F8',
    LogicalKeyboardKey.f9: 'F9',
    LogicalKeyboardKey.f10: 'F10',
    LogicalKeyboardKey.f11: 'F11',
    LogicalKeyboardKey.f12: 'F12',
  };
  return named[key];
}

/// Builds the shortcut for [key] pressed with the given modifiers, in the form the core
/// reads (`Ctrl+Alt+Shift+Esc`); null when the key is not usable in one.
String? hotkeyFrom({
  required LogicalKeyboardKey key,
  required bool ctrl,
  required bool alt,
  required bool shift,
  required bool meta,
}) {
  final name = hotkeyKeyName(key);
  if (name == null) return null;
  return [if (ctrl) 'Ctrl', if (alt) 'Alt', if (shift) 'Shift', if (meta) 'Cmd', name].join('+');
}

/// Whether [key] is itself a modifier, which only takes part in a shortcut when another key
/// follows it.
bool isModifierKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.controlLeft ||
    key == LogicalKeyboardKey.controlRight ||
    key == LogicalKeyboardKey.altLeft ||
    key == LogicalKeyboardKey.altRight ||
    key == LogicalKeyboardKey.shiftLeft ||
    key == LogicalKeyboardKey.shiftRight ||
    key == LogicalKeyboardKey.metaLeft ||
    key == LogicalKeyboardKey.metaRight ||
    key == LogicalKeyboardKey.capsLock ||
    key == LogicalKeyboardKey.fn;
