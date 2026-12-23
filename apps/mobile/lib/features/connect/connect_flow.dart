import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/mobile_prefs.dart';
import '../../shell/routes.dart';
import '../../util/labels.dart';
import '../account/account_support.dart';
import '../home/list_refresh.dart';
import '../session/open_session.dart';
import '../session/open_session_widgets.dart';
import '../session/open_sessions.dart';
import 'connect_errors.dart';
import 'connect_sheets.dart';
import 'saved_password.dart';

typedef _Starter = ClientAttempt<RemoteSession> Function(ConnectRequest request);

/// How the user left the progress sheet before the attempt ended.
enum _Leave { cancel, usePassword }

/// Runs one user-initiated connection from start to the session page, with
/// the progress and error sheets in between. Safe to call from any page; a
/// second call while one flow is on screen is ignored.
abstract final class ConnectFlow {
  /// True while a flow is on screen.
  static final ValueNotifier<bool> running = ValueNotifier(false);

  /// Connects with [request] and opens the session page (`AppRoutes.openSession`). A device
  /// that is connected already is only shown again.
  /// Failures are explained in sheets; those that can be fixed (wrong
  /// password, changed key, a retry) loop back to a new attempt. While the
  /// other side is asked to confirm, the user can switch to a password, and a
  /// password can be remembered on this device.
  ///
  /// With [replaceCurrentRoute] the session page replaces the route [context]
  /// belongs to (used by the scanner, so going back from the session returns
  /// to where the scanner was opened from). With [openApps] the session starts with the list
  /// of applications.
  static Future<void> run(
    BuildContext context,
    ConnectRequest request, {
    bool replaceCurrentRoute = false,
    bool openApps = false,
  }) async {
    final open = OpenSessions.instance.of(request.peerId);
    if (open != null && !running.value) {
      unawaited(
        AppRoutes.showSession(context, open, replace: replaceCurrentRoute, openApps: openApps),
      );
      return;
    }
    await _drive(
      context,
      withSavedCodec(request),
      KubeDeskClient.instance.beginConnect,
      replaceCurrentRoute: replaceCurrentRoute,
      byDeviceId: true,
      openApps: openApps,
    );
  }

  /// Connects to the device of [ended] once more. The new session takes the place of the old one.
  static Future<void> again(BuildContext context, OpenSession ended) => _drive(
    context,
    withSavedCodec(ended.request!),
    KubeDeskClient.instance.beginConnect,
    byDeviceId: true,
    replaces: ended,
  );

  /// [request] without what is only good for one time. A password that is still needed is asked
  /// for, and the codec picked for the device by then applies.
  static ConnectRequest _repeatable(ConnectRequest request) =>
      ConnectRequest(peerId: request.peerId, path: request.path, viewOnly: request.viewOnly);

  /// [request] asking for the codec the user picked for its device earlier.
  /// A request that names a codec itself keeps it.
  static ConnectRequest withSavedCodec(ConnectRequest request) {
    if (request.preferredVideoCodec != VideoCodec.auto) return request;
    final saved = MobilePrefs.instance.videoCodecFor(request.peerId);
    return saved == null ? request : request.copyWith(preferredVideoCodec: saved);
  }

  /// Joins a guest link with the existing progress, authentication and error sheets.
  static Future<void> runGuest(BuildContext context, String link) {
    final guest = KubeDeskClient.instance.assistance;
    return _drive(
      context,
      ConnectRequest(peerId: context.l10n.connectGuestLabel),
      (request) => ClientAttempt(
        guest.connectGuest(
          link,
          password: request.password,
          acceptNewPeerKey: request.acceptNewPeerKey,
        ),
        () async {},
      ),
    );
  }

  /// [byDeviceId] marks a connection to a device ID through the server: the
  /// only kind that can switch to a password mid-way and remember one.
  static Future<void> _drive(
    BuildContext context,
    ConnectRequest request,
    _Starter start, {
    bool replaceCurrentRoute = false,
    bool byDeviceId = false,
    OpenSession? replaces,
    bool openApps = false,
  }) async {
    if (running.value) return;
    running.value = true;
    try {
      if (replaces == null && !await makeRoomForSession(context)) return;
      var current = request;
      // Passwords are only remembered for device IDs, not for addresses.
      final canRemember = byDeviceId && isDeviceId(request.peerId);
      // A stale saved password is dropped by the core; the retry carries none.
      var savedRejected = false;
      String? notice;
      while (true) {
        if (!context.mounted) return;
        final attempt = await _attempt(
          context,
          current,
          start,
          canUsePassword: byDeviceId && current.password == null,
          notice: notice,
        );
        notice = null;
        if (attempt.cancelled) return;
        if (attempt.wantsPassword) {
          if (!context.mounted) return;
          final next = await _askPassword(context, current, canRemember: canRemember);
          if (next == null) return;
          current = next;
          continue;
        }
        final session = attempt.session;
        if (session != null) {
          if (!context.mounted) {
            unawaited(session.close());
            return;
          }
          final messenger = ScaffoldMessenger.maybeOf(context);
          final l = context.l10n;
          if (replaces != null) {
            OpenSessions.instance.replace(replaces, session);
          } else {
            unawaited(
              AppRoutes.openSession(
                context,
                session,
                request: byDeviceId ? _repeatable(request) : null,
                replace: replaceCurrentRoute,
                openApps: openApps,
              ),
            );
          }
          if (session.passwordSaved) {
            SavedPasswords.changed();
            showToastOn(
              messenger,
              l.connectPasswordRemembered(nameOrId(session.peerName, session.peerId)),
            );
          }
          return;
        }
        if (!context.mounted) return;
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
          canRemember: canRemember,
          savedRejected: savedRejected,
        );
        if (next == null) return;
        current = next;
      }
    } finally {
      running.value = false;
    }
  }

  /// One attempt behind a progress sheet.
  ///
  /// "Cancel" and "Use a password instead" ask the attempt to stop; the result
  /// of the stopped attempt is ignored and a session that still arrives later
  /// is closed right away. [canUsePassword] offers the second one while the
  /// other side is asked to confirm; [notice] is shown on the sheet.
  static Future<_Attempt> _attempt(
    BuildContext context,
    ConnectRequest request,
    _Starter start, {
    bool canUsePassword = false,
    String? notice,
  }) async {
    final stage = ValueNotifier(SessionStateKind.connecting);
    final leave = Completer<_Leave>();
    final navigator = Navigator.of(context);
    void leaveWith(_Leave how) {
      if (!leave.isCompleted) leave.complete(how);
    }

    unawaited(
      showKdSheet<void>(
        context,
        isDismissible: false,
        enableDrag: false,
        builder: (_) => ConnectingSheet(
          peerId: request.peerId,
          stage: stage,
          onCancel: () => leaveWith(_Leave.cancel),
          onUsePassword: canUsePassword ? () => leaveWith(_Leave.usePassword) : null,
          notice: notice,
        ),
      ),
    );
    final route = _topRoute(navigator);

    final nativeAttempt = start(request.copyWith(onStage: (s) => stage.value = s));
    final pending = nativeAttempt.result.then<Object>(
      (session) => session,
      onError: (Object e) => e is KdError ? e : KdError('unknown', '$e'),
    );
    final first = await Future.any<Object>([pending, leave.future]);

    if (route != null && route.isActive) {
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

  /// The route on top of [navigator], read without changing anything.
  static Route<dynamic>? _topRoute(NavigatorState navigator) {
    Route<dynamic>? top;
    navigator.popUntil((r) {
      top = r;
      return true;
    });
    return top;
  }

  /// Asks for the password; returns the request that carries it, or null when
  /// the user gives up.
  static Future<ConnectRequest?> _askPassword(
    BuildContext context,
    ConnectRequest request, {
    required bool canRemember,
    String? notice,
  }) async {
    final entry = await showKdSheet<PasswordEntry>(
      context,
      builder: (_) => PasswordSheet(
        peerId: request.peerId,
        wasWrong: request.password != null,
        canRemember: canRemember,
        notice: notice,
      ),
    );
    return entry == null
        ? null
        : request.copyWith(password: entry.password, rememberPassword: entry.remember);
  }

  /// Shows the sheet for [error]; returns the request to run next, or null
  /// when the user gives up.
  static Future<ConnectRequest?> _resolve(
    BuildContext context,
    ConnectRequest request,
    KdError error, {
    required bool canRemember,
    required bool savedRejected,
  }) async {
    final l = context.l10n;
    final info = describeConnectError(
      l,
      error,
      peerId: request.peerId,
      passwordSupplied: request.password != null,
    );
    switch (error.code) {
      case KdErrorCode.wrongPassword:
        return _askPassword(
          context,
          request,
          canRemember: canRemember,
          notice: savedRejected && request.password == null
              ? l.connectSavedPasswordRejectedAsk
              : null,
        );
      case KdErrorCode.peerKeyChanged:
        final accepted = await showKdSheet<bool>(
          context,
          builder: (_) => PeerKeyChangedSheet(info: info),
        );
        return (accepted ?? false) ? request.copyWith(acceptNewPeerKey: true) : null;
      default:
        final action = await showKdSheet<ConnectErrorAction>(
          context,
          builder: (_) => ConnectErrorSheet(info: info),
        );
        switch (action) {
          case ConnectErrorAction.retry:
            // Our own server is down: have the app try it again too, not only this request.
            if (error.code == KdErrorCode.serverUnavailable) unawaited(requestServerReconnect());
            return request;
          case ConnectErrorAction.openSettings:
            if (context.mounted) unawaited(AppRoutes.openSettings(context));
            return null;
          case ConnectErrorAction.close || null:
            return null;
        }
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
