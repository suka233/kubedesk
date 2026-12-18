import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

Matcher errorCode(String code) => isA<KdError>().having((error) => error.code, 'code', code);

void main() {
  late MockKubeDeskClient client;
  late MockVirtualDisplayDriver driver;

  setUp(() {
    client = MockKubeDeskClient(options: const MockOptions.test(platform: DevicePlatform.windows));
    addTearDown(client.dispose);
    driver = client.mockVirtualDisplayDriver;
  });

  test('an unchanged mock retains its second-screen support', () async {
    expect(client.secondScreen.hostSupport.supported, isTrue);
    expect(await driver.stateChanges.first, VirtualDisplayDriverState.unavailable);
    await expectLater(driver.install(), throwsA(errorCode(KdErrorCode.virtualDisplayUnavailable)));
  });

  test('install and removal update driver state and second-screen support together', () async {
    driver.simulateState(VirtualDisplayDriverState.notInstalled);
    expect(client.secondScreen.hostSupport.reason, 'noDriver');
    final changes = driver.stateChanges.take(5).toList();
    final installing = driver.install();
    expect(driver.state, VirtualDisplayDriverState.busy);
    await expectLater(driver.remove(), throwsA(errorCode('busy')));
    await installing;
    expect(client.secondScreen.hostSupport.supported, isTrue);
    await driver.remove();
    expect(client.secondScreen.hostSupport.reason, 'noDriver');
    expect(await changes, [
      VirtualDisplayDriverState.notInstalled,
      VirtualDisplayDriverState.busy,
      VirtualDisplayDriverState.installed,
      VirtualDisplayDriverState.busy,
      VirtualDisplayDriverState.notInstalled,
    ]);
  });

  test('cancelled elevation and setup failures preserve the prior state', () async {
    driver.simulateState(VirtualDisplayDriverState.notInstalled);
    for (final code in [
      KdErrorCode.cancelled,
      KdErrorCode.virtualDisplayCertificateDenied,
      KdErrorCode.virtualDisplayInstallFailed,
    ]) {
      driver.simulateFailure(code);
      await expectLater(driver.install(), throwsA(errorCode(code)));
      expect(driver.state, VirtualDisplayDriverState.notInstalled);
      expect(client.secondScreen.hostSupport.reason, 'noDriver');
    }
    await driver.install();
    driver.simulateFailure(KdErrorCode.virtualDisplayRemoveFailed);
    await expectLater(driver.remove(), throwsA(errorCode(KdErrorCode.virtualDisplayRemoveFailed)));
    expect(driver.state, VirtualDisplayDriverState.installed);
    expect(client.secondScreen.hostSupport.supported, isTrue);
  });
}
