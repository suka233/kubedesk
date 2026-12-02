import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import 'session_collab.dart';
import 'voice_marks.dart';

/// The name to show for [p]: the user at the computer has no name of their own.
String participantName(AppLocalizations l, CollaborationParticipant p) {
  if (p.kind == CollaborationParticipantKind.local) return l.collabLocalName;
  final name = p.displayName.trim();
  return name.isEmpty ? l.collabUnnamed : name;
}

/// The letter in the avatar: the first character of the name, upper-cased. A
/// character is a whole code point, so that a name that starts with an emoji or
/// a rare ideograph does not break in the middle.
String participantInitial(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return '?';
  return String.fromCharCode(trimmed.runes.first).toUpperCase();
}

IconData collabPlatformIcon(CollaborationPlatform p) => switch (p) {
  CollaborationPlatform.cli => Icons.terminal_rounded,
  _ => platformIcon(_devicePlatform(p)),
};

String collabPlatformName(AppLocalizations l, CollaborationPlatform p) => switch (p) {
  CollaborationPlatform.cli => l.collabPlatformCli,
  _ => platformName(l, _devicePlatform(p)),
};

DevicePlatform _devicePlatform(CollaborationPlatform p) => switch (p) {
  CollaborationPlatform.windows => DevicePlatform.windows,
  CollaborationPlatform.macos => DevicePlatform.macos,
  CollaborationPlatform.linux => DevicePlatform.linux,
  CollaborationPlatform.android => DevicePlatform.android,
  CollaborationPlatform.ios => DevicePlatform.ios,
  CollaborationPlatform.web => DevicePlatform.web,
  CollaborationPlatform.cli || CollaborationPlatform.unknown => DevicePlatform.unknown,
};

/// What a participant is doing, for a row of the list.
enum CollabRole { operating, locked, local, agent, requesting, viewing, viewOnly }

CollabRole roleOf(SessionCollab collab, CollaborationParticipant p) {
  if (p.kind == CollaborationParticipantKind.local) return CollabRole.local;
  if (collab.state.holderId == p.id && collab.state.mode != CollaborationMode.idle) {
    return collab.state.mode == CollaborationMode.locked ? CollabRole.locked : CollabRole.operating;
  }
  if (collab.state.requestingIds.contains(p.id)) return CollabRole.requesting;
  if (!p.canInput) return CollabRole.viewOnly;
  if (p.kind == CollaborationParticipantKind.agent) return CollabRole.agent;
  return CollabRole.viewing;
}

String roleLabel(AppLocalizations l, CollabRole role) => switch (role) {
  CollabRole.operating => l.collabRoleOperating,
  CollabRole.locked => l.collabRoleLocked,
  CollabRole.local => l.collabRoleLocal,
  CollabRole.agent => l.collabRoleAgent,
  CollabRole.requesting => l.collabRoleRequesting,
  CollabRole.viewing => l.collabRoleViewing,
  CollabRole.viewOnly => l.collabRoleViewOnly,
};

IconData roleIcon(CollabRole role) => switch (role) {
  CollabRole.operating => Icons.mouse_rounded,
  CollabRole.locked => Icons.lock_rounded,
  CollabRole.local => Icons.desktop_windows_rounded,
  CollabRole.agent => Icons.smart_toy_outlined,
  CollabRole.requesting => Icons.front_hand_outlined,
  CollabRole.viewing => Icons.visibility_outlined,
  CollabRole.viewOnly => Icons.visibility_outlined,
};

/// The sentence for what the others are doing, shown in the bar at the top; null
/// while this phone operates or nobody does.
String? statusText(AppLocalizations l, SessionCollab collab) {
  final holder = collab.holder;
  return switch (collab.control) {
    CollabControl.theirs when holder != null => l.collabStatusOperating(participantName(l, holder)),
    CollabControl.theirsLocked when holder != null => l.collabStatusLocked(
      participantName(l, holder),
    ),
    CollabControl.local => l.collabStatusLocal,
    _ => null,
  };
}

/// What a participant does in the call, in words; null while they are not in it.
String? voiceStatusLabel(AppLocalizations l, CollaborationParticipant p) => switch (p.voiceMark) {
  VoiceMark.none => null,
  VoiceMark.muted => l.voiceGroupMuted,
  VoiceMark.live => p.talking ? l.voiceGroupTalking : l.voiceGroupInCall,
};

String sharedActionText(
  AppLocalizations l,
  String name,
  CollaborationSharedAction? action,
) {
  // Compared one by one, not switched on: a member that the bridge drops later does not
  // break the build here.
  if (action == CollaborationSharedAction.matchWindow) return l.collabSharedMatchWindow(name);
  if (action == CollaborationSharedAction.virtualDisplay) return l.collabSharedVirtualDisplay(name);
  if (action == CollaborationSharedAction.switchDirection) {
    return l.collabSharedSwitchDirection(name);
  }
  if (action == CollaborationSharedAction.lockScreen) return l.collabSharedLockScreen(name);
  if (action == CollaborationSharedAction.logout) return l.collabSharedLogout(name);
  if (action == CollaborationSharedAction.restart) return l.collabSharedRestart(name);
  return l.collabSharedOther(name);
}

/// The words of a note.
String toastText(AppLocalizations l, CollabToast toast) {
  final person = toast.person;
  final first = person == null ? '' : participantName(l, person);
  switch (toast.kind) {
    case CollabToastKind.joined:
      return switch (toast.people.length) {
        <= 1 => l.collabJoinedOne(first),
        2 => l.collabJoinedTwo(first, participantName(l, toast.people[1])),
        _ => l.collabJoinedMany(first, toast.people.length),
      };
    case CollabToastKind.left:
      return switch (toast.people.length) {
        <= 1 => l.collabLeftOne(first),
        2 => l.collabLeftTwo(first, participantName(l, toast.people[1])),
        _ => l.collabLeftMany(first, toast.people.length),
      };
    case CollabToastKind.blocked:
      if (person?.kind == CollaborationParticipantKind.local) return l.collabBlockedLocal;
      return toast.locked ? l.collabBlockedLocked(first) : l.collabBlockedOperating(first);
    case CollabToastKind.rejected:
      return l.collabRejected(first);
    case CollabToastKind.shared:
      return sharedActionText(l, first, toast.action);
    case CollabToastKind.inkCleared:
      return l.inkClearedAll(first);
    case CollabToastKind.followSwitched:
      return l.followSwitched(first, toast.count);
    case CollabToastKind.failed:
      return l.collabFailed;
  }
}

IconData toastIcon(CollabToast toast) => switch (toast.kind) {
  CollabToastKind.joined => Icons.person_add_alt_1_rounded,
  CollabToastKind.left => Icons.person_remove_alt_1_rounded,
  CollabToastKind.blocked => toast.locked ? Icons.lock_rounded : Icons.pan_tool_alt_outlined,
  CollabToastKind.rejected => Icons.block_rounded,
  CollabToastKind.shared => Icons.tune_rounded,
  CollabToastKind.inkCleared => Icons.layers_clear_outlined,
  CollabToastKind.followSwitched => Icons.desktop_windows_outlined,
  CollabToastKind.failed => Icons.error_outline_rounded,
};
