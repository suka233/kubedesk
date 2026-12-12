import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  const request = ConnectRequest(peerId: 'example-mac');

  testWidgets('game FPS follows the view, clamps it, and restores quality', (tester) async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    final session = await client.connect(request);
    const original = QualityPreset.custom(fps: 24, kbps: 2000);
    await session.setQuality(original);
    expect(session.gameMode.value.supported, isTrue);
    expect(session.gameMode.value.relativeMouseSupported, isTrue);
    expect(session.gameModeInputHandle, isNull);

    final changes = <bool>[];
    void onChange() => changes.add(session.gameMode.value.enabled);
    session.gameMode.addListener(onChange);
    for (final (refreshRate, fps) in [(144.0, 120), (20.0, 30), (0.0, 60), (59.94, 60)]) {
      tester.view.display.refreshRate = refreshRate;
      await session.setGameMode(true, view: tester.view);
      expect(session.gameMode.value.targetFps, fps);
      expect(session.currentStats.fps, fps.toDouble());
      expect(session.gameMode.value.maxBitrateKbps, greaterThan(0));
    }
    await session.setGameMode(false);
    expect(changes, [true, true, true, true, false]);
    expect(session.quality, original);
    expect(session.currentStats.fps, 24);
    expect(session.currentStats.bitrateKbps, 2000);
    session.gameMode.removeListener(onChange);
  });

  test('mobile game controls expose an explicit unsupported error', () async {
    final client = MockKubeDeskClient(
      options: const MockOptions.test(platform: DevicePlatform.android),
    );
    addTearDown(client.dispose);
    final session = await client.connect(request);
    expect(session.gameMode.value.supported, isFalse);
    await expectLater(
      session.setGameMode(true),
      throwsA(isA<KdError>().having((error) => error.code, 'code', 'game_mode_unsupported')),
    );
  });
}
