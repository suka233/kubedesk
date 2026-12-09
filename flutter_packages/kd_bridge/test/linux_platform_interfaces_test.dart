import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  test('clients without the interface support hosting fully', () {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    expect(client.hostSupport.level, HostSupportLevel.supported);
    expect(client.hostSupport.canHost, isTrue);
  });

  test('the mock reports the configured hosting support', () {
    const wayland = HostPlatformSupport(
      level: HostSupportLevel.unavailable,
      reason: HostUnavailableReason.portalUnavailable,
      sessionType: 'wayland',
    );
    final client = MockKubeDeskClient(
      options: const MockOptions.test(
        platform: DevicePlatform.linux,
        hostPlatformSupport: wayland,
      ),
    );
    expect(client.hostSupport.canHost, isFalse);
    expect(client.hostSupport.reason, HostUnavailableReason.portalUnavailable);
  });

  test(
    'portal hosting support carries consent and view-only access through the mock',
    () {
      final support = HostPlatformSupport.fromJson({
        'level': 'experimental',
        'sessionType': 'wayland',
        'backend': 'portal',
        'consent': 'eachTime',
        'viewOnly': true,
      });
      final client = MockKubeDeskClient(
        options: MockOptions.test(
          platform: DevicePlatform.linux,
          hostPlatformSupport: support,
        ),
      );
      expect(client.hostSupport.canHost, isTrue);
      expect(client.hostSupport.backend, HostCaptureBackend.portal);
      expect(client.hostSupport.consent, HostConsent.eachTime);
      expect(client.hostSupport.viewOnly, isTrue);
    },
  );

  test('hosting defaults work with an older native bridge', () {
    final support = HostPlatformSupport.fromJson({
      'level': 'experimental',
      'sessionType': 'x11',
    });
    expect(support.consent, HostConsent.none);
    expect(support.viewOnly, isFalse);
    expect(support.backend, isNull);
  });

  test('manual update downloads end at the available phase', () async {
    final maintenance = MockManualUpdateMaintenance()..start();
    expect(maintenance.manualUpdateDownload, isNotNull);
    expect(maintenance.updateDownloadUrl, isEmpty);
    await maintenance.checkForUpdates();
    expect(maintenance.currentUpdate.phase, UpdatePhase.available);
    expect(maintenance.currentUpdate.version, '0.1.5');
    expect(maintenance.updateDownloadUrl, endsWith('.deb'));
    await maintenance.openUpdateDownload();
    expect(maintenance.opened, 1);
    expect(MockDesktopMaintenance().manualUpdateDownload, isNull);
  });
}
