import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';
import 'workspace_controller.dart';

/// What to tell the user about a refused [action], or null when it worked (a
/// success is never announced).
String? workspaceFailureText(AppLocalizations l, WorkspaceAction action, WorkspaceStatus status) =>
    switch (status) {
      WorkspaceStatus.success => null,
      WorkspaceStatus.unsupported => switch (action) {
        WorkspaceAction.newWindow => l.wsFailNewWindow,
        WorkspaceAction.zoom => l.wsFailZoom,
        _ => l.wsFailUnsupported,
      },
      WorkspaceStatus.permissionDenied =>
        action == WorkspaceAction.clipboard ? l.wsFailClipboard : l.wsFailPermission,
      WorkspaceStatus.windowNotFound =>
        action == WorkspaceAction.screenshot ? l.wsShotNoWindow : l.wsFailWindowGone,
      WorkspaceStatus.appNotFound => l.wsFailAppGone,
      WorkspaceStatus.systemDenied => l.wsFailSystem,
      WorkspaceStatus.invalidRequest => l.wsFailInvalid,
      WorkspaceStatus.busy => l.wsFailBusy,
      WorkspaceStatus.confirmationRequired => l.wsFailConfirm,
      WorkspaceStatus.unavailable => l.wsFailUnavailable,
      WorkspaceStatus.timeout => l.wsFailTimeout,
    };

/// The note for a window that was captured but could not be resized, or null
/// when it was resized (or nothing was tried). The picture is still usable.
String? workspaceResizeText(AppLocalizations l, WorkspaceStatus? resize) => switch (resize) {
  null || WorkspaceStatus.success => null,
  WorkspaceStatus.permissionDenied => l.wsResizeNoInput,
  _ => l.wsResizeFailed,
};

/// What to tell the user after choosing a window: the resize and the focus
/// notes of a [result] whose capture started. Null when all went well.
String? workspaceSelectNote(AppLocalizations l, WorkspaceResult result) {
  final resize = workspaceResizeText(l, result.resizeStatus);
  if (resize != null) return resize;
  final focus = result.focusStatus;
  if (focus != null && focus != WorkspaceStatus.success) return l.wsFocusFailed;
  return null;
}
