import 'client.dart';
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
  const IncomingCast({
    required this.sessionId,
    required this.fromId,
    required this.fromName,
    required this.sourceName,
    required this.controlAllowed,
    required this.session,
  });

  final String sessionId;
  final String fromId;
  final String fromName;
  final String sourceName;
  final bool controlAllowed;
  final RemoteSession session;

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

class CastSendingState {
  const CastSendingState(this.phase, {this.reason});

  final CastSendingPhase phase;

  /// Connection error code or session close reason, when ended.
  final String? reason;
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
  Future<void> stopSending();
}
