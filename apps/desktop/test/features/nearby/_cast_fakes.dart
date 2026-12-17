import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

/// Devices a test can cast to: every combination of reach, receiving and trust the page tells.
const castTestTargets = <CastTarget>[
  CastTarget(
    id: 'living-room',
    name: 'Living Room PC',
    platform: 'windows',
    reach: CastReach.lan,
    acceptsCasts: true,
    trusted: true,
    online: true,
  ),
  CastTarget(
    id: 'tablet',
    name: 'Kitchen Tablet',
    platform: 'android',
    reach: CastReach.lan,
    acceptsCasts: true,
    trusted: false,
    online: true,
  ),
  CastTarget(
    id: 'studio',
    name: 'Studio Mac',
    platform: 'macos',
    reach: CastReach.server,
    acceptsCasts: false,
    trusted: true,
    online: true,
  ),
  CastTarget(
    id: 'office',
    name: 'Office Linux',
    platform: 'linux',
    reach: CastReach.server,
    acceptsCasts: false,
    trusted: false,
    online: false,
  ),
];

const castTestScreen = CastSource(
  kind: CastSourceKind.display,
  id: '1',
  name: 'Main Display',
  width: 2560,
  height: 1440,
);

const castTestSecondScreen = CastSource(
  kind: CastSourceKind.display,
  id: '2',
  name: 'Second Display',
  width: 1920,
  height: 1080,
);

const castTestWindow = CastSource(
  kind: CastSourceKind.window,
  id: 'window-1',
  name: 'Notes',
  width: 1024,
  height: 700,
);

/// A cast that the test moves from one phase to the next by hand.
class FakeSending implements CastSending {
  FakeSending(this.id, this.target, this.source, this._onEnd);

  @override
  final String id;
  @override
  final CastTarget target;
  @override
  final CastSource source;
  final void Function(FakeSending) _onEnd;
  final _changes = StreamController<CastSendingState>.broadcast();
  CastSendingState _current = const CastSendingState(CastSendingPhase.connecting);

  @override
  CastScreen? receiverScreen;
  @override
  CastSendingState get currentState => _current;
  @override
  Stream<CastSendingState> get state => Stream<CastSendingState>.multi((output) {
    final sub = _changes.stream.listen(output.add, onDone: output.close);
    output.add(_current);
    output.onCancel = sub.cancel;
  });

  void moveTo(CastSendingPhase phase, {String? reason, String? sas}) {
    if (_current.phase == CastSendingPhase.ended) return;
    _current = CastSendingState(phase, reason: reason, sas: sas);
    _changes.add(_current);
    if (phase == CastSendingPhase.ended) {
      unawaited(_changes.close());
      _onEnd(this);
    }
  }

  @override
  Future<void> stop() async => moveTo(CastSendingPhase.ended, reason: 'local');
}

/// A casting interface that the test drives: it lists what it is given, starts casts that stay
/// in the connecting phase until the test settles them, and keeps what it was asked.
class FakeCast implements CastApi {
  FakeCast({
    this.targetList = castTestTargets,
    this.sourceList = const [castTestScreen],
    this.searching = false,
  });

  List<CastTarget> targetList;
  List<CastSource> sourceList;

  /// The list of devices has not come yet.
  bool searching;
  int targetSubscriptions = 0;

  /// What every call of [startCast] was given: the target, the options and the code.
  final started = <({CastTarget target, CastOptions options, String? code})>[];
  final active = <FakeSending>[];
  final _results = <String, Completer<CastSending>>{};
  final _sendingChanges = StreamController<List<CastSending>>.broadcast();
  final _receiverChanges = StreamController<CastReceiverState>.broadcast();
  CastReceiverState _receiver = const CastReceiverState();
  int _sequence = 0;

  /// Calls of [stopSending].
  int stopAllCalls = 0;

  @override
  CastReceiverState get currentReceiverState => _receiver;
  @override
  Stream<CastReceiverState> get receiverState => Stream<CastReceiverState>.multi((output) {
    final sub = _receiverChanges.stream.listen(output.add, onDone: output.close);
    output.add(_receiver);
    output.onCancel = sub.cancel;
  });

  /// Sets what the receiving side shows, as the native side would report it.
  void publish({
    bool? receiving,
    String? code,
    String? qr,
    bool? trusted,
    IncomingCast? current,
  }) {
    final on = receiving ?? _receiver.receiving;
    _receiver = CastReceiverState(
      receiving: on,
      code: on ? (code ?? _receiver.code ?? '314159') : null,
      qrPayload: on ? (qr ?? _receiver.qrPayload ?? 'kubedesk://cast?id=me&code=314159') : null,
      trustedDirect: trusted ?? _receiver.trustedDirect,
      current: on ? (current ?? _receiver.current) : null,
    );
    _receiverChanges.add(_receiver);
  }

  @override
  Future<void> setReceiving(bool on) async => publish(receiving: on);

  @override
  Future<void> setTrustedDirect(bool on) async => publish(trusted: on);

  @override
  Stream<CastOffer> get offers => const Stream.empty();

  @override
  Stream<List<CastTarget>> get targets => Stream<List<CastTarget>>.multi((output) {
    targetSubscriptions++;
    if (!searching) output.add(targetList);
    output.onCancel = () => targetSubscriptions--;
  });

  @override
  Future<List<CastSource>> sources() async => sourceList;

  @override
  List<CastSending> get currentSending => List.unmodifiable(active);

  @override
  Stream<List<CastSending>> get sending => Stream<List<CastSending>>.multi((output) {
    final sub = _sendingChanges.stream.listen(output.add, onDone: output.close);
    output.add(List.unmodifiable(active));
    output.onCancel = sub.cancel;
  });

  @override
  ClientAttempt<CastSending> startCast(CastTarget target, CastOptions options, {String? code}) {
    started.add((target: target, options: options, code: code));
    final cast = FakeSending('fake-${++_sequence}', target, options.source, (ended) {
      active.remove(ended);
      _sendingChanges.add(List.unmodifiable(active));
      final result = _results[ended.id];
      if (result != null && !result.isCompleted) {
        result.completeError(const KdError(KdErrorCode.castRejected));
      }
    });
    active.add(cast);
    final result = Completer<CastSending>();
    _results[cast.id] = result;
    _sendingChanges.add(List.unmodifiable(active));
    return ClientAttempt(result.future, cast.stop);
  }

  @override
  ClientAttempt<CastSending> startCastFromQr(String payload, CastOptions options) {
    final id = Uri.tryParse(payload)?.queryParameters['id'] ?? 'unknown';
    return startCast(
      castTestTargets.where((t) => t.id == id).firstOrNull ??
          CastTarget(
            id: id,
            name: id,
            platform: 'windows',
            reach: CastReach.lan,
            acceptsCasts: true,
            trusted: false,
          ),
      options,
    );
  }

  /// Makes the last started cast live, and resolves its attempt.
  FakeSending goLive({CastScreen? screen}) {
    final cast = active.last;
    cast.receiverScreen =
        screen ??
        const CastScreen(
          pixelWidth: 1920,
          pixelHeight: 1080,
          scale: 1,
          refreshHz: 60,
          platform: 'windows',
          touch: false,
        );
    cast.moveTo(CastSendingPhase.live);
    _results[cast.id]?.complete(cast);
    return cast;
  }

  /// Fails the last started cast with [code], the way the other device or the network would.
  void fail(String code) {
    final cast = active.last;
    final result = _results[cast.id];
    if (result != null && !result.isCompleted) result.completeError(KdError(code));
    cast.moveTo(CastSendingPhase.ended, reason: code);
  }

  @override
  Future<void> stopSending() async {
    stopAllCalls++;
    for (final cast in List.of(active)) {
      await cast.stop();
    }
  }
}

/// A mock client whose casting is [cast], for the tests that need to hold a cast in a phase.
class FakeCastClient extends MockKubeDeskClient {
  FakeCastClient(this.fake, {super.options});

  final FakeCast fake;

  @override
  CastApi get cast => fake;
}

/// Installs [fake] as the casting of the running client, and returns it.
Future<FakeCast> installFakeCast(
  WidgetTester tester, {
  FakeCast? fake,
  MockOptions options = const MockOptions.test(),
}) async {
  final cast = fake ?? FakeCast();
  final client = FakeCastClient(cast, options: options);
  KubeDeskClient.instance = client;
  await tester.runAsync(() => client.start(dataDir: '.'));
  addTearDown(() => unawaited(client.dispose()));
  return cast;
}
