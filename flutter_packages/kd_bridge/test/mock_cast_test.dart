import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  test('mock casts reach both approval streams and use a viewing session', () async {
    final client = MockKubeDeskClient();
    addTearDown(client.dispose);
    final cast = client.cast;
    await cast.setReceiving(true);
    final initialCode = cast.currentReceiverState.code;
    expect(initialCode, matches(RegExp(r'^\d{6}$')));
    final offers = cast.offers.first;
    final requests = client.incomingRequests.first;
    await Future.wait([offers, requests]).then((values) async {
      expect(values[0], same(values[1]));
      await (values[0] as CastOffer).accept();
    });
    final incoming = cast.currentReceiverState.current!;
    expect(incoming.session.sessionId, incoming.sessionId);
    expect(incoming.controlAllowed, isFalse);
    expect(cast.currentReceiverState.code, isNot(initialCode));
    await incoming.stop();
    expect(cast.currentReceiverState.current, isNull);
  });

  test('mock outgoing states cover waiting, live and per-cast stop', () async {
    final client = MockKubeDeskClient();
    addTearDown(client.dispose);
    final cast = client.cast;
    final target = (await cast.targets.first).firstWhere(
      (target) => !target.trusted && target.acceptsCasts,
    );
    final options = CastOptions(source: (await cast.sources()).first);
    final active = cast.sending.firstWhere((items) => items.isNotEmpty);
    final attempt = cast.startCast(target, options);
    final observed = (await active).single;
    expect(observed.currentState.phase, CastSendingPhase.connecting);
    final waiting = observed.state.firstWhere(
      (state) => state.phase == CastSendingPhase.waitingApproval,
    );
    await waiting;
    expect(await attempt.result, same(observed));
    expect(observed.currentState.phase, CastSendingPhase.live);
    expect(observed.receiverScreen?.refreshHz, 60);
    await observed.stop();
    expect(observed.currentState.phase, CastSendingPhase.ended);
  });

  test('mock can reproduce every cast failure code', () async {
    final client = MockKubeDeskClient();
    addTearDown(client.dispose);
    final cast = client.cast;
    final options = CastOptions(source: (await cast.sources()).first);
    await Future.wait([
      for (final code in [
        KdErrorCode.castCodeWrong,
        KdErrorCode.castCodeExpired,
        KdErrorCode.castRejected,
        KdErrorCode.castBusy,
        KdErrorCode.castUnsupported,
        KdErrorCode.castPolicyDenied,
        KdErrorCode.castUnreachable,
      ])
        expectLater(
          cast
              .startCast(
                CastTarget(
                  id: code,
                  name: code,
                  platform: 'macos',
                  reach: CastReach.server,
                  acceptsCasts: false,
                  trusted: true,
                ),
                options,
              )
              .result,
          throwsA(isA<KdError>().having((error) => error.code, 'code', code)),
        ),
    ]);
  });
}
