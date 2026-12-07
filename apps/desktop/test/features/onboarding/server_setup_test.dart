import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/onboarding/server_setup.dart';
import 'package:kubedesk_desktop/util/open_link.dart';

import '_harness.dart';

Future<void> _pumpPanel(
  WidgetTester tester,
  TestEnv env, {
  String initial = '',
  List<String>? trusted,
  List<ServerSetupPhase>? phases,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  setTestSize(tester, const Size(700, 900));
  await tester.pumpWidget(
    harness(
      SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ServerSetupPanel(
          initialAddress: initial,
          onTrusted: (a) => trusted?.add(a),
          onPhaseChanged: (p) => phases?.add(p),
        ),
      ),
      brightness: brightness,
      locale: locale,
    ),
  );
  await tester.pumpAndSettle();
}

/// A mock whose https discovery verifies a self-signed certificate.
Future<TestEnv> _selfSignedEnv() => TestEnv.create(
  createClient: (o) => MockKubeDeskClient(
    options: MockOptions.test(
      platform: o.platform,
      initialSettings: o.initialSettings,
      selfSignedTls: true,
    ),
  ),
);

Future<void> _check(WidgetTester tester, String address) async {
  await tester.enterText(find.byType(TextField), address);
  await tester.pump();
  await tester.tap(find.text('Check server'));
  await tester.pumpAndSettle();
}

/// Replaces the browser with a list of the addresses it was asked to open.
List<Uri> _captureLinks({bool opens = true}) {
  final opened = <Uri>[];
  final old = linkOpener;
  linkOpener = (url) async {
    opened.add(url);
    return opens;
  };
  addTearDown(() => linkOpener = old);
  return opened;
}

void main() {
  group('privacy line', () {
    testWidgets('says what the default server sees and that update checks can be turned off', (
      tester,
    ) async {
      final env = await TestEnv.create();
      await _pumpPanel(tester, env);
      expect(
        find.textContaining(
          'With the default server, the metadata a connection needs (device ID, IP address and '
          'so on) passes through the public server run by the project.',
          findRichText: true,
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'Automatic update checks can be turned off in Settings.',
          findRichText: true,
        ),
        findsOneWidget,
      );
      expect(find.text('Privacy notice', findRichText: true), findsOneWidget);
    });

    testWidgets('the link opens the privacy page in the language of the app', (tester) async {
      final opened = _captureLinks();
      final env = await TestEnv.create();
      await _pumpPanel(tester, env);
      await tester.tap(find.byKey(const ValueKey('privacy-link')));
      await tester.pump();
      expect(opened, [Uri.parse('https://desk.usekube.com/en/privacy/')]);

      await _pumpPanel(tester, env, locale: const Locale('zh'));
      expect(find.text('隐私说明', findRichText: true), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('privacy-link')));
      await tester.pump();
      expect(opened.last, Uri.parse('https://desk.usekube.com/privacy/'));
    });

    testWidgets('the link can be reached and used from the keyboard', (tester) async {
      final opened = _captureLinks();
      final env = await TestEnv.create();
      await _pumpPanel(tester, env);
      // The address field has the focus; the link is the next stop.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(opened, [Uri.parse('https://desk.usekube.com/en/privacy/')]);
    });

    testWidgets('a browser that cannot be started leaves the address to type', (tester) async {
      _captureLinks(opens: false);
      final env = await TestEnv.create();
      await _pumpPanel(tester, env);
      await tester.tap(find.byKey(const ValueKey('privacy-link')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.text(
          'Could not open the browser. The privacy notice is at '
          'https://desk.usekube.com/en/privacy/',
        ),
        findsOneWidget,
      );
      await tester.pumpAndSettle(const Duration(seconds: 4));
    });

    testWidgets('reads well on a narrow dark layout in Chinese', (tester) async {
      final env = await TestEnv.create();
      await _pumpPanel(tester, env, brightness: Brightness.dark, locale: const Locale('zh'));
      setTestSize(tester, const Size(320, 700));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.textContaining('自动检查更新可以在设置中关闭。', findRichText: true),
        findsOneWidget,
      );
    });
  });

  testWidgets('the check button is disabled until an address is typed', (tester) async {
    final env = await TestEnv.create();
    await _pumpPanel(tester, env);
    FilledButton button() => tester.widget(find.byType(FilledButton));
    expect(button().onPressed, isNull);
    await tester.enterText(find.byType(TextField), '   ');
    await tester.pump();
    expect(button().onPressed, isNull);
    await tester.enterText(find.byType(TextField), 'example.com');
    await tester.pump();
    expect(button().onPressed, isNotNull);
  });

  testWidgets('trusting an https server stores its address in the settings', (tester) async {
    final env = await TestEnv.create();
    final trusted = <String>[];
    final phases = <ServerSetupPhase>[];
    await _pumpPanel(tester, env, trusted: trusted, phases: phases);
    await _check(tester, '  Example.com  ');

    expect(find.text('https://example.com'), findsWidgets);
    expect(find.textContaining('Compare this fingerprint'), findsOneWidget);
    expect(find.text('Trust and continue'), findsOneWidget);
    // No http warning for an https address.
    expect(find.text('This address uses plain http'), findsNothing);
    expect(phases, [ServerSetupPhase.verify]);

    await tester.tap(find.text('Trust and continue'));
    await tester.pumpAndSettle();

    expect(trusted, ['https://example.com']);
    expect((await env.client.loadSettings()).serverAddress, 'https://example.com');
    expect(env.settings.value.serverAddress, 'https://example.com');
  });

  testWidgets('an http server needs the fingerprint confirmation first', (tester) async {
    final env = await TestEnv.create();
    final trusted = <String>[];
    await _pumpPanel(tester, env, trusted: trusted);
    await _check(tester, 'http://192.0.2.10');

    expect(find.text('This address uses plain http'), findsOneWidget);
    FilledButton trustButton() =>
        tester.widget(find.widgetWithText(FilledButton, 'Trust and continue'));
    expect(trustButton().onPressed, isNull);

    await tester.tap(find.byKey(const ValueKey('http-confirm')));
    await tester.pump();
    expect(trustButton().onPressed, isNotNull);

    await tester.tap(find.text('Trust and continue'));
    await tester.pumpAndSettle();
    expect(trusted, ['http://192.0.2.10']);
    expect(env.settings.value.serverAddress, 'http://192.0.2.10');
  });

  testWidgets('an already trusted server just continues', (tester) async {
    final env = await TestEnv.create();
    final probe = await env.client.probeServer('example.com');
    await env.client.trustServer(probe.address, probe.fingerprint);
    final trusted = <String>[];
    await _pumpPanel(tester, env, trusted: trusted);
    await _check(tester, 'example.com');

    expect(find.textContaining('already trusted'), findsOneWidget);
    expect(find.text('Trust and continue'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pumpAndSettle();
    expect(trusted, ['https://example.com']);
  });

  testWidgets('a network error explains what to do and offers a retry', (tester) async {
    final env = await TestEnv.create();
    final trusted = <String>[];
    await _pumpPanel(tester, env, trusted: trusted);
    await _check(tester, 'unreachable.example.com');

    expect(find.text('Cannot reach the server'), findsOneWidget);
    expect(find.textContaining('http://'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(trusted, isEmpty);
    // Still on the address view with the text kept.
    expect(find.text('Check server'), findsOneWidget);
    expect(find.text('unreachable.example.com'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'example.com');
    await tester.pump();
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Trust and continue'), findsOneWidget);
  });

  testWidgets('a pinned-key mismatch blocks continuing', (tester) async {
    final env = await TestEnv.create();
    final trusted = <String>[];
    await _pumpPanel(tester, env, trusted: trusted);
    await _check(tester, 'badkey.example.com');

    expect(find.text('The server key does not match'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    expect(find.text('Trust and continue'), findsNothing);
    expect(trusted, isEmpty);
    expect(env.settings.value.serverAddress, isEmpty);
  });

  testWidgets('Enter in the address field checks the server', (tester) async {
    final env = await TestEnv.create();
    await _pumpPanel(tester, env);
    await tester.enterText(find.byType(TextField), 'example.com');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pumpAndSettle();
    expect(find.text('Trust and continue'), findsOneWidget);
  });

  testWidgets('Back returns to the address and keeps what was typed', (tester) async {
    final env = await TestEnv.create();
    final phases = <ServerSetupPhase>[];
    await _pumpPanel(tester, env, phases: phases);
    await _check(tester, 'example.com');
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Check server'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'example.com');
    expect(phases, [ServerSetupPhase.verify, ServerSetupPhase.address]);
  });

  testWidgets('the initial address is prefilled', (tester) async {
    final env = await TestEnv.create();
    await _pumpPanel(tester, env, initial: 'prefilled.example.com');
    expect(find.text('prefilled.example.com'), findsOneWidget);
  });

  testWidgets('renders the verify view in dark mode and Chinese without overflow', (tester) async {
    final env = await TestEnv.create();
    await _pumpPanel(
      tester,
      env,
      brightness: Brightness.dark,
      locale: const Locale('zh'),
    );
    await tester.enterText(find.byType(TextField), 'http://192.0.2.10');
    await tester.pump();
    await tester.tap(find.text('检查服务器'));
    await tester.pumpAndSettle();
    expect(find.text('此地址使用的是明文 http'), findsOneWidget);
    expect(find.text('信任并继续'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('self-signed certificate', () {
    const notice = ValueKey('self-signed-notice');
    const trustedLabel = ValueKey('self-signed-trusted');

    testWidgets('the first use asks the user to compare the fingerprint', (tester) async {
      final env = await _selfSignedEnv();
      final trusted = <String>[];
      await _pumpPanel(tester, env, trusted: trusted);
      await _check(tester, '192.0.2.10');

      expect(find.byKey(notice), findsOneWidget);
      expect(find.text('This server uses a self-signed certificate'), findsOneWidget);
      expect(find.textContaining('vouched for by the fingerprint above'), findsOneWidget);
      // The notice replaces the generic hint instead of repeating it.
      expect(find.textContaining('Compare this fingerprint'), findsNothing);
      expect(find.byKey(trustedLabel), findsNothing);
      // The trust button is the same as for any other first use: no extra step, no extra weight.
      expect(find.byKey(const ValueKey('http-confirm')), findsNothing);
      FilledButton trustButton() =>
          tester.widget(find.widgetWithText(FilledButton, 'Trust and continue'));
      expect(trustButton().onPressed, isNotNull);

      await tester.tap(find.text('Trust and continue'));
      await tester.pumpAndSettle();
      expect(trusted, ['https://192.0.2.10']);
    });

    testWidgets('a server with a normal certificate shows no notice', (tester) async {
      final env = await TestEnv.create();
      await _pumpPanel(tester, env);
      await _check(tester, 'example.com');

      expect(find.byKey(notice), findsNothing);
      expect(find.byKey(trustedLabel), findsNothing);
      expect(find.textContaining('self-signed'), findsNothing);
      expect(find.textContaining('Compare this fingerprint'), findsOneWidget);
    });

    testWidgets('a plain http address never claims a self-signed certificate', (tester) async {
      final env = await _selfSignedEnv();
      await _pumpPanel(tester, env);
      await _check(tester, 'http://192.0.2.10');

      expect(find.byKey(notice), findsNothing);
      expect(find.text('This address uses plain http'), findsOneWidget);
    });

    testWidgets('a trusted server only carries a small label', (tester) async {
      final env = await _selfSignedEnv();
      final probe = await env.client.probeServer('192.0.2.10');
      await env.client.trustServer(probe.address, probe.fingerprint);
      await _pumpPanel(tester, env);
      await _check(tester, '192.0.2.10');

      expect(find.byKey(notice), findsNothing);
      expect(find.byKey(trustedLabel), findsOneWidget);
      expect(find.text('Self-signed · fingerprint confirmed'), findsOneWidget);
      expect(find.textContaining('already trusted'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Continue'), findsOneWidget);
    });

    testWidgets('the notice reads in Chinese and in dark mode without overflow', (tester) async {
      final env = await _selfSignedEnv();
      await _pumpPanel(tester, env, brightness: Brightness.dark, locale: const Locale('zh'));
      await tester.enterText(find.byType(TextField), '192.0.2.10');
      await tester.pump();
      await tester.tap(find.text('检查服务器'));
      await tester.pumpAndSettle();

      expect(find.text('这台服务器使用自签名证书'), findsOneWidget);
      expect(find.textContaining('它的身份由上面的指纹担保'), findsOneWidget);
      expect(find.text('信任并继续'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
