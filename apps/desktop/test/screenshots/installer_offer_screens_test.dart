// Renders reference images of the question that an opened installer raises: the dialog for a newer
// and an older version, the quiet notice for the same version, the dialog while it works and after
// it was refused, and the notices about how the last install ended. Each over the home page, in
// both languages and both brightnesses. Only runs when KD_SHOT_DIR names a folder to write them to
// (see _shot_support.dart).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/brand.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/install/installer_offer_host.dart';

import '../features/home/_harness.dart' show SpyClient, createEnv;
import '../features/install/_fake_installer_offers.dart';
import '_shot_support.dart';

const _zhLight = ('zh-light', Brightness.light, Locale('zh'));
const _enDark = ('en-dark', Brightness.dark, Locale('en'));
const _zhDark = ('zh-dark', Brightness.dark, Locale('zh'));
const _enLight = ('en-light', Brightness.light, Locale('en'));

const _newerFile = 'KubeDesk-0.1.6-x64-setup.exe';

void main() {
  setUpAll(loadShotFonts);

  late String savedName;
  setUp(() {
    savedName = Brand.productName;
    Brand.productName = 'KubeDesk';
  });
  tearDown(() => Brand.productName = savedName);

  /// The home page under the host, at [size]; [prepare] says what the installer did.
  Future<FakeInstallerOffers> window(
    WidgetTester tester,
    (String, Brightness, Locale) look, {
    InstallerOffer? offer,
    InstallOutcome? outcome,
    Size size = const Size(720, 640),
  }) async {
    final offers = FakeInstallerOffers(offer: offer, outcome: outcome);
    addTearDown(offers.dispose);
    await createEnv(
      tester,
      createClient: (options) => SpyClient(
        options: MockOptions.test(
          platform: DevicePlatform.windows,
          initialSettings: options.initialSettings,
        ),
        maintenance: offers,
      ),
    );
    shotSize(tester, size);
    await tester.pumpWidget(
      shotApp(
        const Column(
          children: [
            InstallerOfferHost(),
            Expanded(child: HomePage()),
          ],
        ),
        brightness: look.$2,
        locale: look.$3,
      ),
    );
    await _settle(tester);
    return offers;
  }

  Future<void> press(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(ValueKey(key)));
    await _settle(tester);
  }

  for (final look in [_zhLight, _enDark, _zhDark, _enLight]) {
    testWidgets('newer installer ${look.$1}', (tester) async {
      await window(tester, look, offer: offerOf(InstallerOfferKind.newer, fileName: _newerFile));
      await saveShot(tester, 'newer-${look.$1}');
    }, skip: !canShoot);
  }

  for (final look in [_zhLight, _enDark]) {
    testWidgets('older installer ${look.$1}', (tester) async {
      await window(
        tester,
        look,
        offer: offerOf(
          InstallerOfferKind.older,
          version: '0.1.4',
          fileName: 'KubeDesk-0.1.4-x64-setup.exe',
        ),
      );
      await saveShot(tester, 'older-${look.$1}');
    }, skip: !canShoot);

    testWidgets('same version ${look.$1}', (tester) async {
      await window(
        tester,
        look,
        offer: offerOf(InstallerOfferKind.same, version: '0.1.5'),
      );
      await saveShot(tester, 'same-${look.$1}');
    }, skip: !canShoot);

    testWidgets('install preparing ${look.$1}', (tester) async {
      final offers = await window(
        tester,
        look,
        offer: offerOf(InstallerOfferKind.newer, fileName: _newerFile),
      );
      offers.installGate = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('installer-offer-install')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await saveShot(tester, 'preparing-${look.$1}');
    }, skip: !canShoot);

    testWidgets('sessions running ${look.$1}', (tester) async {
      final offers = await window(
        tester,
        look,
        offer: offerOf(InstallerOfferKind.newer, fileName: _newerFile),
      );
      offers.installError = const KdError('busy');
      await press(tester, 'installer-offer-install');
      await saveShot(tester, 'busy-${look.$1}');
    }, skip: !canShoot);

    testWidgets('install failed ${look.$1}', (tester) async {
      final offers = await window(
        tester,
        look,
        offer: offerOf(InstallerOfferKind.newer, fileName: _newerFile),
      );
      offers.installError = const KdError('internal', 'The update helper could not be started.');
      await press(tester, 'installer-offer-install');
      await saveShot(tester, 'failed-${look.$1}');
    }, skip: !canShoot);

    testWidgets('older installer, sessions running ${look.$1}', (tester) async {
      final offers = await window(
        tester,
        look,
        offer: offerOf(
          InstallerOfferKind.older,
          version: '0.1.4',
          fileName: 'KubeDesk-0.1.4-x64-setup.exe',
        ),
      );
      offers.installError = const KdError('busy');
      await press(tester, 'installer-offer-install-older');
      await saveShot(tester, 'older-busy-${look.$1}');
    }, skip: !canShoot);

    testWidgets('outcome succeeded ${look.$1}', (tester) async {
      await window(
        tester,
        look,
        outcome: const InstallOutcome(succeeded: true, version: '0.1.6'),
      );
      await saveShot(tester, 'outcome-ok-${look.$1}');
    }, skip: !canShoot);

    testWidgets('outcome cancelled ${look.$1}', (tester) async {
      await window(
        tester,
        look,
        outcome: const InstallOutcome(succeeded: false, version: '0.1.6', cancelled: true),
      );
      await saveShot(tester, 'outcome-cancelled-${look.$1}');
    }, skip: !canShoot);

    testWidgets('outcome failed ${look.$1}', (tester) async {
      await window(
        tester,
        look,
        outcome: const InstallOutcome(succeeded: false, version: '0.1.6', error: 'exit code 1603'),
      );
      await saveShot(tester, 'outcome-failed-${look.$1}');
    }, skip: !canShoot);

    testWidgets('not an installer ${look.$1}', (tester) async {
      final offers = await window(tester, look);
      offers.openUnreadable();
      await _settle(tester);
      await saveShot(tester, 'unrecognized-${look.$1}');
    }, skip: !canShoot);
  }

  // A wide window, and one narrower than the app is meant to be used in.
  testWidgets('newer installer in a wide window', (tester) async {
    await window(
      tester,
      _zhLight,
      offer: offerOf(InstallerOfferKind.newer, fileName: _newerFile),
      size: const Size(1180, 720),
    );
    await saveShot(tester, 'wide-newer-zh-light');
  }, skip: !canShoot);

  testWidgets('same version in a wide window', (tester) async {
    await window(
      tester,
      _enDark,
      offer: offerOf(InstallerOfferKind.same, version: '0.1.5'),
      size: const Size(1180, 720),
    );
    await saveShot(tester, 'wide-same-en-dark');
  }, skip: !canShoot);

  const narrow = Size(420, 720);
  testWidgets('newer installer in a narrow window', (tester) async {
    await window(
      tester,
      _enLight,
      offer: offerOf(InstallerOfferKind.newer, fileName: _newerFile),
      size: narrow,
    );
    await saveShot(tester, 'narrow-newer-en-light');
  }, skip: !canShoot);

  testWidgets('older installer in a narrow window', (tester) async {
    await window(
      tester,
      _enDark,
      offer: offerOf(
        InstallerOfferKind.older,
        version: '0.1.4',
        fileName: 'KubeDesk-0.1.4-x64-setup.exe',
      ),
      size: narrow,
    );
    await saveShot(tester, 'narrow-older-en-dark');
  }, skip: !canShoot);

  testWidgets('same version in a narrow window', (tester) async {
    await window(
      tester,
      _enLight,
      offer: offerOf(InstallerOfferKind.same, version: '0.1.5'),
      size: narrow,
    );
    await saveShot(tester, 'narrow-same-en-light');
  }, skip: !canShoot);

  testWidgets('cancelled outcome in a narrow window', (tester) async {
    await window(
      tester,
      _zhDark,
      outcome: const InstallOutcome(succeeded: false, version: '0.1.6', cancelled: true),
      size: narrow,
    );
    await saveShot(tester, 'narrow-outcome-cancelled-zh-dark');
  }, skip: !canShoot);
}

/// Lets the streams deliver and the routes and notices finish moving.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}
