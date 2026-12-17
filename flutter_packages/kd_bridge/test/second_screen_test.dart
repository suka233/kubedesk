import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  const target = CastTarget(
    id: 'display',
    name: 'Display',
    platform: 'macos',
    reach: CastReach.lan,
    acceptsCasts: true,
    trusted: false,
  );

  test('host session tracks approval, placement, recovery and closure', () async {
    final api = MockSecondScreen(const MockOptions(stepDelay: Duration(milliseconds: 1)));
    addTearDown(api.dispose);
    final phases = <SecondScreenPhase>[];
    final codes = <String>[];
    final live = Completer<void>();
    final reconnecting = Completer<void>();
    final subscription = api.sessions.listen((sessions) {
      if (sessions.isEmpty) return;
      final phase = sessions.single.currentPhase;
      if (phase == SecondScreenPhase.waitingApproval) {
        codes.add(sessions.single.sas!);
      } else {
        expect(sessions.single.sas, isNull);
      }
      phases.add(phase);
      if (phase == SecondScreenPhase.live && !live.isCompleted) live.complete();
      if (phase == SecondScreenPhase.reconnecting && !reconnecting.isCompleted) {
        reconnecting.complete();
      }
    });
    addTearDown(subscription.cancel);
    final session = await api.useAsSecondScreen(target, side: SecondScreenSide.top).result;
    expect(session.role, SecondScreenRole.host);
    expect(session.session, isNull);
    expect(session.sas, isNull);
    await live.future;
    expect(
      phases,
      containsAllInOrder([
        SecondScreenPhase.connecting,
        SecondScreenPhase.waitingApproval,
        SecondScreenPhase.live,
      ]),
    );
    await session.setSide(SecondScreenSide.left);
    expect((await api.sessions.first).single.side, SecondScreenSide.left);
    await api.simulateReconnect(session.id);
    await reconnecting.future;
    expect(phases, contains(SecondScreenPhase.reconnecting));
    final ended = session.phase.firstWhere((phase) => phase == SecondScreenPhase.ended);
    await session.stop();
    await ended;
    expect(await api.sessions.first, isEmpty);

    final resumed = await api.useAsSecondScreen(target).result;
    expect(resumed.side, SecondScreenSide.left);
    expect(codes, hasLength(2));
    expect(codes, everyElement(matches(RegExp(r'^\d{6}$'))));
    expect(codes.first, isNot(codes.last));
    await resumed.stop();
    final right = await api.useAsSecondScreen(target, side: SecondScreenSide.right).result;
    expect(right.side, SecondScreenSide.right);
  });

  test('display session has a viewer with only video and input', () async {
    final api = MockSecondScreen(const MockOptions(stepDelay: Duration.zero));
    addTearDown(api.dispose);
    final display = await api.becomeSecondScreen(const ConnectRequest(peerId: 'host')).result;
    expect(display.role, SecondScreenRole.display);
    expect((display.session! as MockRemoteSession).grantedPermissions, {
      SessionPermission.view,
      SessionPermission.input,
    });
    await expectLater(
      display.setSide(SecondScreenSide.left),
      throwsA(
        isA<KdError>().having((error) => error.code, 'code', KdErrorCode.secondScreenRejected),
      ),
    );
    await display.updateScreen(
      screen: const CastScreen(
        pixelWidth: 1080,
        pixelHeight: 1920,
        scale: 2,
        refreshHz: 120,
        platform: 'ios',
        touch: true,
      ),
    );
    expect((await api.sessions.first).single.pixelHeight, 1920);
    expect((await api.sessions.first).single.refreshHz, 120);
    await display.session!.close();
    await api.sessions.firstWhere((sessions) => sessions.isEmpty);
  });

  test('support and startup failures preserve their reasons', () async {
    final api = MockSecondScreen(const MockOptions(stepDelay: Duration.zero));
    addTearDown(api.dispose);
    for (final entry in {
      'noDriver': KdErrorCode.secondScreenNoDriver,
      'osTooOld': KdErrorCode.secondScreenUnsupported,
      'disabledInSettings': KdErrorCode.secondScreenDisabled,
      'unsupportedPlatform': KdErrorCode.secondScreenUnsupported,
      'policyDenied': KdErrorCode.secondScreenPolicyDenied,
    }.entries) {
      api.simulateHostSupport(entry.key);
      expect((await api.hostSupportChanges.first).reason, entry.key);
      await expectLater(
        api.useAsSecondScreen(target).result,
        throwsA(isA<KdError>().having((error) => error.code, 'code', entry.value)),
      );
    }
    api.simulateHostSupport(null);
    api.rejectNext(KdErrorCode.secondScreenBusy);
    await expectLater(
      api.useAsSecondScreen(target).result,
      throwsA(isA<KdError>().having((error) => error.code, 'code', KdErrorCode.secondScreenBusy)),
    );
  });

  test('turning off the companion keeps its parent alive and parent close stops it', () async {
    const options = MockOptions(stepDelay: Duration.zero);
    final api = MockSecondScreen(options);
    addTearDown(api.dispose);
    final parent = MockRemoteSession(
      options: options,
      sessionId: 'parent',
      peerId: 'display',
      peerName: 'Display',
      peerPlatform: DevicePlatform.macos,
    )..configureSecondScreen(api);
    expect(parent.peerCanBeSecondScreen, isTrue);
    await parent.setPeerAlsoSecondScreen(true, side: SecondScreenSide.bottom);
    expect(await parent.peerSecondScreenChanges.first, isTrue);
    expect((await api.sessions.first).single.side, SecondScreenSide.bottom);
    await parent.setPeerAlsoSecondScreen(false);
    expect(await parent.peerSecondScreenChanges.first, isFalse);
    expect(parent.currentState.isClosed, isFalse);
    await parent.setPeerAlsoSecondScreen(true);
    await parent.close();
    await api.sessions.firstWhere((sessions) => sessions.isEmpty);
  });
}
