import 'dart:async';

import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

/// A second-screen interface that the test drives: it keeps what it was asked, holds the
/// connection that was asked for until the test answers, and lets the test move the sessions
/// from one phase to the next.
class FakeSecondScreen implements SecondScreenApi {
  FakeSecondScreen({
    this.support = const SecondScreenHostSupport(supported: false, reason: 'unsupportedPlatform'),
  });

  SecondScreenHostSupport support;

  /// What every call of [becomeSecondScreen] was given.
  final started = <({ConnectRequest request, SecondScreenSide side})>[];

  /// How many connections were given up before they were answered.
  int cancelled = 0;

  /// The side [preferredSide] answers for a fingerprint.
  final preferred = <String, SecondScreenSide>{};

  final _supportChanges = StreamController<SecondScreenHostSupport>.broadcast();
  final _sessionChanges = StreamController<List<SecondScreenSession>>.broadcast();
  final _sessions = <_Fake>[];
  Completer<SecondScreenSession>? _pending;
  ConnectRequest? _request;
  int _sequence = 0;

  @override
  SecondScreenHostSupport get hostSupport => support;

  @override
  Stream<SecondScreenHostSupport> get hostSupportChanges =>
      Stream<SecondScreenHostSupport>.multi((output) {
        final sub = _supportChanges.stream.listen(output.add, onDone: output.close);
        output.add(support);
        output.onCancel = sub.cancel;
      });

  void simulateSupport(String? reason) {
    support = SecondScreenHostSupport(supported: reason == null, reason: reason);
    _supportChanges.add(support);
  }

  @override
  Stream<List<SecondScreenSession>> get sessions => Stream<List<SecondScreenSession>>.multi((
    output,
  ) {
    final sub = _sessionChanges.stream.listen(output.add, onDone: output.close);
    output.add(_snapshots());
    output.onCancel = sub.cancel;
  });

  List<SecondScreenSession> _snapshots() =>
      List.unmodifiable([for (final s in _sessions) s.snapshot()]);

  void _publish() => _sessionChanges.add(_snapshots());

  @override
  Future<SecondScreenSide> preferredSide(String fingerprint) async =>
      preferred[fingerprint] ?? SecondScreenSide.right;

  @override
  ClientAttempt<SecondScreenSession> useAsSecondScreen(
    CastTarget target, {
    SecondScreenSide side = SecondScreenSide.right,
    String? code,
  }) =>
      ClientAttempt(Future.error(const KdError(KdErrorCode.secondScreenUnsupported)), () async {});

  @override
  ClientAttempt<SecondScreenSession> becomeSecondScreen(
    ConnectRequest request, {
    SecondScreenSide side = SecondScreenSide.right,
  }) {
    started.add((request: request, side: side));
    final result = Completer<SecondScreenSession>();
    _pending = result;
    _request = request;
    request.onStage?.call(SessionStateKind.connecting);
    return ClientAttempt(result.future, () async {
      cancelled++;
      if (!result.isCompleted) result.completeError(const KdError(KdErrorCode.cancelled));
    });
  }

  /// Tells the connection that is held that it has reached [stage].
  void stage(SessionStateKind stage) => _request?.onStage?.call(stage);

  /// Tells the connection that is held the security code to compare with the other computer.
  void sas(String code) => _request?.onSas?.call(code);

  _Fake? _waiting;

  /// The connection that is held shows up in the list as a second screen that waits for the
  /// other side to allow it, with [sas] to compare, and no picture yet, the way the real thing
  /// does; [connect] then makes that one live.
  SecondScreenSession waitForApproval({String name = 'Studio Mac', String? sas}) {
    final id = 'fake-second-${++_sequence}';
    final viewer = MockRemoteSession(
      options: const MockOptions.test(),
      sessionId: id,
      peerId: name.toLowerCase().replaceAll(' ', '-'),
      peerName: name,
    )..simulatePermissions({SessionPermission.view, SessionPermission.input});
    final fake = _Fake(
      id: id,
      peerName: name,
      side: SecondScreenSide.right,
      width: 0,
      height: 0,
      viewer: viewer,
      onStop: _stop,
    )..sas = sas;
    fake.phase = SecondScreenPhase.waitingApproval;
    _sessions.add(fake);
    _waiting = fake;
    _publish();
    return fake.snapshot();
  }

  /// Answers the connection that is held: the second screen is up, with a viewing session.
  SecondScreenSession connect({
    String name = 'Studio Mac',
    SecondScreenSide side = SecondScreenSide.right,
    int width = 2560,
    int height = 1440,
    bool pen = false,
    int? refreshHz,
  }) {
    final waiting = _waiting;
    if (waiting != null) {
      // The one that was waiting for the other side goes live, with its real size.
      _waiting = null;
      waiting
        ..width = width
        ..height = height
        ..sas = null
        ..refreshHz = refreshHz
        ..move(SecondScreenPhase.live);
      _publish();
      final pending = _pending;
      _pending = null;
      pending?.complete(waiting.snapshot());
      return waiting.snapshot();
    }
    final id = 'fake-second-${++_sequence}';
    final viewer = MockRemoteSession(
      options: const MockOptions.test(),
      sessionId: id,
      peerId: name.toLowerCase().replaceAll(' ', '-'),
      peerName: name,
      supportsPen: pen,
    )..simulatePermissions({SessionPermission.view, SessionPermission.input});
    final fake = _Fake(
      id: id,
      peerName: name,
      side: side,
      width: width,
      height: height,
      viewer: viewer,
      onStop: _stop,
    )..refreshHz = refreshHz;
    _sessions.add(fake);
    _publish();
    final pending = _pending;
    _pending = null;
    pending?.complete(fake.snapshot());
    return fake.snapshot();
  }

  /// Answers the connection that is held with an error.
  void fail(String code) {
    final pending = _pending;
    _pending = null;
    if (pending != null && !pending.isCompleted) pending.completeError(KdError(code));
  }

  /// Moves the second screen with [id] to [phase].
  void setPhase(String id, SecondScreenPhase phase, {String? reason}) {
    final fake = _sessions.where((s) => s.id == id).firstOrNull;
    if (fake == null) return;
    fake.move(phase, reason: reason);
    _publish();
  }

  /// A second screen goes away without a word.
  void remove(String id) => _remove(id);

  void _stop(String id) {
    setPhase(id, SecondScreenPhase.ended, reason: 'local');
    _remove(id);
  }

  void _remove(String id) {
    final fake = _sessions.where((s) => s.id == id).firstOrNull;
    if (fake == null) return;
    fake.move(SecondScreenPhase.ended);
    _sessions.remove(fake);
    unawaited(fake.viewer.close());
    _publish();
  }

  /// The second screens now.
  List<SecondScreenSession> get current => _snapshots();

  Future<void> dispose() async {
    for (final s in List.of(_sessions)) {
      _remove(s.id);
    }
    await _supportChanges.close();
    await _sessionChanges.close();
  }
}

class _Fake {
  _Fake({
    required this.id,
    required this.peerName,
    required this.side,
    required this.width,
    required this.height,
    required this.viewer,
    required this.onStop,
  });

  final String id;
  final String peerName;
  SecondScreenSide side;
  int width;
  int height;
  String? sas;
  int? refreshHz;
  final MockRemoteSession viewer;
  final void Function(String) onStop;
  SecondScreenPhase phase = SecondScreenPhase.live;
  String? reason;
  final _phases = StreamController<SecondScreenPhase>.broadcast();

  void move(SecondScreenPhase to, {String? reason}) {
    if (phase == to) return;
    phase = to;
    this.reason = reason;
    _phases.add(to);
  }

  SecondScreenSession snapshot() => SecondScreenSession(
    id: id,
    role: SecondScreenRole.display,
    peerId: viewer.peerId,
    peerName: peerName,
    side: side,
    pixelWidth: width,
    pixelHeight: height,
    scale: 2,
    phase: Stream<SecondScreenPhase>.multi((output) {
      final sub = _phases.stream.listen(output.add, onDone: output.close);
      output.add(phase);
      output.onCancel = sub.cancel;
    }),
    currentPhase: phase,
    endReason: reason,
    sas: phase == SecondScreenPhase.waitingApproval ? sas : null,
    refreshHz: refreshHz,
    // A second screen that waits to be allowed has no picture yet.
    session: phase == SecondScreenPhase.waitingApproval ? null : viewer,
    setSide: (s) async {
      side = s;
    },
    stop: () async => onStop(id),
  );
}

/// A mock client whose second screens are [fake], for the tests that hold a connection or move
/// a session by hand.
class FakeSecondScreenClient extends MockKubeDeskClient {
  FakeSecondScreenClient(this.fake, {super.options});

  final FakeSecondScreen fake;

  @override
  SecondScreenApi get secondScreen => fake;
}
