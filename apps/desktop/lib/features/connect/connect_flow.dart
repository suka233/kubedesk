import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/codec_memory.dart';
import '../../util/labels.dart';
import '../../windowing/workspace.dart';
import '../home/home_navigation.dart';
import 'connect_dialogs.dart';
import 'connect_errors.dart';
import 'saved_password.dart';

/// Whether [text] should be sent to the core as a guest link.
bool looksLikeGuestLink(String text) => GuestShare.looksLikeLink(text);

/// Whether the connect field treats [text] as a guest link: it looks like one
/// and the client can join through one.
bool joinsAsGuest(String text) =>
    looksLikeGuestLink(text) && KubeDeskClient.instance is ClientAssistance;

/// Starts one attempt for [request]; the flow cancels or ignores it later.
typedef _Starter = ClientAttempt<RemoteSession> Function(ConnectRequest request);

/// How the user left the progress dialog before the attempt ended.
enum _Leave { cancel, usePassword }

/// Runs one user-initiated connection from start to a new session tab, with
/// the progress and error dialogs in between.
abstract final class ConnectFlow {
  /// True while a flow is on screen; a second one cannot start meanwhile.
  static final ValueNotifier<bool> running = ValueNotifier(false);

  /// Connects with [request] and opens the session in a tab of the main
  /// window (or of [intoWindow]). Failures are explained in dialogs; those
  /// that can be fixed (wrong password, changed key, a retry) loop back to a
  /// new attempt. While the other side is asked to confirm, the user can
  /// switch to a password, and a password can be remembered on this device.
  /// Returns the session that was opened, or null when the attempt was
  /// cancelled or failed.
  ///
  /// With [openTab] false the session is only returned: its caller has a place for it
  /// (a remote app that opens from a link does not want a tab). With [afterError] the
  /// first attempt was made already and failed with it: the flow starts at the dialog
  /// that error leads to.
  static Future<RemoteSession?> run(
    BuildContext context,
    ConnectRequest request, {
    int? intoWindow,
    bool openTab = true,
    KdError? afterError,
  }) => _drive(
    context,
    withSavedCodec(request),
    KubeDeskClient.instance.beginConnect,
    intoWindow: intoWindow,
    byDeviceId: true,
    openTab: openTab,
    afterError: afterError,
  );

  /// [request] asking for the codec the user picked for its device earlier.
  /// A request that names a codec itself keeps it.
  static ConnectRequest withSavedCodec(ConnectRequest request) {
    if (request.preferredVideoCodec != VideoCodec.auto) return request;
    final saved = CodecMemory.instance?.of(request.peerId);
    return saved == null ? request : request.copyWith(preferredVideoCodec: saved);
  }

  /// Connects to a device found on the local network. Authentication works as
  /// for any connection: a password or a changed key is asked for in the same
  /// dialogs, and the next attempt carries the answer.
  static Future<void> runLan(BuildContext context, LanDevice device) {
    final lan = KubeDeskClient.instance.assistance;
    return _drive(
      context,
      ConnectRequest(peerId: device.id, path: ConnectPath.direct),
      (request) => ClientAttempt(
        lan.connectLan(
          device,
          password: request.password,
          viewOnly: request.viewOnly,
          acceptNewPeerKey: request.acceptNewPeerKey,
        ),
        () async {},
      ),
      label: device.name,
    );
  }

  /// Joins through a guest link. The other side still has to confirm; a link
  /// works once, so a refusal is explained and never retried silently. A
  /// password or a changed key is asked for like on any connection.
  static Future<void> runGuest(BuildContext context, String url) {
    final guest = KubeDeskClient.instance.assistance;
    final link = url.trim();
    final uri = Uri.tryParse(link);
    final label =
        (uri?.scheme == 'kubedesk' ? uri?.queryParameters['id'] : null) ??
        context.l10n.connectGuestFallbackLabel;
    return _drive(
      context,
      ConnectRequest(peerId: label),
      (request) => ClientAttempt(
        guest.connectGuest(
          link,
          password: request.password,
          acceptNewPeerKey: request.acceptNewPeerKey,
        ),
        () async {},
      ),
      label: label,
      guest: true,
    );
  }

  /// [byDeviceId] marks a connection to a device ID through the server: the
  /// only kind that can switch to a password mid-way and remember one.
  static Future<RemoteSession?> _drive(
    BuildContext context,
    ConnectRequest request,
    _Starter start, {
    String? label,
    bool guest = false,
    int? intoWindow,
    bool byDeviceId = false,
    bool openTab = true,
    KdError? afterError,
  }) async {
    if (running.value) return null;
    running.value = true;
    try {
      var current = request;
      // Passwords are only remembered for device IDs, not for addresses.
      final canRemember = byDeviceId && isDeviceId(request.peerId);
      // A stale saved password is dropped by the core; the retry carries none.
      var savedRejected = false;
      String? notice;
      // An attempt that was made before this flow began is the first one.
      _Attempt? made = afterError == null ? null : _Attempt.failed(afterError);
      while (true) {
        if (!context.mounted) return null;
        final attempt =
            made ??
            await _attempt(
              context,
              current,
              start,
              label ?? current.peerId,
              canUsePassword: byDeviceId && current.password == null,
              notice: notice,
            );
        made = null;
        notice = null;
        if (attempt.cancelled) return null;
        if (attempt.wantsPassword) {
          if (!context.mounted) return null;
          final next = await _askPassword(
            context,
            current,
            label ?? current.peerId,
            canRemember: canRemember,
          );
          if (next == null) return null;
          current = next;
          continue;
        }
        final session = attempt.session;
        if (session != null) {
          if (openTab) Workspace.instance.openSession(session, viewId: intoWindow);
          if (session.passwordSaved) {
            SavedPasswords.changed();
            if (context.mounted) {
              showKdToast(
                context,
                context.l10n.connectPasswordRemembered(nameOrId(session.peerName, session.peerId)),
              );
            }
          }
          return session;
        }
        if (!context.mounted) return null;
        final error = attempt.error!;
        if (error.code == KdErrorCode.savedPasswordRejected && !savedRejected) {
          savedRejected = true;
          SavedPasswords.changed();
          notice = context.l10n.connectSavedPasswordRejected;
          continue;
        }
        final next = await _resolve(
          context,
          current,
          error,
          label ?? current.peerId,
          guest: guest,
          canRemember: canRemember,
          savedRejected: savedRejected,
        );
        if (next == null) return null;
        current = next;
      }
    } finally {
      running.value = false;
    }
  }

  /// One attempt behind a progress dialog.
  ///
  /// "Cancel" and "Use a password instead" ask the attempt to stop;
  /// implementations that cannot abort a pending `connect` only detach the
  /// interface: the result is ignored and a session that still arrives later
  /// is closed right away. [canUsePassword] offers the second one while the
  /// other side is asked to confirm; [notice] is shown in the dialog.
  static Future<_Attempt> _attempt(
    BuildContext context,
    ConnectRequest request,
    _Starter start,
    String label, {
    bool canUsePassword = false,
    String? notice,
  }) async {
    final stage = ValueNotifier(SessionStateKind.connecting);
    final leave = Completer<_Leave>();
    final navigator = Navigator.of(context, rootNavigator: true);
    void leaveWith(_Leave how) {
      if (!leave.isCompleted) leave.complete(how);
    }

    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ConnectingDialog(
        peerId: label,
        stage: stage,
        onCancel: () => leaveWith(_Leave.cancel),
        onUsePassword: canUsePassword ? () => leaveWith(_Leave.usePassword) : null,
        notice: notice,
      ),
    );
    unawaited(navigator.push(route));

    final nativeAttempt = start(request.copyWith(onStage: (s) => stage.value = s));
    final pending = nativeAttempt.result.then<Object>(
      (session) => session,
      onError: (Object e) => e is KdError ? e : KdError('unknown', '$e'),
    );
    final first = await Future.any<Object>([pending, leave.future]);

    if (route.isActive) {
      if (route.isCurrent) {
        navigator.pop();
      } else {
        navigator.removeRoute(route);
      }
    }
    if (first is _Leave) {
      final stopped = nativeAttempt.cancel();
      unawaited(
        pending.then((late) {
          if (late is RemoteSession) unawaited(late.close());
        }),
      );
      if (first == _Leave.cancel) {
        unawaited(stopped);
        return const _Attempt.cancelled();
      }
      // The new request must not overtake the withdrawal of this one.
      try {
        await stopped;
      } on KdError {
        // Already over; nothing left to withdraw.
      }
      return const _Attempt.wantsPassword();
    }
    if (first is RemoteSession) return _Attempt.session(first);
    return _Attempt.failed(first as KdError);
  }

  /// Asks for the password; returns the request that carries it, or null when
  /// the user gives up.
  static Future<ConnectRequest?> _askPassword(
    BuildContext context,
    ConnectRequest request,
    String label, {
    required bool canRemember,
    String? notice,
  }) async {
    final entry = await showDialog<PasswordEntry>(
      context: context,
      builder: (_) => PasswordPromptDialog(
        peerId: label,
        wasWrong: request.password != null,
        canRemember: canRemember,
        notice: notice,
      ),
    );
    return entry == null
        ? null
        : request.copyWith(password: entry.password, rememberPassword: entry.remember);
  }

  /// Shows the dialog for [error]; returns the request to run next, or null
  /// when the user gives up. For a guest link ([guest]) any other error is
  /// explained with the link's own texts.
  static Future<ConnectRequest?> _resolve(
    BuildContext context,
    ConnectRequest request,
    KdError error,
    String label, {
    bool guest = false,
    required bool canRemember,
    required bool savedRejected,
  }) async {
    final l = context.l10n;
    final info = describeConnectError(
      l,
      error,
      peerId: label,
      passwordSupplied: request.password != null,
    );
    switch (error.code) {
      case KdErrorCode.wrongPassword:
        return _askPassword(
          context,
          request,
          label,
          canRemember: canRemember,
          notice: savedRejected && request.password == null
              ? l.connectSavedPasswordRejectedAsk
              : null,
        );
      case KdErrorCode.peerKeyChanged:
        final accepted = await showDialog<bool>(
          context: context,
          builder: (_) => PeerKeyChangedDialog(info: info),
        );
        return (accepted ?? false) ? request.copyWith(acceptNewPeerKey: true) : null;
      default:
        return _showError(
          context,
          request,
          guest ? describeGuestLinkError(l, error, label: label) : info,
        );
    }
  }

  static Future<ConnectRequest?> _showError(
    BuildContext context,
    ConnectRequest request,
    ConnectErrorInfo info,
  ) async {
    final action = await showDialog<ConnectErrorAction>(
      context: context,
      builder: (_) => ConnectErrorDialog(info: info),
    );
    switch (action) {
      case ConnectErrorAction.retry:
        // The app is trying to get the server back anyway; do not wait for its timer.
        if (info.code == KdErrorCode.serverUnavailable) {
          unawaited(KubeDeskClient.instance.reconnectServer());
        }
        return request;
      case ConnectErrorAction.openSettings:
        HomeNavigation.openSettings();
        return null;
      case ConnectErrorAction.close || null:
        return null;
    }
  }
}

/// Outcome of one connection attempt.
class _Attempt {
  const _Attempt.session(RemoteSession this.session)
    : error = null,
      cancelled = false,
      wantsPassword = false;
  const _Attempt.failed(KdError this.error)
    : session = null,
      cancelled = false,
      wantsPassword = false;
  const _Attempt.cancelled()
    : session = null,
      error = null,
      cancelled = true,
      wantsPassword = false;
  const _Attempt.wantsPassword()
    : session = null,
      error = null,
      cancelled = false,
      wantsPassword = true;

  final RemoteSession? session;
  final KdError? error;
  final bool cancelled;

  /// The user stopped the attempt to enter a password.
  final bool wantsPassword;
}
