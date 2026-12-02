import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/settings/settings_proxy.dart';

import '../onboarding/_harness.dart';
import '_settings_harness.dart';

const _host = ValueKey('settings-proxy-host');
const _port = ValueKey('settings-proxy-port');
const _user = ValueKey('settings-proxy-user');
const _password = ValueKey('settings-proxy-password');
const _save = ValueKey('settings-proxy-save');

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('settings-proxy-edit')));
  await tester.pumpAndSettle();
}

Future<void> _pickKind(WidgetTester tester, String label) async {
  await tester.tap(
    find.descendant(
      of: find.byKey(const ValueKey('settings-proxy-kind')),
      matching: find.text(label),
    ),
  );
  await tester.pump();
}

Future<void> _press(WidgetTester tester) async {
  await tester.tap(find.byKey(_save));
  await tester.pumpAndSettle();
}

String _summary(WidgetTester tester) => tester
    .widget<Text>(
      find.descendant(
        of: find.byKey(const ValueKey('settings-proxy-summary')),
        matching: find.byType(Text),
      ),
    )
    .data!;

void main() {
  group('form rules agree with the core', () {
    final drafts = <String, ProxySettings>{
      'valid socks5': const ProxySettings(
        kind: ProxyKind.socks5,
        host: 'proxy.example.com',
        port: 1080,
      ),
      'valid http with login': const ProxySettings(
        kind: ProxyKind.http,
        host: '192.0.2.5',
        port: 8080,
        username: 'alex',
        password: 'p@ss:word',
      ),
      'valid ipv6': const ProxySettings(kind: ProxyKind.http, host: '[2001:db8::1]', port: 3128),
      'off': const ProxySettings(),
      'no host': const ProxySettings(kind: ProxyKind.http, port: 8080),
      'spaces in host': const ProxySettings(kind: ProxyKind.http, host: 'bad host', port: 8080),
      'path in host': const ProxySettings(
        kind: ProxyKind.http,
        host: 'proxy.example.com/x',
        port: 8080,
      ),
      'port zero': const ProxySettings(kind: ProxyKind.socks5, host: 'proxy.example.com'),
      'port too big': const ProxySettings(
        kind: ProxyKind.socks5,
        host: 'proxy.example.com',
        port: 70000,
      ),
      'password without user': const ProxySettings(
        kind: ProxyKind.http,
        host: 'proxy.example.com',
        port: 8080,
        password: 'x',
      ),
      'http user with colon': const ProxySettings(
        kind: ProxyKind.http,
        host: 'proxy.example.com',
        port: 8080,
        username: 'a:b',
        password: 'x',
      ),
      'socks5 user without password': const ProxySettings(
        kind: ProxyKind.socks5,
        host: 'proxy.example.com',
        port: 1080,
        username: 'alex',
      ),
      'control character': const ProxySettings(
        kind: ProxyKind.http,
        host: 'proxy.example.com',
        port: 8080,
        username: 'a\u0001',
        password: 'x',
      ),
    };

    for (final entry in drafts.entries) {
      test(entry.key, () async {
        final client = MockKubeDeskClient(options: const MockOptions.test());
        Object? rejected;
        try {
          await client.saveSettings(const AppSettings().copyWith(proxy: entry.value));
        } on KdError catch (e) {
          rejected = e.code;
        }
        final problem = proxyProblem(entry.value);
        expect(problem == null, rejected == null, reason: '${entry.key}: $problem vs $rejected');
        if (rejected != null) expect(rejected, KdErrorCode.invalidArgument);
      });
    }

    test('each problem is pinned to the field it belongs to', () {
      Set<ProxyProblem> p(ProxySettings s) => proxyProblems(s);
      const base = ProxySettings(kind: ProxyKind.http, host: 'proxy.example.com', port: 8080);
      expect(p(base), isEmpty);
      expect(p(base.copyWith(host: '')), {ProxyProblem.host});
      expect(p(base.copyWith(port: 0)), {ProxyProblem.port});
      // Every login rule lands on the login, whichever rule it is.
      expect(p(base.copyWith(password: 'x')), {ProxyProblem.login});
      expect(p(base.copyWith(username: 'a:b', password: 'x')), {ProxyProblem.login});
      expect(p(base.copyWith(kind: ProxyKind.socks5, username: 'alex')), {ProxyProblem.login});
      expect(p(base.copyWith(username: 'a\u0001', password: 'x')), {ProxyProblem.login});
      // Several wrong fields are all marked at once.
      expect(p(base.copyWith(host: 'bad host', port: 70000, password: 'x')), {
        ProxyProblem.host,
        ProxyProblem.port,
        ProxyProblem.login,
      });
    });

    test('a rule of the core that the form never knew still lands on a field', () {
      // An overlong SOCKS5 login is refused by the core, not by anything copied here.
      final long = 'a' * 256;
      expect(
        proxyProblems(
          ProxySettings(
            kind: ProxyKind.socks5,
            host: 'proxy.example.com',
            port: 1080,
            username: long,
            password: 'x',
          ),
        ),
        {ProxyProblem.login},
      );
    });
  });

  group('dialog', () {
    testWidgets('starts off, and turning it on saves host, port and login', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(_summary(tester), 'Off');
      await _open(tester);
      expect(find.byKey(_host), findsNothing);
      expect(
        find.text(
          'When on, connections only go through the server relay, never direct. '
          'Speed depends on the server, and local-network and direct connections are not used.',
        ),
        findsOneWidget,
      );

      await _pickKind(tester, 'SOCKS5');
      await typeInto(tester, _host, 'proxy.example.com');
      await typeInto(tester, _port, '1080');
      await typeInto(tester, _user, 'alex');
      await typeInto(tester, _password, 'example-secret');
      await _press(tester);

      expect(find.byKey(_host), findsNothing, reason: 'the dialog closes on success');
      expect(env.settings.value.proxy.kind, ProxyKind.socks5);
      expect(env.settings.value.proxy.host, 'proxy.example.com');
      expect(env.settings.value.proxy.port, 1080);
      expect(env.settings.value.proxy.username, 'alex');
      expect(env.settings.value.proxy.password, 'example-secret');
      expect(find.text('Proxy saved'), findsOneWidget);
      expect(_summary(tester), 'SOCKS5 · proxy.example.com:1080');
      expect(
        find.text('On: connections only go through the server relay, never direct.'),
        findsOneWidget,
      );
    });

    testWidgets('empty host and port are explained under their fields and nothing is saved', (
      tester,
    ) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      await _open(tester);
      await _pickKind(tester, 'HTTP');
      await _press(tester);
      expect(find.text('Enter a valid proxy host, for example proxy.example.com'), findsOneWidget);
      expect(find.text('The port must be between 1 and 65535'), findsOneWidget);
      expect(env.settings.value.proxy.kind, ProxyKind.none);

      // Errors follow the edits.
      await typeInto(tester, _host, 'proxy.example.com');
      expect(find.text('Enter a valid proxy host, for example proxy.example.com'), findsNothing);
      await typeInto(tester, _port, '70000');
      expect(find.text('The port must be between 1 and 65535'), findsOneWidget);
    });

    testWidgets('login rules are explained next to the login fields', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      await _open(tester);
      await _pickKind(tester, 'HTTP');
      await typeInto(tester, _host, 'proxy.example.com');
      await typeInto(tester, _port, '8080');

      const login =
          'Login not accepted: a password needs a user name, an HTTP user name cannot contain a '
          'colon, and a SOCKS5 login needs both a user name and a password.';
      await typeInto(tester, _password, 'secret');
      await _press(tester);
      // One message, under the user name, whichever rule the login breaks.
      expect(find.text(login), findsOneWidget);
      expect(find.descendant(of: find.byKey(_user), matching: find.text(login)), findsOneWidget);
      expect(find.descendant(of: find.byKey(_password), matching: find.text(login)), findsNothing);

      await typeInto(tester, _user, 'a:b');
      expect(find.text(login), findsOneWidget);

      await typeInto(tester, _user, 'alex');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(login), findsNothing);

      await _pickKind(tester, 'SOCKS5');
      await typeInto(tester, _password, '');
      expect(find.text(login), findsOneWidget);
      expect(env.settings.value.proxy.kind, ProxyKind.none);
    });

    testWidgets('the password is hidden until revealed', (tester) async {
      await TestEnv.create(
        initial: settingsConfigured.copyWith(
          proxy: const ProxySettings(
            kind: ProxyKind.http,
            host: 'proxy.example.com',
            port: 8080,
            username: 'alex',
            password: 'example-secret',
          ),
        ),
      );
      await pumpSettingsPage(tester);
      await _open(tester);
      TextField field() => tester.widget(find.byKey(_password));
      expect(field().obscureText, isTrue);
      await tester.tap(find.byTooltip('Show'));
      await tester.pump();
      expect(field().obscureText, isFalse);
    });

    testWidgets('a network failure after the change keeps it saved and says so plainly', (
      tester,
    ) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.proxyApplyError = const KdError(KdErrorCode.network, 'unreachable');
      await pumpSettingsPage(tester);
      await _open(tester);
      await _pickKind(tester, 'HTTP');
      await typeInto(tester, _host, 'proxy.example.com');
      await typeInto(tester, _port, '8080');
      await _press(tester);

      expect(find.byKey(const ValueKey('settings-proxy-saved-unreachable')), findsOneWidget);
      expect(find.text('Proxy saved, but the server can’t be reached yet'), findsOneWidget);
      expect(
        find.text('Check the proxy address, port and account. You can fix them and save again.'),
        findsOneWidget,
      );
      // It really is saved: the page and the core agree, and the dialog stays for a fix.
      expect(env.settings.value.proxy.host, 'proxy.example.com');
      expect((await env.client.loadSettings()).proxy.port, 8080);
      expect(find.byKey(_host), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);

      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.byKey(_host), findsNothing);
      expect(_summary(tester), 'HTTP · proxy.example.com:8080');
    });

    testWidgets('an invalid-argument answer from the core is a plain message, not log text', (
      tester,
    ) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.proxyApplyError = const KdError(KdErrorCode.invalidArgument, 'bad proxy host');
      await pumpSettingsPage(tester);
      await _open(tester);
      await _pickKind(tester, 'HTTP');
      await typeInto(tester, _host, 'proxy.example.com');
      await typeInto(tester, _port, '8080');
      await _press(tester);
      expect(find.byKey(const ValueKey('settings-proxy-error')), findsOneWidget);
      expect(find.text('That value is not valid. Please check it and try again.'), findsOneWidget);
      expect(find.textContaining('bad proxy host'), findsNothing);
      expect(find.byKey(const ValueKey('settings-proxy-saved-unreachable')), findsNothing);
    });

    testWidgets('choosing None clears the proxy', (tester) async {
      final env = await TestEnv.create(
        initial: settingsConfigured.copyWith(
          proxy: const ProxySettings(
            kind: ProxyKind.socks5,
            host: 'proxy.example.com',
            port: 1080,
            username: 'alex',
            password: 'example-secret',
          ),
        ),
      );
      await pumpSettingsPage(tester);
      expect(_summary(tester), 'SOCKS5 · proxy.example.com:1080');
      await _open(tester);
      await _pickKind(tester, 'None');
      await _press(tester);
      expect(env.settings.value.proxy, const ProxySettings());
      expect(find.text('Proxy turned off'), findsOneWidget);
      expect(_summary(tester), 'Off');
    });

    testWidgets('with the lock on, the editor opens only after the PIN', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(const ValueKey('settings-proxy-edit')));
      await tester.pumpAndSettle();
      expect(find.text('Enter your PIN to unlock settings'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-proxy-kind')), findsNothing);
      await typeInto(tester, const ValueKey('settings-unlock-pin'), '1234');
      await tester.tap(find.byKey(const ValueKey('settings-unlock-submit')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-proxy-kind')), findsOneWidget);
    });

    testWidgets('the dialog reads in Chinese and dark on a narrow window', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(
        tester,
        size: const Size(480, 900),
        brightness: Brightness.dark,
        locale: const Locale('zh'),
      );
      await _open(tester);
      await _pickKind(tester, 'HTTP');
      await _press(tester);
      expect(find.text('网络代理'), findsWidgets);
      expect(find.text('请填写有效的代理主机，例如 proxy.example.com'), findsOneWidget);
      expect(find.text('端口需要在 1 到 65535 之间'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
