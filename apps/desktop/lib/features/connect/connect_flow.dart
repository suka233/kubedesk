import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/codec_memory.dart';
import '../../util/labels.dart';
import '../../windowing/workspace.dart';
import '../home/home_navigation.dart';
import 'connect_cards.dart';
import 'connect_dialogs.dart';
import 'connect_errors.dart';
import 'connection_tab.dart';
import 'saved_password.dart';

/// Whether [text] should be sent to the core as a guest link.
bool looksLikeGuestLink(String text) => GuestShare.looksLikeLink(text);

/// Whether the connect field treats [text] as a guest link: it looks like one
/// and the client can join through one.
bool joinsAsGuest(String text) =>
    looksLikeGuestLink(text) && KubeDeskClient.instance is ClientAssistance;

/// Starts one attempt for [request]; the flow cancels or ignores it later.
typedef _Starter = ClientAttempt<RemoteSession> Function(ConnectRequest request);

/// Resolves a typed target before dialing. Null means there is no chosen device.
typedef ResolveConnectPeer = Future<String?> Function(Future<void> closed);

/// How the user stopped the attempt before it ended.
enum _Leave { cancel, usePassword }

/// Runs a user-initiated connection in the tab that will show the session.
abstract final class ConnectFlow {
  /// True during a handshake or its input prompts, not on a failure card.
  static final ValueNotifier<bool> running = ValueNotifier(false);

  /// Opens a tab of the main window (or of [intoWindow]) and connects with
  /// [request]. A password, identity confirmation or retry stays in that tab.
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
    ResolveConnectPeer? resolvePeer,
  }) => _drive(
    context,
    request,
    KubeDeskClient.instance.beginConnect,
    intoWindow: intoWindow,
    byDeviceId: true,
    openTab: openTab,
    afterError: afterError,
    resolvePeer: resolvePeer,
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
    final client = KubeDeskClient.instance;
    return _drive(
      context,
      ConnectRequest(peerId: device.id, path: ConnectPath.direct),
      (request) => client.beginConnectLan(device, request),
      label: device.name,
    );
  }

  /// Joins through a guest link. The other side still has to confirm; a link
  /// works once, so a refusal is explained and never retried silently. A
  /// password or a changed key is asked for like on any connection.
  static Future<void> runGuest(BuildContext context, String url) {
    final client = KubeDeskClient.instance;
    final link = url.trim();
    final uri = Uri.tryParse(link);
    final label =
        (uri?.scheme == 'kubedesk' ? uri?.queryParameters['id'] : null) ??
        context.l10n.connectGuestFallbackLabel;
    return _drive(
      context,
      ConnectRequest(peerId: label),
      (request) => client.beginConnectGuest(link, request),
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
    ResolveConnectPeer? resolvePeer,
  }) async {
    var ownsSlot = false;
    bool acquire() {
      if (running.value) return false;
      ownsSlot = true;
      running.value = true;
      return true;
    }

    void release() {
      if (!ownsSlot) return;
      ownsSlot = false;
      running.value = false;
    }

    if (!context.mounted || !acquire()) return null;
    final l = context.l10n;
    final peerLabel = label ?? request.peerId;
    final workspace = openTab ? Workspace.instance : null;
    final tab = openTab ? ConnectionTab(peerLabel) : null;
    final pending = tab == null ? null : workspace!.openConnection(tab, viewId: intoWindow);
    var promoted = false;
    try {
      var current = request;
      if (resolvePeer != null && tab != null) {
        final peer = await resolvePeer(tab.closed);
        if (peer == null || tab.isClosed) return null;
        current = current.copyWith(peerId: peer);
      }
      if (byDeviceId) current = withSavedCodec(current);
      // Passwords are only remembered for device IDs, not for addresses.
      final canRemember = byDeviceId && isDeviceId(current.peerId);
      // A stale saved password is dropped by the core; the retry carries none.
      var savedRejected = false;
      String? notice;
      // An attempt that was made before this flow began is the first one.
      _Attempt? made = afterError == null ? null : _Attempt.failed(afterError);
      while (true) {
        if (tab?.isClosed ?? !context.mounted) return null;
        final attempt =
            made ??
            await _attempt(
              context.mounted ? context : null,
              current,
              start,
              peerLabel,
              tab: tab,
              canUsePassword: byDeviceId && current.password == null,
              notice: notice,
            );
        made = null;
        notice = null;
        if (attempt.cancelled) return null;
        if (attempt.wantsPassword) {
          if (tab?.isClosed ?? !context.mounted) return null;
          final next = await _askPassword(
            context.mounted ? context : null,
            current,
            peerLabel,
            tab: tab,
            canRemember: canRemember,
          );
          if (next == null) return null;
          current = next;
          continue;
        }
        final session = attempt.session;
        if (session != null) {
          if (pending != null) {
            promoted = workspace!.completeConnection(pending, session);
            if (!promoted) {
              session.close().ignore();
              return null;
            }
          }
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
        if (tab?.isClosed ?? !context.mounted) return null;
        final error = attempt.error!;
        if (error.code == KdErrorCode.savedPasswordRejected && !savedRejected) {
          savedRejected = true;
          SavedPasswords.changed();
          notice = l.connectSavedPasswordRejected;
          continue;
        }
        final next = await _resolve(
          context.mounted ? context : null,
          l,
          current,
          error,
          peerLabel,
          tab: tab,
          acquire: acquire,
          release: release,
          guest: guest,
          canRemember: canRemember,
          savedRejected: savedRejected,
        );
        if (next == null) return null;
        current = next;
      }
    } finally {
      if (pending != null && !promoted) unawaited(workspace!.closeTab(pending.id));
      tab?.close();
      release();
    }
  }

  /// One attempt, owned by its tab or by a dialog for callers without a tab.
  ///
  /// "Cancel" and "Use a password instead" ask the attempt to stop;
  /// implementations that cannot abort a pending `connect` only detach the
  /// interface: the result is ignored and a session that still arrives later
  /// is closed right away. [canUsePassword] offers the second one while the
  /// other side is asked to confirm; [notice] is shown in the dialog.
  static Future<_Attempt> _attempt(
    BuildContext? context,
    ConnectRequest request,
    _Starter start,
    String label, {
    ConnectionTab? tab,
    bool canUsePassword = false,
    String? notice,
  }) async {
    final stage = ValueNotifier(SessionStateKind.connecting);
    final leave = Completer<_Leave>();
    var tracking = true;
    void leaveWith(_Leave how) {
      if (!leave.isCompleted) leave.complete(how);
    }

    final usePassword = canUsePassword ? () => leaveWith(_Leave.usePassword) : null;
    DialogRoute<void>? route;
    if (tab != null) {
      tab.begin(notice: notice, usePassword: usePassword);
      await Future.any([WidgetsBinding.instance.endOfFrame, tab.closed]);
      if (tab.isClosed) return const _Attempt.cancelled();
    } else {
      route = DialogRoute<void>(
        context: context!,
        barrierDismissible: false,
        builder: (_) => ConnectingDialog(
          peerId: label,
          stage: stage,
          onCancel: () => leaveWith(_Leave.cancel),
          onUsePassword: usePassword,
          notice: notice,
        ),
      );
      unawaited(Navigator.of(context, rootNavigator: true).push(route));
    }

    final ClientAttempt<RemoteSession> nativeAttempt;
    final Future<Object> pending;
    final Object first;
    try {
      nativeAttempt = start(
        request.copyWith(
          onStage: (value) {
            if (!tracking || (tab?.isClosed ?? false)) return;
            request.onStage?.call(value);
            if (tab == null) {
              stage.value = value;
            } else {
              tab.stage(value);
            }
          },
          onSas: (value) {
            if (!tracking || (tab?.isClosed ?? false)) return;
            request.onSas?.call(value);
            tab?.sas(value);
          },
        ),
      );
      pending = nativeAttempt.result.then<Object>(
        (session) => session,
        onError: (Object error) => error is KdError ? error : KdError('unknown', '$error'),
      );
      first = await Future.any<Object>([
        pending,
        leave.future,
        if (tab != null) tab.closed.then((_) => _Leave.cancel),
      ]);
    } on Object catch (error) {
      return _Attempt.failed(error is KdError ? error : KdError('unknown', '$error'));
    } finally {
      tracking = false;
      if (route != null && route.isActive) {
        if (route.isCurrent) {
          route.navigator!.pop();
        } else {
          route.navigator!.removeRoute(route);
        }
      }
    }
    if (first is _Leave) {
      final stopped = Future<void>.sync(nativeAttempt.cancel);
      pending.then((late) {
        if (late is RemoteSession) late.close().ignore();
      }).ignore();
      if (first == _Leave.cancel) {
        stopped.ignore();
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
    BuildContext? context,
    ConnectRequest request,
    String label, {
    required bool canRemember,
    ConnectionTab? tab,
    String? notice,
  }) async {
    final wasWrong = request.password != null;
    final entry = await (tab != null
        ? tab.ask<PasswordEntry>(
            (answer) => ConnectPasswordCard(
              peerName: label,
              wasWrong: wasWrong,
              canRemember: canRemember,
              notice: notice,
              onAnswer: answer,
            ),
            kind: ConnectCardKind.password,
          )
        : showDialog<PasswordEntry>(
            context: context!,
            builder: (_) => PasswordPromptDialog(
              peerId: label,
              wasWrong: wasWrong,
              canRemember: canRemember,
              notice: notice,
            ),
          ));
    return entry == null
        ? null
        : request.copyWith(password: entry.password, rememberPassword: entry.remember);
  }

  /// Shows the dialog for [error]; returns the request to run next, or null
  /// when the user gives up. For a guest link ([guest]) any other error is
  /// explained with the link's own texts.
  static Future<ConnectRequest?> _resolve(
    BuildContext? context,
    AppLocalizations l,
    ConnectRequest request,
    KdError error,
    String label, {
    bool guest = false,
    ConnectionTab? tab,
    required bool Function() acquire,
    required VoidCallback release,
    required bool canRemember,
    required bool savedRejected,
  }) async {
    final info = request.tunnelOnly && error.code == KdErrorCode.permissionDenied
        ? describeForwardingDenied(l)
        : describeConnectError(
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
          tab: tab,
          canRemember: canRemember,
          notice: savedRejected && request.password == null
              ? l.connectSavedPasswordRejectedAsk
              : null,
        );
      case KdErrorCode.peerKeyChanged:
        final accepted = await (tab != null
            ? tab.ask<bool>(
                (answer) => ConnectKeyChangedCard(peerName: label, onAnswer: answer),
                kind: ConnectCardKind.identity,
              )
            : showDialog<bool>(
                context: context!,
                builder: (_) => PeerKeyChangedDialog(info: info),
              ));
        return (accepted ?? false) ? request.copyWith(acceptNewPeerKey: true) : null;
      default:
        return _showError(
          context,
          request,
          guest ? describeGuestLinkError(l, error, label: label) : info,
          tab: tab,
          acquire: acquire,
          release: release,
        );
    }
  }

  static Future<ConnectRequest?> _showError(
    BuildContext? context,
    ConnectRequest request,
    ConnectErrorInfo info, {
    ConnectionTab? tab,
    required bool Function() acquire,
    required VoidCallback release,
  }) async {
    final ConnectErrorAction? action;
    if (tab == null) {
      action = await showDialog<ConnectErrorAction>(
        context: context!,
        builder: (_) => ConnectErrorDialog(info: info),
      );
    } else {
      final answer = tab.ask<ConnectErrorAction>(
        (choose) => ValueListenableBuilder(
          valueListenable: running,
          builder: (context, busy, _) => ConnectErrorCard(
            info: info,
            retryEnabled: !busy,
            onAction: (action) {
              if (!tab.isClosed && (action != ConnectErrorAction.retry || acquire())) {
                choose(action);
              }
            },
          ),
        ),
        kind: ConnectCardKind.failure,
      );
      release();
      action = await answer;
    }
    switch (action) {
      case ConnectErrorAction.retry:
        // The app is trying to get the server back anyway; do not wait for its timer.
        if (info.code == KdErrorCode.serverUnavailable) {
          unawaited(KubeDeskClient.instance.reconnectServer());
        }
        return request;
      case ConnectErrorAction.openSettings:
        if (tab != null) Workspace.instance.activateTab(homeTabId);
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
