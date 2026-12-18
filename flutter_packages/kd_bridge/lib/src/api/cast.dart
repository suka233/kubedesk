import 'client.dart';
import 'errors.dart';
import 'session.dart';

enum CastReach { lan, server }

enum CastSourceKind { display, window }

class CastTarget {
  const CastTarget({
    required this.id,
    required this.name,
    required this.platform,
    required this.reach,
    required this.acceptsCasts,
    required this.trusted,
    this.online,
    this.addresses = const [],
    this.fingerprint,
  });

  final String id;
  final String name;
  final String platform;
  final CastReach reach;

  /// Unverified discovery hint.
  final bool acceptsCasts;
  final bool trusted;

  /// Server presence when available.
  final bool? online;
  final List<String> addresses;
  final String? fingerprint;
}

class CastSource {
  const CastSource({
    required this.kind,
    required this.id,
    required this.name,
    required this.width,
    required this.height,
  });

  final CastSourceKind kind;
  final String id;
  final String name;
  final int width;
  final int height;
}

class CastOptions {
  const CastOptions({
    required this.source,
    this.withAudio = true,
    this.allowControl = false,
  });

  final CastSource source;
  final bool withAudio;
  final bool allowControl;
}

class CastReceiverState {
  const CastReceiverState({
    this.receiving = false,
    this.code,
    this.qrPayload,
    this.trustedDirect = false,
    this.current,
  });

  final bool receiving;
  final String? code;
  final String? qrPayload;
  final bool trustedDirect;
  final IncomingCast? current;
}

class IncomingCast {
  IncomingCast({
    required this.sessionId,
    required this.fromId,
    required this.fromName,
    required this.sourceName,
    required this.controlAllowed,
    required this.session,
  }) : firstFrame = _firstFrame(session);

  final String sessionId;
  final String fromId;
  final String fromName;
  final String sourceName;
  final bool controlAllowed;
  final RemoteSession session;

  /// Completes when the first frame is ready to show, or with false if playback closes first.
  final Future<bool> firstFrame;

  static Future<bool> _firstFrame(RemoteSession viewer) async {
    if (viewer case final SessionFramePresentation presentation) {
      if (presentation.hasPresentedFrame() == true) return true;
      return presentation.framePresentationChanges.any(
        (_) => presentation.hasPresentedFrame() == true,
      );
    }
    if (viewer.latestFrame != null) return true;
    return await viewer.frames?.isEmpty == false;
  }

  Future<void> stop() => session.close();
}

enum CastSendingPhase {
  connecting,
  waitingApproval,
  live,
  ended,

  /// The iOS system broadcast picker is waiting for the user to start capture.
  waitingBroadcast,
}

/// Why a cast stopped or failed to start.
enum CastEndReason {
  localStop,
  remoteStop,
  replaced,
  network,
  rejected,
  codeWrong,
  codeExpired,
  busy,
  receiveDisabled,
  unsupported,
  policyDenied,
  unreachable,
  appClosed,
  protocolError,
  authenticationFailed,
  permissionDenied,
  idleTimeout,
  internalError,
  windowsSessionEnded,
  unknown,
}

class CastSendingState {
  const CastSendingState(this.phase, {this.reason, this.sas});

  final CastSendingPhase phase;

  /// Legacy connection error code or session close reason. Prefer [endReason].
  final String? reason;

  /// Six digits to compare with the receiving device during local approval.
  final String? sas;

  /// The terminal cause, available in the ended phase.
  CastEndReason? get endReason => phase != CastSendingPhase.ended
      ? null
      : switch (reason) {
          'local' || KdErrorCode.cancelled => CastEndReason.localStop,
          'normal' ||
          'remote' ||
          'disconnected_by_host' ||
          'host_shutdown' => CastEndReason.remoteStop,
          'replaced' => CastEndReason.replaced,
          KdErrorCode.network => CastEndReason.network,
          KdErrorCode.castRejected => CastEndReason.rejected,
          KdErrorCode.castCodeWrong => CastEndReason.codeWrong,
          KdErrorCode.castCodeExpired => CastEndReason.codeExpired,
          KdErrorCode.castBusy => CastEndReason.busy,
          KdErrorCode.castReceiveDisabled => CastEndReason.receiveDisabled,
          KdErrorCode.castUnsupported => CastEndReason.unsupported,
          KdErrorCode.castPolicyDenied || KdErrorCode.endedByPolicy => CastEndReason.policyDenied,
          KdErrorCode.castUnreachable => CastEndReason.unreachable,
          KdErrorCode.nearAppClosed => CastEndReason.appClosed,
          'protocol_error' => CastEndReason.protocolError,
          'auth_failed' => CastEndReason.authenticationFailed,
          'permission_denied' => CastEndReason.permissionDenied,
          'idle_timeout' => CastEndReason.idleTimeout,
          'internal_error' => CastEndReason.internalError,
          'windows_session_ended' => CastEndReason.windowsSessionEnded,
          _ => CastEndReason.unknown,
        };
}

class CastScreen {
  const CastScreen({
    required this.pixelWidth,
    required this.pixelHeight,
    required this.scale,
    required this.refreshHz,
    required this.platform,
    required this.touch,
  });

  final int pixelWidth;
  final int pixelHeight;
  final double scale;
  final double refreshHz;
  final String platform;
  final bool touch;
}

abstract class CastSending {
  String get id;
  CastTarget get target;
  CastSource get source;
  Stream<CastSendingState> get state;
  CastSendingState get currentState;

  /// Available once the receiving device accepts.
  CastScreen? get receiverScreen;

  Future<void> stop();
}

/// Cast approval is also delivered through [KubeDeskClient.incomingRequests].
abstract class CastOffer implements IncomingRequest {
  String get fromId;
  String get fromName;
  String get sourceName;
  bool get withAudio;
  bool get allowControl;
  bool get replacesCurrent;

  Future<void> accept();
  @override
  Future<void> reject();
}

abstract class CastApi {
  Stream<CastReceiverState> get receiverState;
  CastReceiverState get currentReceiverState;
  Future<void> setReceiving(bool on);
  Future<void> setTrustedDirect(bool on);
  Stream<CastOffer> get offers;

  Stream<List<CastTarget>> get targets;
  Future<List<CastSource>> sources();

  /// On iOS, the attempt returns once the system broadcast can be started.
  ClientAttempt<CastSending> startCast(CastTarget target, CastOptions options, {String? code});

  /// On iOS, presents the same prepared state as [startCast].
  ClientAttempt<CastSending> startCastFromQr(String payload, CastOptions options);
  Stream<List<CastSending>> get sending;

  /// The current sending list, including attempts still connecting or awaiting approval.
  List<CastSending> get currentSending;

  Future<void> stopSending();
}
