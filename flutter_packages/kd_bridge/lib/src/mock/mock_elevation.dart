import 'dart:async';

import '../api/elevation.dart';
import '../api/errors.dart';
import '../api/models.dart';
import 'mock_options.dart';

String? elevationFailure(MockElevationOutcome outcome) => switch (outcome) {
  MockElevationOutcome.uacCancelled => 'uac_cancelled',
  MockElevationOutcome.uacTimeout => 'uac_timeout',
  MockElevationOutcome.failed => 'service_start_failed',
  _ => null,
};

/// Local portable host simulation, driven by the same request identifier as native.
mixin MockHostElevation implements WindowsElevationAccess {
  MockOptions get options;
  bool get mockPortableElevation;

  final _changes = StreamController<ElevationState>.broadcast();
  ElevationState? _state;
  int _requestId = 0;
  Timer? _expiry;

  ElevationState get _idle => mockPortableElevation && options.platform == DevicePlatform.windows
      ? const ElevationState(ElevationPhase.available, portable: true)
      : const ElevationState(ElevationPhase.unavailable);

  @override
  ElevationState get hostElevationState => _state ?? _idle;

  @override
  Stream<ElevationState> get hostElevationChanges => _changes.stream;

  void _publish(ElevationState? state) {
    _state = state;
    if (!_changes.isClosed) _changes.add(hostElevationState);
  }

  /// Simulates an authenticated controller asking this mock host to elevate.
  ElevationRequest simulateElevationRequest({
    String peerId = '123456789',
    String peerName = 'Remote computer',
    String fingerprint = '0123-4567',
    Duration timeout = const Duration(seconds: 30),
  }) {
    if (hostElevationState.phase != ElevationPhase.available) {
      throw const KdError(
        'unavailable',
        'Portable administrator mode is unavailable',
      );
    }
    final request = ElevationRequest(
      id: (++_requestId).toString(),
      peerId: peerId,
      peerName: peerName,
      fingerprint: fingerprint,
      expiresAt: DateTime.now().add(timeout),
    );
    _publish(
      ElevationState(
        ElevationPhase.waitingApproval,
        portable: true,
        request: request,
      ),
    );
    if (options.animate) {
      _expiry = Timer(timeout, () => _publish(null));
    }
    return request;
  }

  @override
  Future<void> answerElevation(String requestId, {required bool allow}) async {
    final request = hostElevationState.request;
    if (request != null && !DateTime.now().isBefore(request.expiresAt)) {
      _expiry?.cancel();
      _publish(null);
    }
    if (request == null || request.id != requestId || hostElevationState.request == null) {
      throw const KdError('closed', 'Administrator mode request has ended');
    }
    _expiry?.cancel();
    if (!allow) {
      _publish(null);
      return;
    }
    _publish(const ElevationState(ElevationPhase.elevating, portable: true));
    await mockWait(options.stepDelay);
    if (hostElevationState.phase != ElevationPhase.elevating || request.id != '$_requestId') {
      return;
    }
    final reason = elevationFailure(options.elevationOutcome);
    if (reason != null) {
      _publish(
        ElevationState(ElevationPhase.failed, portable: true, reason: reason),
      );
      _publish(null);
    } else {
      _publish(
        const ElevationState(ElevationPhase.administrator, portable: true),
      );
    }
  }

  @override
  Future<void> endElevation() async {
    _expiry?.cancel();
    _publish(null);
  }

  void disposeElevation() {
    _expiry?.cancel();
    _state = null;
    unawaited(_changes.close());
  }
}
