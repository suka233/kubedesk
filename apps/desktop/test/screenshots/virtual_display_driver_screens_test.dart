// Renders reference images of installing and removing the virtual display driver on Windows:
// the second screen card of the Nearby devices page for a computer that has no driver (one that
// can install it, one that is installing it, and a copy that has none to install), the
// explanation before the install, the install at work, the reasons it fails, the confirmation
// before a removal, and the row of Settings for the driver in each of its states. Each in both
// languages and both brightnesses. It only runs when KD_SHOT_DIR names a folder to write them
// to, and needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/nearby/second_screen_card.dart';
import 'package:kubedesk_desktop/features/settings/settings_host_security.dart';

import '../features/nearby/_nearby_env.dart';
import '../features/onboarding/_harness.dart' show TestEnv;
import '_shot_support.dart';

const _looks = [
  ('light-zh', Brightness.light, Locale('zh')),
  ('light-en', Brightness.light, Locale('en')),
  ('dark-zh', Brightness.dark, Locale('zh')),
  ('dark-en', Brightness.dark, Locale('en')),
];

/// A driver whose install is held until the picture of it at work is taken.
class _HeldDriver implements VirtualDisplayDriverApi {
  final _changes = StreamController<VirtualDisplayDriverState>.broadcast();
  VirtualDisplayDriverState _state = VirtualDisplayDriverState.notInstalled;
  final _pending = Completer<void>();

  @override
  VirtualDisplayDriverState get state => _state;

  @override
  Stream<VirtualDisplayDriverState> get stateChanges => Stream.multi((output) {
    final sub = _changes.stream.listen(output.add, onDone: output.close);
    output.add(_state);
    output.onCancel = sub.cancel;
  });

  @override
  Future<void> install() {
    _state = VirtualDisplayDriverState.busy;
    _changes.add(_state);
    return _pending.future;
  }

  @override
  Future<void> remove() => Future<void>.value();
}

Future<void> _shot(WidgetTester tester, String name) async {
  await tester.pump(const Duration(milliseconds: 400));
  await saveShot(tester, 'desktop-vdd-$name');
}

void main() {
  setUpAll(loadShotFonts);

  for (final (look, brightness, locale) in _looks) {
    /// The card in a page-like frame, on a Windows computer whose driver is [state] and whose
    /// second screens say that the driver is missing.
    Future<MockKubeDeskClient> pumpCard(
      WidgetTester tester, {
      VirtualDisplayDriverState state = VirtualDisplayDriverState.notInstalled,
      VirtualDisplayDriverApi? driver,
      Size size = const Size(1180, 520),
      bool wide = true,
    }) async {
      final env = await NearbyEnv.create(
        tester,
        fake: false,
        options: const MockOptions.test(platform: DevicePlatform.windows),
      );
      shotSize(tester, size);
      await tester.pumpWidget(
        shotApp(
          Padding(
            padding: const EdgeInsets.all(24),
            child: Align(
              alignment: Alignment.topCenter,
              child: SingleChildScrollView(
                child: SecondScreenFeatureCard(driver: driver, wide: wide),
              ),
            ),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      // The support says the driver is missing; while it is being installed it still does.
      env.client.mockVirtualDisplayDriver.simulateState(VirtualDisplayDriverState.notInstalled);
      env.client.mockVirtualDisplayDriver.simulateState(state);
      if (state == VirtualDisplayDriverState.unavailable) {
        env.client.mockSecondScreen.simulateHostSupport('noDriver');
      }
      await flush(tester);
      return env.client;
    }

    Future<void> pressInstall(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('second-install-driver')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('the card of a computer that can install the driver ($look)', (tester) async {
      await pumpCard(tester);
      await _shot(tester, 'card-not-installed-$look');
    }, skip: !canShoot);

    testWidgets('the card on a narrow window ($look)', (tester) async {
      await pumpCard(tester, size: const Size(520, 760), wide: false);
      await _shot(tester, 'card-narrow-$look');
    }, skip: !canShoot);

    testWidgets('the card while the driver is being installed ($look)', (tester) async {
      await pumpCard(tester, state: VirtualDisplayDriverState.busy);
      await _shot(tester, 'card-installing-$look');
    }, skip: !canShoot);

    testWidgets('the card of a copy that has no driver to install ($look)', (tester) async {
      await pumpCard(tester, state: VirtualDisplayDriverState.unavailable);
      await _shot(tester, 'card-unavailable-$look');
    }, skip: !canShoot);

    testWidgets('the explanation before installing ($look)', (tester) async {
      await pumpCard(tester, size: const Size(1180, 760));
      await pressInstall(tester);
      await _shot(tester, 'dialog-install-$look');
    }, skip: !canShoot);

    testWidgets('the explanation in a narrow window ($look)', (tester) async {
      await pumpCard(tester, size: const Size(420, 820), wide: false);
      await pressInstall(tester);
      await _shot(tester, 'dialog-install-narrow-$look');
    }, skip: !canShoot);

    testWidgets('the install at work, waiting for Windows ($look)', (tester) async {
      await pumpCard(tester, driver: _HeldDriver(), size: const Size(1180, 760));
      await pressInstall(tester);
      await tester.tap(find.byKey(const ValueKey('vdd-confirm')));
      await tester.pump();
      await _shot(tester, 'dialog-working-$look');
    }, skip: !canShoot);

    for (final (name, code) in [
      ('cert-denied', KdErrorCode.virtualDisplayCertificateDenied),
      ('install-failed', KdErrorCode.virtualDisplayInstallFailed),
    ]) {
      testWidgets('the install that failed: $name ($look)', (tester) async {
        final client = await pumpCard(tester, size: const Size(1180, 760));
        client.mockVirtualDisplayDriver.simulateFailure(code);
        await pressInstall(tester);
        await tester.tap(find.byKey(const ValueKey('vdd-confirm')));
        await flush(tester);
        await _shot(tester, 'dialog-$name-$look');
      }, skip: !canShoot);
    }

    testWidgets('the card after the install worked ($look)', (tester) async {
      await pumpCard(tester, size: const Size(1180, 760));
      await pressInstall(tester);
      await tester.tap(find.byKey(const ValueKey('vdd-confirm')));
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await _shot(tester, 'card-installed-$look');
    }, skip: !canShoot);

    /// The host security section of Settings, scrolled to the end, with the driver [state].
    Future<MockKubeDeskClient> pumpSettings(
      WidgetTester tester,
      VirtualDisplayDriverState state, {
      Size size = const Size(820, 520),
    }) async {
      final env = await TestEnv.create(
        platform: DevicePlatform.windows,
        initial: const AppSettings(serverAddress: 'https://example.com'),
      );
      env.client.mockVirtualDisplayDriver.simulateState(state);
      shotSize(tester, size);
      await tester.pumpWidget(
        shotApp(
          const SingleChildScrollView(padding: EdgeInsets.all(24), child: HostSecuritySection()),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -4000));
      await tester.pumpAndSettle();
      return env.client;
    }

    for (final (name, state) in [
      ('not-installed', VirtualDisplayDriverState.notInstalled),
      ('installed', VirtualDisplayDriverState.installed),
      ('unavailable', VirtualDisplayDriverState.unavailable),
    ]) {
      testWidgets(
        'the row in Settings: $name ($look)',
        (tester) async {
          await pumpSettings(tester, state);
          await saveShot(tester, 'desktop-vdd-settings-$name-$look');
        },
        skip: !canShoot,
        variant: TargetPlatformVariant.only(TargetPlatform.windows),
      );
    }

    testWidgets(
      'the row in Settings in a narrow window ($look)',
      (tester) async {
        await pumpSettings(
          tester,
          VirtualDisplayDriverState.installed,
          size: const Size(440, 600),
        );
        await saveShot(tester, 'desktop-vdd-settings-narrow-$look');
      },
      skip: !canShoot,
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );

    testWidgets(
      'the confirmation before removing ($look)',
      (tester) async {
        await pumpSettings(tester, VirtualDisplayDriverState.installed, size: const Size(820, 640));
        await tester.tap(find.byKey(const ValueKey('settings-vdd-remove')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await _shot(tester, 'dialog-remove-$look');
      },
      skip: !canShoot,
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );

    testWidgets(
      'the removal that failed ($look)',
      (tester) async {
        final client = await pumpSettings(
          tester,
          VirtualDisplayDriverState.installed,
          size: const Size(820, 640),
        );
        client.mockVirtualDisplayDriver.simulateFailure(KdErrorCode.virtualDisplayRemoveFailed);
        await tester.tap(find.byKey(const ValueKey('settings-vdd-remove')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.byKey(const ValueKey('vdd-confirm')));
        await flush(tester);
        await _shot(tester, 'dialog-remove-failed-$look');
      },
      skip: !canShoot,
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );
  }
}
