import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/util/open_link.dart';

import '_harness.dart';

const _defaultServer = 'https://example.com';
const _ownServer = 'https://example.org';

Finder _notice() => find.byKey(const ValueKey('home-privacy-notice'));
Finder _dismiss() => find.byKey(const ValueKey('home-privacy-dismiss'));
Finder _link() => find.byKey(const ValueKey('home-privacy-link'));

/// A home page on a client whose build ships [defaultServer], saved with [server].
Future<TestEnv> _env(
  WidgetTester tester, {
  String defaultServer = _defaultServer,
  String server = _defaultServer,
  bool dismissed = false,
  DevicePlatform platform = DevicePlatform.macos,
  bool installed = false,
  SpyClient Function(MockOptions options)? client,
}) => createEnv(
  tester,
  settings: AppSettings(serverAddress: server, privacyNoticeDismissed: dismissed),
  createClient: (options) {
    final configured = MockOptions.test(
      defaultServer: defaultServer,
      platform: platform,
      windowsInstalled: installed,
      initialSettings: options.initialSettings,
    );
    return client?.call(configured) ?? SpyClient(options: configured);
  },
);

/// Replaces the browser with a list of the addresses it was asked to open.
List<Uri> _captureLinks() {
  final opened = <Uri>[];
  final old = linkOpener;
  linkOpener = (url) async {
    opened.add(url);
    return true;
  };
  addTearDown(() => linkOpener = old);
  return opened;
}

class _FailingSave extends SpyClient {
  _FailingSave({super.options});

  @override
  Future<void> saveSettings(AppSettings settings) async {
    throw const KdError('io', 'disk is full');
  }
}

void main() {
  group('shows once on a build with a default server', () {
    for (final (name, platform, installed) in [
      ('macOS', DevicePlatform.macos, false),
      ('Windows, not installed', DevicePlatform.windows, false),
      ('Windows, installed', DevicePlatform.windows, true),
    ]) {
      testWidgets('on $name', (tester) async {
        await _env(tester, platform: platform, installed: installed);
        await pumpApp(tester, const HomePage());
        expect(_notice(), findsOneWidget);
        expect(find.text('Default server and privacy'), findsOneWidget);
        expect(
          find.text(
            'With the default server, the metadata a connection needs (device ID, IP address '
            'and so on) passes through the public server run by the project. In Settings you can '
            'switch to your own server and turn off automatic update checks.',
          ),
          findsOneWidget,
        );
        expect(find.text('Got it'), findsOneWidget);
        expect(find.text('Privacy notice'), findsOneWidget);
      });
    }

    testWidgets('in Chinese', (tester) async {
      final env = await _env(tester);
      await pumpApp(tester, const HomePage());
      await setLanguage(tester, env, LanguageSetting.zh);
      expect(find.text('默认服务器与隐私'), findsOneWidget);
      expect(
        find.text('使用默认服务器时，连接所需的元数据（设备 ID、IP 地址等）会经过项目运营的公共服务器。你可以在设置中换成自己的服务器，也可以关闭自动检查更新。'),
        findsOneWidget,
      );
      expect(find.text('知道了'), findsOneWidget);
      expect(find.text('隐私说明'), findsOneWidget);
    });
  });

  group('stays away', () {
    testWidgets('when the person set their own server', (tester) async {
      await _env(tester, server: _ownServer);
      await pumpApp(tester, const HomePage());
      expect(_notice(), findsNothing);
    });

    testWidgets('on a build without a default server', (tester) async {
      await _env(tester, defaultServer: '');
      await pumpApp(tester, const HomePage());
      expect(_notice(), findsNothing);
    });

    testWidgets('once it was dismissed', (tester) async {
      await _env(tester, dismissed: true);
      await pumpApp(tester, const HomePage());
      expect(_notice(), findsNothing);
    });

    testWidgets('and follows a change of the server', (tester) async {
      final env = await _env(tester);
      await pumpApp(tester, const HomePage());
      expect(_notice(), findsOneWidget);
      await env.settings.update((s) => s.copyWith(serverAddress: _ownServer));
      await tester.pumpAndSettle();
      expect(_notice(), findsNothing);
      // Not dismissed, so it is still due when the default server is back.
      await env.settings.update((s) => s.copyWith(serverAddress: _defaultServer));
      await tester.pumpAndSettle();
      expect(_notice(), findsOneWidget);
    });
  });

  group('dismissing', () {
    testWidgets('closes it, saves the choice, and it does not come back', (tester) async {
      final env = await _env(tester);
      await pumpApp(tester, const HomePage());
      await tester.tap(_dismiss());
      await tester.pumpAndSettle();
      expect(_notice(), findsNothing);
      expect(env.settings.value.privacyNoticeDismissed, isTrue);
      expect((await env.client.loadSettings()).privacyNoticeDismissed, isTrue);
      // The server stays what it was.
      expect(env.settings.value.serverAddress, _defaultServer);

      // A new home page (the next start) reads the saved choice.
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(env.settings.load);
      await pumpApp(tester, const HomePage());
      expect(_notice(), findsNothing);
    });

    testWidgets('works from the keyboard', (tester) async {
      final env = await _env(tester);
      await pumpApp(tester, const HomePage());
      // Tab on from the address field until the keyboard reaches the button. The notice sits at
      // the top of the page, so that takes a round of the page.
      bool onDismiss() =>
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<OutlinedButton>()
              ?.key ==
          const ValueKey('home-privacy-dismiss');
      for (var i = 0; i < 60 && !onDismiss(); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      expect(onDismiss(), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(_notice(), findsNothing);
      expect(env.settings.value.privacyNoticeDismissed, isTrue);
    });

    testWidgets('closes it even when the choice cannot be saved', (tester) async {
      final env = await _env(tester, client: (options) => _FailingSave(options: options));
      await pumpApp(tester, const HomePage());
      await tester.tap(_dismiss());
      await tester.pumpAndSettle();
      expect(_notice(), findsNothing);
      expect(tester.takeException(), isNull);
      expect(env.settings.value.privacyNoticeDismissed, isFalse);
    });

    testWidgets('is not what the link does', (tester) async {
      final opened = _captureLinks();
      final env = await _env(tester);
      await pumpApp(tester, const HomePage());
      await tester.tap(_link());
      await tester.pump();
      expect(opened, [Uri.parse('https://desk.usekube.com/en/privacy/')]);
      expect(_notice(), findsOneWidget);
      expect(env.settings.value.privacyNoticeDismissed, isFalse);

      await setLanguage(tester, env, LanguageSetting.zh);
      await tester.tap(_link());
      await tester.pump();
      expect(opened.last, Uri.parse('https://desk.usekube.com/privacy/'));
    });
  });

  group('layout', () {
    for (final size in const [Size(940, 580), Size(1100, 680), Size(820, 700), Size(560, 700)]) {
      for (final dark in [false, true]) {
        testWidgets('fits ${size.width.toInt()}x${size.height.toInt()}'
            '${dark ? ' dark' : ''} in Chinese', (tester) async {
          final env = await _env(tester);
          await pumpApp(tester, const HomePage(), size: size);
          await setLanguage(tester, env, LanguageSetting.zh);
          if (dark) await setDark(tester, env);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(_notice(), findsOneWidget);
          expect(tester.getRect(_notice()).right, lessThanOrEqualTo(size.width));
        });
      }
    }
  });
}
