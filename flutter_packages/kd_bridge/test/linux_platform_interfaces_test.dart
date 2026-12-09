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

  group('the mock of a Linux desktop with the background service', () {
    test('reports the service, and whether this sign-in may only look', () async {
      final running = MockLinuxServiceMaintenance(autoCheckForUpdates: false);
      expect(running.hostServiceSupported, isTrue);
      var status = await running.hostServiceStatus();
      expect(status.enabled, isTrue);
      expect(status.readOnly, isFalse);

      final readOnly = MockLinuxServiceMaintenance(
        running: false,
        readOnly: true,
        autoCheckForUpdates: false,
      );
      status = await readOnly.hostServiceStatus();
      expect(status.enabled, isFalse);
      expect(status.readOnly, isTrue);
      // The status of any other maintenance is not read-only.
      expect((await MockDesktopMaintenance().hostServiceStatus()).readOnly, isFalse);
    });

    test('leaves starting and removing the service to systemd', () async {
      final maintenance = MockLinuxServiceMaintenance(autoCheckForUpdates: false);
      for (final call in [
        () => maintenance.setHostServiceEnabled(false),
        maintenance.uninstallHostService,
        maintenance.openLoginSettings,
        () => maintenance.openHelperSettings(SystemPermission.screenRecording),
      ]) {
        await expectLater(
          call(),
          throwsA(isA<KdError>().having((e) => e.code, 'code', 'unsupported')),
        );
      }
    });

    test('the unattended state follows the service', () async {
      Future<UnattendedStatus> statusOf({
        MockDesktopMaintenance? maintenance,
        HostBackend backend = HostBackend.app,
      }) async {
        final client = MockKubeDeskClient(
          options: const MockOptions.test(platform: DevicePlatform.linux),
          maintenance: maintenance,
        )..setHostBackend(backend);
        return client.unattendedStatus();
      }

      final none = await statusOf();
      expect(none.backgroundAvailable, isFalse);
      expect(none.backgroundEnabled, isFalse);

      final stopped = await statusOf(
        maintenance: MockLinuxServiceMaintenance(running: false, autoCheckForUpdates: false),
      );
      expect(stopped.backgroundAvailable, isTrue);
      expect(stopped.backgroundEnabled, isFalse);

      final running = await statusOf(
        maintenance: MockLinuxServiceMaintenance(autoCheckForUpdates: false),
        backend: HostBackend.service,
      );
      expect(running.backgroundAvailable, isTrue);
      expect(running.backgroundEnabled, isTrue);
    });
  });
}
