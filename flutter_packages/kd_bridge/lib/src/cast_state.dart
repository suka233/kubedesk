import 'dart:async';

import 'api/cast.dart';
import 'api/errors.dart';
import 'api/models.dart';

Stream<T> castSnapshots<T>(T Function() current, Stream<T> changes) => Stream<T>.multi((output) {
  final subscription = changes.listen(output.add, onDone: output.close, onError: output.addError);
  output.add(current());
  output.onCancel = subscription.cancel;
});

class CastSendingController implements CastSending {
  CastSendingController(this.id, this.target, this.source, this._stop);

  @override
  final String id;
  @override
  final CastTarget target;
  @override
  final CastSource source;
  final Future<void> Function() _stop;
  final _changes = StreamController<CastSendingState>.broadcast();
  CastSendingState _current = const CastSendingState(CastSendingPhase.connecting);

  @override
  CastScreen? receiverScreen;
  @override
  CastSendingState get currentState => _current;
  @override
  Stream<CastSendingState> get state => castSnapshots(() => _current, _changes.stream);

  void update(CastSendingPhase phase, {String? reason, String? sas}) {
    if (_current.phase == CastSendingPhase.ended) return;
    if (phase != CastSendingPhase.waitingApproval) sas = null;
    if (_current.phase == phase && _current.sas == sas) return;
    _current = CastSendingState(phase, reason: reason, sas: sas);
    _changes.add(_current);
    if (phase == CastSendingPhase.ended) unawaited(_changes.close());
  }

  @override
  Future<void> stop() => _current.phase == CastSendingPhase.ended ? Future.value() : _stop();
}

class CastApproval implements CastOffer {
  CastApproval({
    required this.fromId,
    required this.fromName,
    required this.sourceName,
    required this.withAudio,
    required this.allowControl,
    required this.replacesCurrent,
    required this.fingerprint,
    required this.sas,
    required this.firstContact,
    required this.expiresAt,
    required this.decide,
  });

  @override
  final String fromId;
  @override
  final String fromName;
  @override
  final String sourceName;
  @override
  final bool withAudio;
  @override
  final bool allowControl;
  @override
  final bool replacesCurrent;
  @override
  final String fingerprint;
  @override
  final String sas;
  @override
  final bool firstContact;
  @override
  final DateTime expiresAt;
  final Future<void> Function(bool) decide;
  final _closed = Completer<void>();

  @override
  String get controllerId => fromId;
  @override
  String get controllerName => fromName;
  @override
  Set<Permission> get requestedPermissions => const {Permission.view};
  @override
  Future<void> get closed => _closed.future;
  @override
  Future<void> approve(Set<Permission> granted) =>
      granted.contains(Permission.view) ? accept() : reject();
  @override
  Future<void> accept() => _answer(true);
  @override
  Future<void> reject() => _answer(false);

  Future<void> _answer(bool accept) async {
    if (_closed.isCompleted) {
      if (accept) throw const KdError(KdErrorCode.castCodeExpired);
      return;
    }
    await decide(accept);
    finish();
  }

  void finish() {
    if (!_closed.isCompleted) _closed.complete();
  }
}
