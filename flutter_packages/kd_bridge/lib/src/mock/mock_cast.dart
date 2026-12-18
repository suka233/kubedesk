import 'dart:async';

import '../api/cast.dart';
import '../api/client.dart';
import '../api/errors.dart';
import '../api/models.dart';
import '../cast_state.dart';
import 'mock_options.dart';
import 'mock_session.dart';

/// Deterministic cast scenarios for UI development.
class MockCast implements CastApi {
  MockCast(this.options, this._request);

  final MockOptions options;
  final void Function(CastOffer) _request;
  final _receivers = StreamController<CastReceiverState>.broadcast();
  final _offers = StreamController<CastOffer>.broadcast();
  final _sending = StreamController<List<CastSending>>.broadcast();
  final _active = <String, CastSendingController>{};
  final _broadcastStarts = <String, void Function()>{};
  final _pending = <CastApproval>{};
  CastReceiverState _current = const CastReceiverState();
  int _sequence = 0;
  int _code = 314159;
  Timer? _offerTimer;

  /// Target IDs whose outcomes can be demonstrated in any mock client.
  static const targetList = <CastTarget>[
    CastTarget(
      id: 'living-room',
      name: 'Living Room',
      platform: 'windows',
      reach: CastReach.lan,
      acceptsCasts: true,
      trusted: true,
      online: true,
    ),
    CastTarget(
      id: 'tablet',
      name: 'Tablet',
      platform: 'android',
      reach: CastReach.lan,
      acceptsCasts: true,
      trusted: false,
      online: true,
    ),
    CastTarget(
      id: 'studio',
      name: 'Studio',
      platform: 'macos',
      reach: CastReach.server,
      acceptsCasts: false,
      trusted: true,
      online: true,
    ),
    CastTarget(
      id: 'office',
      name: 'Office',
      platform: 'linux',
      reach: CastReach.server,
      acceptsCasts: false,
      trusted: false,
      online: false,
    ),
  ];

  static const sourceList = <CastSource>[
    CastSource(
      kind: CastSourceKind.display,
      id: '1',
      name: 'Main Display',
      width: 1920,
      height: 1080,
    ),
    CastSource(
      kind: CastSourceKind.display,
      id: '2',
      name: 'Second Display',
      width: 2560,
      height: 1440,
    ),
    CastSource(
      kind: CastSourceKind.window,
      id: 'window-1',
      name: 'Notes',
      width: 1024,
      height: 700,
    ),
  ];

  @override
  CastReceiverState get currentReceiverState => _current;
  @override
  Stream<CastReceiverState> get receiverState => castSnapshots(() => _current, _receivers.stream);
  @override
  Stream<CastOffer> get offers => _offers.stream;
  @override
  Stream<List<CastTarget>> get targets => Stream.value(targetList);
  @override
  Future<List<CastSource>> sources() async =>
      options.platform == DevicePlatform.ios ? [sourceList.first] : sourceList;
  @override
  Stream<List<CastSending>> get sending => castSnapshots(() => currentSending, _sending.stream);
  @override
  List<CastSending> get currentSending => List.unmodifiable(_active.values);

  void _publish({bool? receiving, bool? trusted, IncomingCast? incoming}) {
    final on = receiving ?? _current.receiving;
    _current = CastReceiverState(
      receiving: on,
      code: on ? '$_code' : null,
      qrPayload: on
          ? 'kubedesk://cast?id=mock-receiver&address=192.0.2.8%3A5000&code=$_code'
          : null,
      trustedDirect: trusted ?? _current.trustedDirect,
      current: on ? incoming : null,
    );
    _receivers.add(_current);
  }

  @override
  Future<void> setReceiving(bool on) async {
    if (on == _current.receiving) return;
    _offerTimer?.cancel();
    if (!on) {
      for (final offer in _pending) {
        offer.finish();
      }
      _pending.clear();
      await _current.current?.stop();
    } else {
      _code++;
      _offerTimer = Timer(const Duration(milliseconds: 750), () {
        if (_current.receiving) simulateOffer();
      });
    }
    _publish(receiving: on);
  }

  @override
  Future<void> setTrustedDirect(bool on) async => _publish(trusted: on, incoming: _current.current);

  /// Shows a cast offer in both the general approval and cast-specific streams.
  CastOffer simulateOffer({bool allowControl = false, bool withAudio = true}) {
    if (!_current.receiving) throw const KdError(KdErrorCode.castBusy);
    final sas = _approvalSas(++_sequence);
    late final CastApproval offer;
    offer = CastApproval(
      fromId: 'mock-sender',
      fromName: 'Studio Laptop',
      sourceName: 'Main Display',
      withAudio: withAudio,
      allowControl: allowControl,
      replacesCurrent: _current.current != null,
      fingerprint: 'ABCD-EFGH',
      sas: sas,
      firstContact: true,
      expiresAt: DateTime.now().add(const Duration(seconds: 30)),
      decide: (accepted) async {
        _pending.remove(offer);
        if (!accepted) return;
        await _current.current?.stop();
        if (!_current.receiving) throw const KdError(KdErrorCode.castCodeExpired);
        final id = 'mock-incoming-${++_sequence}';
        final session = MockRemoteSession(
          options: options,
          sessionId: id,
          peerId: offer.fromId,
          peerName: offer.fromName,
          viewOnly: !allowControl,
        );
        _code++;
        _publish(
          incoming: IncomingCast(
            sessionId: id,
            fromId: offer.fromId,
            fromName: offer.fromName,
            sourceName: offer.sourceName,
            controlAllowed: allowControl,
            session: session,
          ),
        );
        unawaited(
          session.state.firstWhere((state) => state.isClosed).then((_) {
            if (_current.current?.sessionId == id) _publish();
          }),
        );
      },
    );
    _pending.add(offer);
    _request(offer);
    _offers.add(offer);
    return offer;
  }

  @override
  ClientAttempt<CastSending> startCast(CastTarget target, CastOptions options, {String? code}) {
    final ios = this.options.platform == DevicePlatform.ios;
    if (ios && (options.source.kind != CastSourceKind.display || _active.isNotEmpty)) {
      final error = _active.isEmpty ? KdErrorCode.castUnsupported : KdErrorCode.castBusy;
      return ClientAttempt(Future.error(KdError(error)), () async {});
    }
    final sequence = ++_sequence;
    final id = 'mock-cast-$sequence';
    final terminal = Completer<void>();
    void end(String reason) {
      final cast = _active.remove(id);
      if (cast == null) return;
      _broadcastStarts.remove(id);
      cast.update(CastSendingPhase.ended, reason: reason);
      terminal.complete();
      _sending.add(currentSending);
    }

    final cast = CastSendingController(id, target, options.source, () async => end('local'));
    _active[id] = cast;
    _sending.add(currentSending);
    Future<void> step(Duration time) async {
      await Future.any([Future<void>.delayed(time), terminal.future]);
      if (terminal.isCompleted) throw const KdError(KdErrorCode.castRejected);
    }

    Future<CastSending> connect() async {
      try {
        cast.update(CastSendingPhase.connecting);
        await step(const Duration(milliseconds: 200));
        final error = switch (target.id) {
          KdErrorCode.castCodeWrong => KdErrorCode.castCodeWrong,
          KdErrorCode.castCodeExpired => KdErrorCode.castCodeExpired,
          KdErrorCode.castRejected => KdErrorCode.castRejected,
          KdErrorCode.castBusy => KdErrorCode.castBusy,
          KdErrorCode.castReceiveDisabled => KdErrorCode.castReceiveDisabled,
          KdErrorCode.castUnsupported => KdErrorCode.castUnsupported,
          KdErrorCode.castPolicyDenied => KdErrorCode.castPolicyDenied,
          KdErrorCode.nearAppClosed => KdErrorCode.nearAppClosed,
          KdErrorCode.castUnreachable || 'office' => KdErrorCode.castUnreachable,
          _ when code != null && code != '123456' => KdErrorCode.castCodeWrong,
          _ => null,
        };
        if (!target.trusted && code == null) {
          cast.update(CastSendingPhase.waitingApproval, sas: _approvalSas(sequence));
          await step(const Duration(milliseconds: 450));
        }
        if (error != null) throw KdError(error);
        cast.receiverScreen = CastScreen(
          pixelWidth: 1920,
          pixelHeight: 1080,
          scale: 1,
          refreshHz: 60,
          platform: target.platform,
          touch: target.platform == 'android',
        );
        cast.update(CastSendingPhase.live);
        return cast;
      } on KdError catch (error) {
        end(error.code);
        rethrow;
      }
    }

    if (ios) {
      cast.update(CastSendingPhase.waitingBroadcast);
      _broadcastStarts[id] = () {
        unawaited(connect().then<void>((_) {}, onError: (Object _) {}));
      };
      return ClientAttempt(Future.value(cast), cast.stop);
    }
    return ClientAttempt(connect(), cast.stop);
  }

  /// Simulates confirmation in the iOS system broadcast picker.
  void simulateBroadcastStart(String id) => _broadcastStarts.remove(id)?.call();

  /// Simulates a live cast being closed by its viewer or losing its connection.
  void simulateSendingEnded(String id, {String reason = 'normal'}) {
    final cast = _active[id];
    if (cast == null || cast.currentState.phase != CastSendingPhase.live) return;
    _active.remove(id);
    cast.update(CastSendingPhase.ended, reason: reason);
    _sending.add(currentSending);
  }

  String _approvalSas(int number) => '${100000 + number % 900000}';

  @override
  ClientAttempt<CastSending> startCastFromQr(String payload, CastOptions options) {
    final uri = Uri.tryParse(payload);
    final fields = uri?.queryParameters ?? const <String, String>{};
    final code = fields['code'];
    final id = fields['id'];
    if (uri?.scheme != 'kubedesk' || uri?.host != 'cast' || id == null || code == null) {
      return ClientAttempt(Future.error(const KdError(KdErrorCode.castUnsupported)), () async {});
    }
    return startCast(
      targetList.where((target) => target.id == id).firstOrNull ??
          CastTarget(
            id: id,
            name: id,
            platform: '',
            reach: CastReach.lan,
            acceptsCasts: true,
            trusted: false,
          ),
      options,
      code: code == '$_code' ? '123456' : code,
    );
  }

  @override
  Future<void> stopSending() async {
    for (final cast in List.of(_active.values)) {
      await cast.stop();
    }
  }

  Future<void> dispose() async {
    await setReceiving(false);
    await stopSending();
    await Future.wait([_sending.close(), _offers.close(), _receivers.close()]);
  }
}
