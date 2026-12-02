import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'session_streams.dart';

/// The assistance interface of [session], or null when the implementation
/// has none (the controls for audio, privacy, recording and power then stay
/// away and every other control stays enabled).
SessionAssistance? assistanceOf(RemoteSession session) {
  final value = session;
  if (value is SessionAssistance) return value as SessionAssistance;
  return null;
}

/// Live assistance state and grants of one session.
class SessionAssistLive {
  SessionAssistLive(this.assistance)
    : state = StreamValue(assistance.assistanceChanges, assistance.assistanceState),
      granted = StreamValue(assistance.permissionChanges, assistance.grantedPermissions);

  final SessionAssistance assistance;
  final StreamValue<AssistanceState> state;
  final StreamValue<Set<SessionPermission>> granted;

  bool allows(SessionPermission permission) => granted.value.contains(permission);

  bool allowsAny(Iterable<SessionPermission> permissions) => permissions.any(allows);

  void dispose() {
    state.dispose();
    granted.dispose();
  }
}

/// Whether [permission] is granted; true when the session has no assistance
/// interface, because then nothing is known to be withheld.
bool assistAllows(SessionAssistLive? assist, SessionPermission permission) =>
    assist == null || assist.allows(permission);

/// Like [assistAllows] for a set of alternatives.
bool assistAllowsAny(SessionAssistLive? assist, Iterable<SessionPermission> permissions) =>
    assist == null || assist.allowsAny(permissions);

/// Adds the "not allowed" explanation to [tooltip] when [allowed] is false.
String gatedTooltip(AppLocalizations l, String tooltip, {required bool allowed}) =>
    allowed ? tooltip : '$tooltip\n${l.sessionAssistNotAllowed}';

/// A short, localized sentence for a failed assistance call. [unsupported] is
/// the text for `unsupported`, which differs per feature.
String assistErrorMessage(AppLocalizations l, Object error, {String? unsupported}) {
  if (error is KdError) {
    switch (error.code) {
      case 'unsupported':
        return unsupported ?? l.sessionAssistUnsupported;
      case KdErrorCode.rejected || KdErrorCode.permissionDenied:
        return l.sessionAssistDenied;
      case KdErrorCode.controlRequired:
        return l.collabRestrictedWhy;
    }
  }
  return l.sessionAssistActionFailed;
}

/// Shows [error] as a toast.
void toastAssistError(BuildContext context, Object error, {String? unsupported}) {
  showKdToast(context, assistErrorMessage(context.l10n, error, unsupported: unsupported));
}
