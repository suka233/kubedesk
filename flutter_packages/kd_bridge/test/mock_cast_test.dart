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
    expect(await incoming.firstFrame, isTrue);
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
    final current = cast.currentSending.single;
    final observed = (await active).single;
    expect(observed, same(current));
    expect(observed.currentState.phase, CastSendingPhase.connecting);
    final waiting = observed.state.firstWhere(
      (state) => state.phase == CastSendingPhase.waitingApproval,
    );
    final sas = (await waiting).sas;
    expect(sas, matches(RegExp(r'^\d{6}$')));
    expect(await attempt.result, same(observed));
    expect(observed.currentState.phase, CastSendingPhase.live);
    expect(observed.currentState.sas, isNull);
    expect(observed.receiverScreen?.refreshHz, 60);
    await observed.stop();
    expect(observed.currentState.phase, CastSendingPhase.ended);
    expect(observed.currentState.endReason, CastEndReason.localStop);
    expect(cast.currentSending, isEmpty);

    final retry = cast.startCast(target, options);
    final approval = await cast.currentSending.single.state.firstWhere(
      (state) => state.phase == CastSendingPhase.waitingApproval,
    );
    expect(approval.sas, isNot(sas));
    final next = await retry.result;
    client.mockCast.simulateSendingEnded(next.id, reason: 'replaced');
    expect(next.currentState.endReason, CastEndReason.replaced);
    expect(await cast.sending.first, isEmpty);
  });

  test('iOS prepares both destinations and waits for the system broadcast', () async {
    final client = MockKubeDeskClient(options: const MockOptions(platform: DevicePlatform.ios));
    addTearDown(client.dispose);
    final cast = client.cast;
    final sources = await cast.sources();
    expect(sources.single.kind, CastSourceKind.display);
    final target = (await cast.targets.first).firstWhere((target) => target.acceptsCasts);
    final options = CastOptions(source: sources.single);
    final prepared = await cast.startCast(target, options, code: '123456').result;
    expect(prepared.currentState.phase, CastSendingPhase.waitingBroadcast);
    expect(prepared.receiverScreen, isNull);
    await expectLater(
      cast.startCast(target, options).result,
      throwsA(isA<KdError>().having((error) => error.code, 'code', KdErrorCode.castBusy)),
    );
    await prepared.stop();
    client.mockCast.simulateBroadcastStart(prepared.id);
    expect(prepared.currentState.phase, CastSendingPhase.ended);

    final scanned = await cast
        .startCastFromQr('kubedesk://cast?id=${target.id}&code=123456', options)
        .result;
    expect(scanned.currentState.phase, CastSendingPhase.waitingBroadcast);
    final live = scanned.state.firstWhere((state) => state.phase == CastSendingPhase.live);
    client.mockCast.simulateBroadcastStart(scanned.id);
    expect((await live).sas, isNull);
    expect(scanned.receiverScreen, isNotNull);
  });

  test('mock can reproduce every cast failure code', () async {
    final client = MockKubeDeskClient();
    addTearDown(client.dispose);
    final cast = client.cast;
    final options = CastOptions(source: (await cast.sources()).first);
    const codes = {
      KdErrorCode.castCodeWrong: CastEndReason.codeWrong,
      KdErrorCode.castCodeExpired: CastEndReason.codeExpired,
      KdErrorCode.castRejected: CastEndReason.rejected,
      KdErrorCode.castBusy: CastEndReason.busy,
      KdErrorCode.castReceiveDisabled: CastEndReason.receiveDisabled,
      KdErrorCode.castUnsupported: CastEndReason.unsupported,
      KdErrorCode.castPolicyDenied: CastEndReason.policyDenied,
      KdErrorCode.castUnreachable: CastEndReason.unreachable,
      KdErrorCode.nearAppClosed: CastEndReason.appClosed,
    };
    await Future.wait([
      for (final code in codes.keys)
        () async {
          final attempt = cast.startCast(
            CastTarget(
              id: code,
              name: code,
              platform: 'macos',
              reach: CastReach.server,
              acceptsCasts: false,
              trusted: true,
            ),
            options,
          );
          final sending = cast.currentSending.last;
          await expectLater(
            attempt.result,
            throwsA(isA<KdError>().having((error) => error.code, 'code', code)),
          );
          expect(sending.currentState.reason, code);
          expect(sending.currentState.endReason, codes[code]);
        }(),
    ]);
  });

  test('cast end reasons preserve the reported outcome', () {
    const reasons = {
      'normal': CastEndReason.remoteStop,
      'auth_failed': CastEndReason.authenticationFailed,
      KdErrorCode.network: CastEndReason.network,
      KdErrorCode.castCodeWrong: CastEndReason.codeWrong,
      KdErrorCode.castCodeExpired: CastEndReason.codeExpired,
      KdErrorCode.castRejected: CastEndReason.rejected,
    };
    for (final entry in reasons.entries) {
      expect(CastSendingState(CastSendingPhase.ended, reason: entry.key).endReason, entry.value);
    }
  });
}
