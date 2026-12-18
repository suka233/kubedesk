import 'dart:async';

import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

import '_cast_fakes.dart';

/// A second-screen interface that the test drives: it keeps what it was asked, holds the
/// connection that was asked for until the test answers, and lets the test move the sessions
/// from one phase to the next. It can host second screens and be one.
class FakeSecondScreen implements SecondScreenApi {
  FakeSecondScreen({this.support = const SecondScreenHostSupport(supported: true)});

  SecondScreenHostSupport support;

  /// What every call of [useAsSecondScreen] was given.
  final used = <({CastTarget target, SecondScreenSide side, String? code})>[];

  /// What every call of [becomeSecondScreen] was given.
  final became = <({ConnectRequest request, SecondScreenSide side})>[];

  /// How many connections were given up before they were answered.
  int cancelled = 0;

  /// The side [preferredSide] answers for a fingerprint.
  final preferred = <String, SecondScreenSide>{};

  final _supportChanges = StreamController<SecondScreenHostSupport>.broadcast();
  final _sessionChanges = StreamController<List<SecondScreenSession>>.broadcast();
  final _sessions = <_Fake>[];
  Completer<SecondScreenSession>? _pending;
  SecondScreenRole? _pendingRole;
  String _pendingName = '';
  String _pendingPeer = '';
  SecondScreenSide _pendingSide = SecondScreenSide.right;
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
  Stream<List<SecondScreenSession>> get sessions =>
      Stream<List<SecondScreenSession>>.multi((output) {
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

  ClientAttempt<SecondScreenSession> _hold(
    SecondScreenRole role,
    String peer,
    String name,
    SecondScreenSide side,
  ) {
    final result = Completer<SecondScreenSession>();
    _pending = result;
    _pendingRole = role;
    _pendingPeer = peer;
    _pendingName = name;
    _pendingSide = side;
    return ClientAttempt(result.future, () async {
      cancelled++;
      if (!result.isCompleted) result.completeError(const KdError(KdErrorCode.cancelled));
    });
  }

  @override
  ClientAttempt<SecondScreenSession> useAsSecondScreen(
    CastTarget target, {
    SecondScreenSide side = SecondScreenSide.right,
    String? code,
  }) {
    used.add((target: target, side: side, code: code));
    return _hold(SecondScreenRole.host, target.id, target.name, side);
  }

  @override
  ClientAttempt<SecondScreenSession> becomeSecondScreen(
    ConnectRequest request, {
    SecondScreenSide side = SecondScreenSide.right,
  }) {
    became.add((request: request, side: side));
    _request = request;
    request.onStage?.call(SessionStateKind.connecting);
    return _hold(SecondScreenRole.display, request.peerId, request.peerId, side);
  }

  /// Tells the connection that is held that it has reached [stage].
  void stage(SessionStateKind stage) => _request?.onStage?.call(stage);

  /// Tells the connection that is held the security code to compare with the other computer.
  void sas(String code) => _request?.onSas?.call(code);

  _Fake? _waiting;

  /// The connection that is held shows up in the list as a second screen that waits for the
  /// other side to allow it, with [sas] to compare, the way the real thing does; [connect]
  /// then makes that one live.
  SecondScreenSession waitForApproval({String? sas}) {
    final id = 'fake-second-${++_sequence}';
    final fake = _Fake(
      id: id,
      role: _pendingRole ?? SecondScreenRole.host,
      peerId: _pendingPeer,
      peerName: _pendingName.isEmpty ? 'Studio Mac' : _pendingName,
      side: _pendingSide,
      width: 0,
      height: 0,
      viewer: null,
      onStop: _stop,
      onChange: _publish,
    )..sas = sas;
    fake.phase = SecondScreenPhase.waitingApproval;
    _sessions.add(fake);
    _waiting = fake;
    _publish();
    return fake.snapshot();
  }

  /// Answers the connection that is held: the second screen is up. For a screen this computer
  /// is, with a viewing session.
  SecondScreenSession connect({
    String? name,
    SecondScreenSide? side,
    int width = 2560,
    int height = 1440,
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
    final role = _pendingRole ?? SecondScreenRole.display;
    final id = 'fake-second-${++_sequence}';
    final peerName = name ?? (_pendingName.isEmpty ? 'Studio Mac' : _pendingName);
    final viewer = role == SecondScreenRole.display
        ? (MockRemoteSession(
            options: const MockOptions.test(),
            sessionId: id,
            peerId: _pendingPeer.isEmpty
                ? peerName.toLowerCase().replaceAll(' ', '-')
                : _pendingPeer,
            peerName: peerName,
          )..simulatePermissions({SessionPermission.view, SessionPermission.input}))
        : null;
    final fake = _Fake(
      id: id,
      role: role,
      peerId: _pendingPeer,
      peerName: peerName,
      side: side ?? _pendingSide,
      width: width,
      height: height,
      viewer: viewer,
      onStop: _stop,
      onChange: _publish,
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

  /// The side a screen was last moved to, by [SecondScreenSession.setSide].
  SecondScreenSide? sideOf(String id) => _sessions.where((s) => s.id == id).firstOrNull?.side;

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
    final viewer = fake.viewer;
    if (viewer != null) unawaited(viewer.close());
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
    required this.role,
    required this.peerId,
    required this.peerName,
    required this.side,
    required this.width,
    required this.height,
    required this.viewer,
    required this.onStop,
    required this.onChange,
  });

  final String id;
  final SecondScreenRole role;
  final String peerId;
  final String peerName;
  SecondScreenSide side;
  int width;
  int height;
  String? sas;
  int? refreshHz;
  final MockRemoteSession? viewer;
  final void Function(String) onStop;
  final void Function() onChange;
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
    role: role,
    peerId: viewer?.peerId ?? peerId,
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
    session: viewer,
    setSide: (s) async {
      side = s;
      onChange();
    },
    stop: () async => onStop(id),
  );
}

/// A mock client whose casting and second screens can be the test's own.
class FakeNearbyClient extends MockKubeDeskClient {
  FakeNearbyClient({this.fakeCast, this.fakeSecond, super.options});

  final FakeCast? fakeCast;
  final FakeSecondScreen? fakeSecond;

  @override
  CastApi get cast => fakeCast ?? super.cast;

  @override
  SecondScreenApi get secondScreen => fakeSecond ?? super.secondScreen;
}
