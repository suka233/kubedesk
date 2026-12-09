import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/brand.dart';
import 'package:kubedesk_desktop/features/install/installer_offer_host.dart';

import '../onboarding/_harness.dart';
import '_fake_installer_offers.dart';

const _newer = InstallerOfferKind.newer;
const _same = InstallerOfferKind.same;
const _older = InstallerOfferKind.older;

final _install = find.byKey(const ValueKey('installer-offer-install'));
final _installOlder = find.byKey(const ValueKey('installer-offer-install-older'));
final _later = find.byKey(const ValueKey('installer-offer-later'));
final _keep = find.byKey(const ValueKey('installer-offer-keep'));
final _reinstall = find.byKey(const ValueKey('installer-offer-reinstall'));
final _notice = find.byKey(const ValueKey('installer-offer-notice'));

void main() {
  late String savedName;
  setUp(() {
    savedName = Brand.productName;
    Brand.productName = 'KubeDesk';
  });
  tearDown(() => Brand.productName = savedName);

  /// Opens a window with the host in it, on a client that has [offers].
  Future<void> pumpHost(
    WidgetTester tester,
    FakeInstallerOffers? offers, {
    Locale locale = const Locale('en'),
    Brightness brightness = Brightness.light,
  }) async {
    if (offers != null) addTearDown(offers.dispose);
    await TestEnv.create(
      platform: DevicePlatform.windows,
      createClient: (options) => MockKubeDeskClient(options: options, maintenance: offers),
    );
    setTestSize(tester, const Size(720, 640));
    await tester.pumpWidget(
      harness(
        const Column(
          children: [
            InstallerOfferHost(),
            Expanded(child: Center(child: Text('home'))),
          ],
        ),
        locale: locale,
        brightness: brightness,
      ),
    );
    await _settle(tester);
  }

  group('what is shown', () {
    testWidgets('nothing without installer offers', (tester) async {
      await pumpHost(tester, null);
      expect(_notice, findsNothing);
      expect(find.byType(Dialog), findsNothing);

      // Maintenance that does not offer installers is the same.
      final plain = MockDesktopMaintenance(autoCheckForUpdates: false);
      addTearDown(plain.dispose);
      await TestEnv.create(
        platform: DevicePlatform.windows,
        createClient: (options) => MockKubeDeskClient(options: options, maintenance: plain),
      );
      await tester.pumpWidget(harness(const InstallerOfferHost()));
      await _settle(tester);
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('nothing while there is no offer and no outcome', (tester) async {
      await pumpHost(tester, FakeInstallerOffers());
      expect(_notice, findsNothing);
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('an offer that was there at startup is asked about', (tester) async {
      await pumpHost(tester, FakeInstallerOffers(offer: offerOf(_newer)));
      expect(find.text('Install KubeDesk 0.1.6?'), findsOneWidget);
    });

    testWidgets('a newer installer: versions, what happens, install is the default', (
      tester,
    ) async {
      final offers = FakeInstallerOffers();
      await pumpHost(tester, offers);
      offers.open(offerOf(_newer, fileName: 'KubeDesk-0.1.6-setup.exe'));
      await _settle(tester);

      expect(find.text('Install KubeDesk 0.1.6?'), findsOneWidget);
      expect(find.text('0.1.5'), findsOneWidget);
      expect(find.text('0.1.6'), findsOneWidget);
      expect(find.textContaining('administrator approval'), findsOneWidget);
      expect(find.textContaining('background service'), findsOneWidget);
      expect(find.textContaining('Opens again by itself'), findsOneWidget);
      expect(find.text('Installer file: KubeDesk-0.1.6-setup.exe'), findsOneWidget);
      expect(find.text('Later'), findsOneWidget);
      expect(find.text('Install'), findsOneWidget);
      expect(find.byType(OutlinedButton), findsNothing);
      expect(tester.widget<FilledButton>(_install).focusNode!.hasPrimaryFocus, isTrue);
    });

    testWidgets('the dialog is named for screen readers, and reads the versions', (tester) async {
      final handle = tester.ensureSemantics();
      final offers = FakeInstallerOffers(offer: offerOf(_newer));
      await pumpHost(tester, offers);

      expect(
        tester.getSemantics(find.byType(Dialog)),
        matchesSemantics(label: 'Install KubeDesk 0.1.6?', namesRoute: true),
      );
      expect(find.bySemanticsLabel('Installed 0.1.5, new version 0.1.6'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('in Chinese', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_newer));
      await pumpHost(tester, offers, locale: const Locale('zh'), brightness: Brightness.dark);
      expect(find.text('安装 KubeDesk 0.1.6？'), findsOneWidget);
      expect(find.text('稍后'), findsOneWidget);
      expect(find.text('安装'), findsOneWidget);
      expect(find.text('已安装'), findsOneWidget);
      expect(find.text('新版本'), findsOneWidget);
    });

    testWidgets('an older installer: keeping is the default, the downgrade is the other button', (
      tester,
    ) async {
      final offers = FakeInstallerOffers(
        offer: offerOf(_older, version: '0.1.4', installed: '0.1.5'),
      );
      await pumpHost(tester, offers);

      expect(find.text('Go back to an older version?'), findsOneWidget);
      expect(
        find.text('This installer (0.1.4) is older than the installed version (0.1.5).'),
        findsOneWidget,
      );
      expect(find.textContaining('may not be able to read settings'), findsOneWidget);
      expect(find.text('Keep current version'), findsOneWidget);
      expect(find.text('Install older version'), findsOneWidget);
      expect(tester.widget<FilledButton>(_keep).focusNode!.hasPrimaryFocus, isTrue);
      expect(_install, findsNothing);
      expect(find.byType(FilledButton), findsOneWidget);
    });

    testWidgets('the same version is a quiet notice, not a dialog', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_same, version: '0.1.5'));
      await pumpHost(tester, offers);

      expect(find.byType(Dialog), findsNothing);
      expect(find.text('This version (0.1.5) is already installed'), findsOneWidget);
      expect(_reinstall, findsOneWidget);
      expect(find.text('Reinstall'), findsOneWidget);
      expect(offers.dismissCalls, 0);
    });

    testWidgets('a file that is not an installer is a quiet notice', (tester) async {
      final offers = FakeInstallerOffers();
      await pumpHost(tester, offers);
      offers.openUnreadable();
      await _settle(tester);

      expect(find.text('Couldn’t recognize this installer'), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      await tester.pump(const Duration(seconds: 11));
      await _settle(tester);
      expect(_notice, findsNothing);
    });
  });

  group('answering', () {
    testWidgets('Install starts the hand-off once and shows that it is working', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_newer))..installGate = Completer();
      await pumpHost(tester, offers);

      await tester.tap(_install);
      await tester.pump();
      expect(offers.installCalls, 1);
      expect(find.text('Getting ready to install…'), findsOneWidget);
      expect(tester.widget<FilledButton>(_install).onPressed, isNull);
      expect(tester.widget<TextButton>(_later).onPressed, isNull);

      // Pressing again, by hand or with the keyboard, does nothing.
      await tester.tap(_install, warnIfMissed: false);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      // Esc does not drop an install that is under way.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(offers.installCalls, 1);
      expect(offers.dismissCalls, 0);
      expect(find.text('Getting ready to install…'), findsOneWidget);
    });

    testWidgets('Enter installs: Install has the focus', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_newer))..installGate = Completer();
      await pumpHost(tester, offers);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(offers.installCalls, 1);
    });

    testWidgets('Later and Esc say no, and the offer is forgotten', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_newer));
      await pumpHost(tester, offers);
      await tester.tap(_later);
      await _settle(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(offers.dismissCalls, 1);
      expect(offers.installCalls, 0);

      offers.open(offerOf(_newer));
      await _settle(tester);
      expect(find.byType(Dialog), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(offers.dismissCalls, 2);
      expect(offers.installCalls, 0);
    });

    testWidgets('a click outside the dialog does not answer it', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_newer));
      await pumpHost(tester, offers);
      await tester.tapAt(const Offset(4, 4));
      await _settle(tester);
      expect(find.byType(Dialog), findsOneWidget);
      expect(offers.dismissCalls, 0);
    });

    testWidgets('with sessions running: said inside the dialog, which stays', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_newer))
        ..installError = const KdError('busy');
      await pumpHost(tester, offers);
      await tester.tap(_install);
      await _settle(tester);

      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('End your remote sessions first'), findsOneWidget);
      expect(find.textContaining('then choose Install'), findsOneWidget);
      // Back to Install, with the focus on it, so that Enter tries again.
      expect(tester.widget<FilledButton>(_install).onPressed, isNotNull);
      expect(tester.widget<FilledButton>(_install).focusNode!.hasPrimaryFocus, isTrue);

      offers.installError = null;
      offers.installGate = Completer();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(offers.installCalls, 2);
      expect(find.text('End your remote sessions first'), findsNothing);
      expect(find.text('Getting ready to install…'), findsOneWidget);
    });

    testWidgets('another failure: a short error in the dialog, and Try again', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_newer))
        ..installError = const KdError('internal', 'handoff script is missing');
      await pumpHost(tester, offers);
      await tester.tap(_install);
      await _settle(tester);

      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('Couldn’t start the install'), findsOneWidget);
      expect(find.textContaining('handoff script is missing'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(find.text('End your remote sessions first'), findsNothing);

      offers.installError = null;
      await tester.tap(_install);
      await tester.pump();
      expect(offers.installCalls, 2);
    });

    testWidgets('a failure that is not a KdError is shown as it is', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_newer))
        ..installError = StateError('disk gone');
      await pumpHost(tester, offers);
      await tester.tap(_install);
      await _settle(tester);
      expect(find.textContaining('disk gone'), findsOneWidget);
    });

    testWidgets('older: Keep, Enter and Esc keep; the downgrade is a button of its own', (
      tester,
    ) async {
      final offers = FakeInstallerOffers(offer: offerOf(_older, version: '0.1.4'));
      await pumpHost(tester, offers);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(offers.installCalls, 0);
      expect(offers.dismissCalls, 1);

      offers.open(offerOf(_older, version: '0.1.4'));
      await _settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(offers.installCalls, 0);
      expect(offers.dismissCalls, 2);

      offers.open(offerOf(_older, version: '0.1.4'));
      await _settle(tester);
      offers.installGate = Completer();
      await tester.tap(_installOlder);
      await tester.pump();
      expect(offers.installCalls, 1);
      expect(find.text('Getting ready to install…'), findsOneWidget);
      expect(tester.widget<FilledButton>(_keep).onPressed, isNull);
    });

    testWidgets('older: sessions running is said in the dialog too', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_older, version: '0.1.4'))
        ..installError = const KdError('busy');
      await pumpHost(tester, offers);
      await tester.tap(_installOlder);
      await _settle(tester);
      expect(find.text('End your remote sessions first'), findsOneWidget);
      expect(find.byType(Dialog), findsOneWidget);
      // The default answer is still to keep.
      expect(tester.widget<FilledButton>(_keep).focusNode!.hasPrimaryFocus, isTrue);
    });
  });

  group('a later installer', () {
    testWidgets('replaces the one in the dialog, and the dialog starts over', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_newer))
        ..installError = const KdError('busy');
      await pumpHost(tester, offers);
      await tester.tap(_install);
      await _settle(tester);
      expect(find.text('End your remote sessions first'), findsOneWidget);

      offers.open(offerOf(_newer, version: '0.1.7'));
      await _settle(tester);
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('Install KubeDesk 0.1.7?'), findsOneWidget);
      expect(find.text('0.1.6'), findsNothing);
      expect(find.text('End your remote sessions first'), findsNothing);
      expect(offers.dismissCalls, 0);
    });

    testWidgets('may be an older one: the dialog changes its default answer', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_newer));
      await pumpHost(tester, offers);
      offers.open(offerOf(_older, version: '0.1.2'));
      await _settle(tester);

      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('Go back to an older version?'), findsOneWidget);
      expect(tester.widget<FilledButton>(_keep).focusNode!.hasPrimaryFocus, isTrue);
      offers.open(offerOf(_newer, version: '0.1.9'));
      await _settle(tester);
      expect(find.text('Install KubeDesk 0.1.9?'), findsOneWidget);
      expect(tester.widget<FilledButton>(_install).focusNode!.hasPrimaryFocus, isTrue);
      expect(offers.dismissCalls, 0);
    });

    testWidgets('the same version closes the dialog and shows the notice', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_newer));
      await pumpHost(tester, offers);
      offers.open(offerOf(_same, version: '0.1.5'));
      await _settle(tester);

      expect(find.byType(Dialog), findsNothing);
      expect(find.text('This version (0.1.5) is already installed'), findsOneWidget);
      // The new offer is not thrown away.
      expect(offers.dismissCalls, 0);
    });

    testWidgets('a newer one takes the notice of a same-version one away', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_same, version: '0.1.5'));
      await pumpHost(tester, offers);
      offers.open(offerOf(_newer));
      await _settle(tester);

      expect(find.text('This version (0.1.5) is already installed'), findsNothing);
      expect(find.byType(Dialog), findsOneWidget);
      expect(offers.dismissCalls, 0);
    });

    testWidgets('the offer going away closes the dialog without asking again', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_newer));
      await pumpHost(tester, offers);
      offers.open(null);
      await _settle(tester);

      expect(find.byType(Dialog), findsNothing);
      expect(offers.dismissCalls, 0);
    });

    testWidgets('a dialog on top of ours stays when ours goes away', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_newer));
      await pumpHost(tester, offers);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        showDialog<void>(
          context: navigator.context,
          builder: (_) => const AlertDialog(content: Text('other dialog')),
        ),
      );
      await _settle(tester);
      offers.open(null);
      await _settle(tester);
      expect(find.text('other dialog'), findsOneWidget);
      expect(find.text('Install KubeDesk 0.1.6?'), findsNothing);
    });
  });

  group('the same version', () {
    testWidgets('closing the notice forgets the offer', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_same, version: '0.1.5'));
      await pumpHost(tester, offers);
      await tester.tap(find.byTooltip('Dismiss'));
      await _settle(tester);

      expect(_notice, findsNothing);
      expect(offers.dismissCalls, 1);
    });

    testWidgets('goes by itself after a while, and the offer with it', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_same, version: '0.1.5'));
      await pumpHost(tester, offers);
      await tester.pump(const Duration(seconds: 15));
      expect(_notice, findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await _settle(tester);

      expect(_notice, findsNothing);
      expect(offers.dismissCalls, 1);
    });

    testWidgets('Reinstall starts the hand-off and the notice says it is working', (
      tester,
    ) async {
      final offers = FakeInstallerOffers(offer: offerOf(_same, version: '0.1.5'))
        ..installGate = Completer();
      await pumpHost(tester, offers);
      await tester.tap(_reinstall);
      await tester.pump();

      expect(offers.installCalls, 1);
      expect(find.text('Getting ready to install…'), findsOneWidget);
      expect(_reinstall, findsNothing);
      // The notice stays while the install is being prepared.
      await tester.pump(const Duration(seconds: 30));
      expect(_notice, findsOneWidget);
      expect(offers.dismissCalls, 0);
    });

    testWidgets('Reinstall with sessions running says to end them', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_same, version: '0.1.5'))
        ..installError = const KdError('busy');
      await pumpHost(tester, offers);
      await tester.tap(_reinstall);
      await _settle(tester);

      expect(find.text('End your remote sessions first, then reinstall.'), findsOneWidget);
      expect(_reinstall, findsOneWidget);
      // It does not go away while the user is dealing with it.
      await tester.pump(const Duration(seconds: 30));
      expect(_notice, findsOneWidget);
    });

    testWidgets('Reinstall that fails says so, and can be tried again', (tester) async {
      final offers = FakeInstallerOffers(offer: offerOf(_same, version: '0.1.5'))
        ..installError = const KdError('internal', 'no launcher');
      await pumpHost(tester, offers);
      await tester.tap(_reinstall);
      await _settle(tester);

      expect(find.text('Couldn’t start the install: no launcher'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    });
  });

  group('how the last install ended', () {
    testWidgets('success', (tester) async {
      await pumpHost(
        tester,
        FakeInstallerOffers(outcome: const InstallOutcome(succeeded: true, version: '0.1.6')),
      );
      expect(find.text('Updated to KubeDesk 0.1.6'), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('administrator approval declined', (tester) async {
      await pumpHost(
        tester,
        FakeInstallerOffers(
          outcome: const InstallOutcome(succeeded: false, version: '0.1.6', cancelled: true),
        ),
      );
      expect(
        find.text(
          '0.1.6 wasn’t installed: administrator approval was cancelled. '
          'Open the installer again whenever you want to install it.',
        ),
        findsOneWidget,
      );
      // It stays until it is closed.
      await tester.pump(const Duration(minutes: 5));
      expect(_notice, findsOneWidget);
    });

    testWidgets('another failure, with the error', (tester) async {
      await pumpHost(
        tester,
        FakeInstallerOffers(
          outcome: const InstallOutcome(
            succeeded: false,
            version: '0.1.6',
            error: 'exit code 1603',
          ),
        ),
      );
      expect(find.text('0.1.6 wasn’t installed: exit code 1603'), findsOneWidget);
    });

    testWidgets('another failure, without one', (tester) async {
      await pumpHost(
        tester,
        FakeInstallerOffers(outcome: const InstallOutcome(succeeded: false, version: '0.1.6')),
      );
      expect(find.text('0.1.6 wasn’t installed'), findsOneWidget);
    });

    testWidgets('in Chinese', (tester) async {
      await pumpHost(
        tester,
        FakeInstallerOffers(
          outcome: const InstallOutcome(succeeded: false, version: '0.1.6', cancelled: true),
        ),
        locale: const Locale('zh'),
      );
      expect(
        find.text('没有安装 0.1.6：已取消管理员授权。想安装时再打开一次安装包即可。'),
        findsOneWidget,
      );
    });

    testWidgets('is shown once: a window that opens later has nothing to say', (tester) async {
      final offers = FakeInstallerOffers(
        outcome: const InstallOutcome(succeeded: true, version: '0.1.6'),
      );
      await pumpHost(tester, offers);
      expect(find.text('Updated to KubeDesk 0.1.6'), findsOneWidget);

      await tester.tap(find.byTooltip('Dismiss'));
      await _settle(tester);
      expect(_notice, findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(harness(const InstallerOfferHost()));
      await _settle(tester);
      expect(_notice, findsNothing);
    });

    testWidgets('success goes by itself', (tester) async {
      await pumpHost(
        tester,
        FakeInstallerOffers(outcome: const InstallOutcome(succeeded: true, version: '0.1.6')),
      );
      await tester.pump(const Duration(seconds: 13));
      await _settle(tester);
      expect(_notice, findsNothing);
    });

    testWidgets('does not keep an installer offer from being asked about', (tester) async {
      await pumpHost(
        tester,
        FakeInstallerOffers(
          offer: offerOf(_newer, version: '0.1.7'),
          outcome: const InstallOutcome(succeeded: true, version: '0.1.6'),
        ),
      );
      expect(find.text('Updated to KubeDesk 0.1.6'), findsOneWidget);
      expect(find.text('Install KubeDesk 0.1.7?'), findsOneWidget);
    });
  });

  group('in a narrow window', () {
    for (final (size, kind) in [
      (const Size(360, 640), _newer),
      (const Size(360, 640), _older),
      (const Size(360, 640), _same),
    ]) {
      testWidgets('${kind.name} at ${size.width.toInt()} wide does not overflow', (tester) async {
        final offers = FakeInstallerOffers(
          offer: offerOf(kind, version: kind == _older ? '0.1.4' : '0.1.6'),
        );
        await TestEnv.create(
          platform: DevicePlatform.windows,
          createClient: (options) => MockKubeDeskClient(options: options, maintenance: offers),
        );
        addTearDown(offers.dispose);
        setTestSize(tester, size);
        await tester.pumpWidget(
          harness(
            const Column(
              children: [
                InstallerOfferHost(),
                Expanded(child: SizedBox()),
              ],
            ),
          ),
        );
        await _settle(tester);
        expect(tester.takeException(), isNull);
      });
    }
  });
}

/// Lets the streams deliver and the routes and notices finish moving.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}
