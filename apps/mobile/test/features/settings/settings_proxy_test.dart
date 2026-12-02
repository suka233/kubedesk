import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

import '_settings_support.dart';

Finder _key(String key) => find.byKey(ValueKey(key));

const _loginRefused =
    'Login not accepted: a password needs a username, an HTTP username cannot contain a colon, '
    'and a SOCKS5 login needs both parts.';

Future<void> _fill(
  WidgetTester tester, {
  String? host,
  String? port,
  String? user,
  String? password,
}) async {
  for (final (key, value) in [
    ('proxy-host', host),
    ('proxy-port', port),
    ('proxy-user', user),
    ('proxy-password', password),
  ]) {
    if (value == null) continue;
    await tester.enterText(_key(key), value);
  }
  await tester.pump();
}

Future<void> _choose(WidgetTester tester, String kind) async {
  await tester.tap(find.descendant(of: _key('proxy-kind'), matching: find.text(kind)));
  await tester.pump();
}

Future<void> _save(WidgetTester tester) async {
  await tester.ensureVisible(_key('proxy-save'));
  await tester.tap(_key('proxy-save'));
  await tester.pumpAndSettle();
}

/// A client whose core refuses a proxy the form let through.
class _RefusingClient extends MockKubeDeskClient {
  _RefusingClient({required super.options});

  @override
  Future<void> saveSettings(AppSettings settings) async {
    if (settings.proxy.kind != ProxyKind.none) {
      throw const KdError(KdErrorCode.invalidArgument, 'Invalid proxy host');
    }
    return super.saveSettings(settings);
  }
}

void main() {
  group('the proxy row', () {
    testWidgets('says the proxy is off, then summarises the one in use', (tester) async {
      await pumpSettings(
        tester,
        settings: const AppSettings(
          serverAddress: kTestServer,
          proxy: ProxySettings(kind: ProxyKind.http, host: 'proxy.example.com', port: 8080),
        ),
      );
      expect(
        find.descendant(
          of: _key('settings-proxy'),
          matching: find.text('HTTP · proxy.example.com:8080'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the editor explains that the server relay is the only route', (tester) async {
      await pumpSettings(tester);
      expect(
        find.descendant(of: _key('settings-proxy'), matching: find.text('Off')),
        findsOneWidget,
      );
      await tapKey(tester, 'settings-proxy');
      expect(
        find.text(
          'When on, connections go only through the server relay, never directly, '
          'so speed depends on the server.',
        ),
        findsOneWidget,
      );
      // With the proxy off there is nothing else to fill in.
      expect(_key('proxy-host'), findsNothing);
      await _choose(tester, 'SOCKS5');
      expect(_key('proxy-host'), findsOneWidget);
      expect(_key('proxy-port'), findsOneWidget);
      expect(tester.widget<TextField>(_key('proxy-password')).obscureText, isTrue);
    });

    testWidgets('the password can be revealed', (tester) async {
      await pumpSettings(tester);
      await tapKey(tester, 'settings-proxy');
      await _choose(tester, 'HTTP');
      await tester.tap(find.byTooltip('Show'));
      await tester.pump();
      expect(tester.widget<TextField>(_key('proxy-password')).obscureText, isFalse);
    });
  });

  group('saving a proxy', () {
    testWidgets('stores SOCKS5 with its login and updates the summary', (tester) async {
      final client = await pumpSettings(tester);
      await tapKey(tester, 'settings-proxy');
      await _choose(tester, 'SOCKS5');
      await _fill(tester, host: '192.0.2.10', port: '1080', user: 'alex', password: 'pw');
      await _save(tester);

      const expected = ProxySettings(
        kind: ProxyKind.socks5,
        host: '192.0.2.10',
        port: 1080,
        username: 'alex',
        password: 'pw',
      );
      expect(currentSettings.proxy, expected);
      expect((await client.loadSettings()).proxy, expected);
      expect(find.text('Proxy saved'), findsOneWidget);
      expect(
        find.descendant(
          of: _key('settings-proxy'),
          matching: find.text('SOCKS5 · 192.0.2.10:1080'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('turning it off clears every field', (tester) async {
      final client = await pumpSettings(
        tester,
        settings: const AppSettings(
          serverAddress: kTestServer,
          proxy: ProxySettings(
            kind: ProxyKind.http,
            host: 'proxy.example.com',
            port: 3128,
            username: 'u',
            password: 'p',
          ),
        ),
      );
      await tapKey(tester, 'settings-proxy');
      expect(tester.widget<TextField>(_key('proxy-host')).controller!.text, 'proxy.example.com');
      await _choose(tester, 'Off');
      await _save(tester);
      expect((await client.loadSettings()).proxy, const ProxySettings());
      expect(
        find.descendant(of: _key('settings-proxy'), matching: find.text('Off')),
        findsOneWidget,
      );
    });
  });

  group('checking the form', () {
    Future<void> openHttp(WidgetTester tester) async {
      await pumpSettings(tester);
      await tapKey(tester, 'settings-proxy');
      await _choose(tester, 'HTTP');
    }

    testWidgets('names each missing or wrong field and sends nothing', (tester) async {
      await openHttp(tester);
      await _save(tester);
      expect(find.text('Enter the proxy address.'), findsOneWidget);
      expect(find.text('Use a port from 1 to 65535.'), findsOneWidget);
      expect(_key('proxy-save'), findsOneWidget);
      expect(currentSettings.proxy.kind, ProxyKind.none);

      await _fill(tester, host: 'proxy.example.com', port: '70000');
      expect(find.text('Enter the proxy address.'), findsNothing);
      expect(find.text('Use a port from 1 to 65535.'), findsOneWidget);
      await _fill(tester, port: '3128');
      await _save(tester);
      expect(currentSettings.proxy.host, 'proxy.example.com');
    });

    testWidgets('rejects addresses with characters a host cannot have', (tester) async {
      await openHttp(tester);
      for (final bad in [
        'proxy.example.com/path',
        'a b',
        'user@proxy.example.com',
        '[1::2',
        'x%y',
      ]) {
        await _fill(tester, host: bad, port: '8080');
        await _save(tester);
        expect(find.text('That address does not look right.'), findsOneWidget, reason: bad);
        expect(_key('proxy-save'), findsOneWidget);
      }
      // Addresses that are fine.
      for (final good in ['proxy.example.com', '192.0.2.1', '[2001:db8::1]', '2001:db8::1']) {
        await _fill(tester, host: good, port: '8080');
        expect(find.text('That address does not look right.'), findsNothing, reason: good);
      }
    });

    testWidgets('a password needs a username', (tester) async {
      await openHttp(tester);
      await _fill(tester, host: 'proxy.example.com', port: '8080', password: 'secret');
      await _save(tester);
      expect(find.text(_loginRefused), findsOneWidget);
      expect(currentSettings.proxy.kind, ProxyKind.none);
    });

    testWidgets('an HTTP username cannot hold a colon', (tester) async {
      await openHttp(tester);
      await _fill(tester, host: 'proxy.example.com', port: '8080', user: 'a:b', password: 'p');
      await _save(tester);
      expect(find.text(_loginRefused), findsOneWidget);
    });

    testWidgets('a SOCKS5 login needs both parts', (tester) async {
      await openHttp(tester);
      await _choose(tester, 'SOCKS5');
      await _fill(tester, host: 'proxy.example.com', port: '1080', user: 'alex');
      await _save(tester);
      expect(find.text(_loginRefused), findsOneWidget);
      await _fill(tester, password: 'pw');
      await _save(tester);
      expect(currentSettings.proxy.kind, ProxyKind.socks5);
    });

    testWidgets('the login rules are the shared ones, whatever they refuse', (tester) async {
      await openHttp(tester);
      // A control character and an over-long SOCKS5 login are refused by proxyUrl,
      // not by anything the form knows.
      await _fill(tester, host: 'proxy.example.com', port: '8080', user: 'a\u0007b');
      await _save(tester);
      expect(find.text(_loginRefused), findsOneWidget);
      await _choose(tester, 'SOCKS5');
      await _fill(tester, user: 'u' * 256, password: 'pw');
      await _save(tester);
      expect(find.text(_loginRefused), findsOneWidget);
      expect(currentSettings.proxy.kind, ProxyKind.none);
      await _fill(tester, user: 'alex', password: 'pw');
      await _save(tester);
      expect(currentSettings.proxy.kind, ProxyKind.socks5);
    });

    testWidgets('a wrong host, port and login are each marked at once', (tester) async {
      await openHttp(tester);
      await _fill(tester, host: 'a b', port: '70000', user: 'a:b');
      await _save(tester);
      expect(find.text('That address does not look right.'), findsOneWidget);
      expect(find.text('Use a port from 1 to 65535.'), findsOneWidget);
      expect(find.text(_loginRefused), findsOneWidget);
    });

    testWidgets('only digits can be typed into the port', (tester) async {
      await openHttp(tester);
      await _fill(tester, port: '80x80');
      expect(tester.widget<TextField>(_key('proxy-port')).controller!.text, '8080');
      expect(tester.widget<TextField>(_key('proxy-port')).keyboardType, TextInputType.number);
    });
  });

  group('when saving does not go all the way', () {
    testWidgets('a network failure after saving says the proxy was kept', (tester) async {
      final client = await pumpSettings(tester);
      client.proxyApplyError = const KdError(KdErrorCode.network, 'cannot reach the server');
      await tapKey(tester, 'settings-proxy');
      await _choose(tester, 'HTTP');
      await _fill(tester, host: 'proxy.example.com', port: '3128');
      await _save(tester);

      expect(
        find.text(
          'Proxy saved, but the server cannot be reached through it yet. '
          'Check the address, port and login.',
        ),
        findsOneWidget,
      );
      // Not an error toast, and the proxy really is stored.
      expect(find.text('The server cannot be reached right now.'), findsNothing);
      expect(find.text('Proxy saved'), findsNothing);
      expect(_key('proxy-save'), findsNothing);
      final stored = (await client.loadSettings()).proxy;
      expect(stored.kind, ProxyKind.http);
      expect(stored.host, 'proxy.example.com');
      expect(currentSettings.proxy, stored);
      expect(
        find.descendant(
          of: _key('settings-proxy'),
          matching: find.text('HTTP · proxy.example.com:3128'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a proxy the core refuses stays in the form with a message', (tester) async {
      final client = await pumpSettings(
        tester,
        createClient: (options) => _RefusingClient(options: options),
      );
      await tapKey(tester, 'settings-proxy');
      await _choose(tester, 'SOCKS5');
      await _fill(tester, host: 'proxy.example.com', port: '1080');
      await _save(tester);

      expect(
        find.text('The proxy settings are not valid. Check them and try again.'),
        findsOneWidget,
      );
      expect(_key('proxy-save'), findsOneWidget);
      // The page did not keep the rejected value.
      expect(currentSettings.proxy.kind, ProxyKind.none);
      expect((await client.loadSettings()).proxy.kind, ProxyKind.none);
      // Back to Off is accepted, so the form is not stuck.
      await _choose(tester, 'Off');
      await _save(tester);
      expect(_key('proxy-save'), findsNothing);
    });

    testWidgets('opening the editor asks for the PIN, and cancelling opens nothing', (
      tester,
    ) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      await tapKey(tester, 'settings-proxy');
      expect(unlockSheet, findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(_key('proxy-save'), findsNothing);
      expect(currentSettings.proxy.kind, ProxyKind.none);
    });
  });
}
