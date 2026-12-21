import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/home/connect_candidates.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';

import '../../support/harness.dart';
import '../connect/settle.dart';

/// A mock client whose device lookup can be held back or made to fail.
class _LookupClient extends MockKubeDeskClient {
  _LookupClient(MockOptions options) : super(options: options);

  final List<String> calls = [];
  final Map<String, Completer<List<ConnectCandidate>>> gates = {};
  bool failing = false;

  @override
  Future<List<ConnectCandidate>> resolveConnectTarget(String text) {
    calls.add(text);
    if (failing) return Future.error(const KdError(KdErrorCode.network, 'down'));
    final gate = gates[text];
    return gate != null ? gate.future : super.resolveConnectTarget(text);
  }
}

Finder get _idField => find.byKey(const ValueKey('connect-id'));
Finder get _connectButton => find.byKey(const ValueKey('connect-button'));
Finder _candidate(String id) => find.byKey(ValueKey('candidate-$id'));

Future<_LookupClient> _pumpHome(
  WidgetTester tester, {
  Size size = kPhone,
  double textScale = 1,
  LanguageSetting language = LanguageSetting.en,
  ThemeSetting theme = ThemeSetting.light,
  String? account,
}) async {
  final client =
      await pumpMobileApp(
            tester,
            const HomePage(),
            settings: AppSettings(serverAddress: kTestServer, language: language, theme: theme),
            size: size,
            textScale: textScale,
            account: account,
            createClient: _LookupClient.new,
          )
          as _LookupClient;
  return client;
}

/// Types [text] and waits for the debounce and the lookup.
Future<void> _type(WidgetTester tester, String text) async {
  await tester.enterText(_idField, text);
  await tester.pump(const Duration(milliseconds: 200));
  await settle(tester);
}

Future<void> _go(WidgetTester tester) async {
  await tester.testTextInput.receiveAction(TextInputAction.go);
  await settle(tester);
}

void main() {
  group('suggestions', () {
    testWidgets(
      'Android can compose a Chinese alias without learning IDs',
      (tester) async {
        final client = await _pumpHome(tester);
        await _type(tester, '家里的电脑');
        final config = tester.testTextInput.setClientArgs!;
        expect(config['enableSuggestions'], isTrue);
        expect(config['enableIMEPersonalizedLearning'], isFalse);
        expect(config['autocorrect'], isFalse);
        expect(client.calls, contains('家里的电脑'));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets('appear while typing, with name, ID, source and presence', (tester) async {
      await _pumpHome(tester);
      expect(find.byKey(const ValueKey('candidate-list')), findsNothing);
      await _type(tester, 'off');
      final row = _candidate('office-pc');
      expect(row, findsOneWidget);
      expect(find.descendant(of: row, matching: find.text('Office PC')), findsOneWidget);
      expect(find.descendant(of: row, matching: find.text('office-pc')), findsOneWidget);
      expect(find.descendant(of: row, matching: find.text('ID')), findsOneWidget);
      expect(find.descendant(of: row, matching: find.text('Online')), findsOneWidget);
      expect(find.text('1 matching device'), findsOneWidget);
    });

    testWidgets('each row shows the platform of the device', (tester) async {
      await _pumpHome(tester);
      await _type(tester, 'o');
      // office-pc is a Windows PC, mac-mini a Mac.
      expect(
        find.descendant(of: _candidate('office-pc'), matching: find.byIcon(Icons.window_rounded)),
        findsOneWidget,
      );
      await _type(tester, 'mac');
      expect(
        find.descendant(
          of: _candidate('mac-mini'),
          matching: find.byIcon(Icons.laptop_mac_rounded),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a device of unknown platform gets the plain device icon', (tester) async {
      final client = await _pumpHome(tester);
      client.gates['qq'] = Completer()
        ..complete(const [
          ConnectCandidate(deviceId: 'qq-1', label: 'QQ', source: 'id'),
          ConnectCandidate(
            deviceId: 'qq-2',
            label: 'QQ phone',
            source: 'id',
            platform: DevicePlatform.android,
          ),
        ]);
      await _type(tester, 'qq');
      expect(
        find.descendant(
          of: _candidate('qq-1'),
          matching: find.byIcon(Icons.devices_other_rounded),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _candidate('qq-2'),
          matching: find.byIcon(Icons.phone_android_rounded),
        ),
        findsOneWidget,
      );
      // The platform is also said to screen readers.
      expect(
        tester.getSemantics(_candidate('qq-2')).label,
        contains('Android'),
      );
    });

    testWidgets('a name or alias finds the device and says where it came from', (tester) async {
      final client = await _pumpHome(tester);
      await client.setRecentAlias('mac-mini', 'Living room');
      await _type(tester, 'living');
      final row = _candidate('mac-mini');
      expect(find.descendant(of: row, matching: find.text('Living room')), findsOneWidget);
      expect(find.descendant(of: row, matching: find.text('Alias')), findsOneWidget);
    });

    testWidgets('nothing is looked up for empty text or a guest link', (tester) async {
      final client = await _pumpHome(tester);
      await _type(tester, '   ');
      await _type(tester, 'https://example.com/g/abc123');
      await _type(tester, 'kubedesk://guest?server=https%3A%2F%2Fexample.com&id=x&code=y');
      expect(client.calls, isEmpty);
      expect(find.byKey(const ValueKey('candidate-list')), findsNothing);
    });

    testWidgets('typing quickly looks up only the final text', (tester) async {
      final client = await _pumpHome(tester);
      for (final text in ['o', 'of', 'off']) {
        await tester.enterText(_idField, text);
        await tester.pump(const Duration(milliseconds: 40));
      }
      await tester.pump(const Duration(milliseconds: 200));
      expect(client.calls, ['off']);
    });

    testWidgets('an answer that arrives late for old text is ignored', (tester) async {
      final client = await _pumpHome(tester);
      client.gates['a'] = Completer();
      client.gates['ab'] = Completer();
      await _type(tester, 'a');
      await _type(tester, 'ab');
      client.gates['ab']!.complete(const [
        ConnectCandidate(deviceId: 'ab-dev', label: 'AB device', source: 'id'),
      ]);
      await tester.pump();
      client.gates['a']!.complete(const [
        ConnectCandidate(deviceId: 'a-dev', label: 'A device', source: 'id'),
      ]);
      await tester.pump();
      expect(_candidate('ab-dev'), findsOneWidget);
      expect(_candidate('a-dev'), findsNothing);
    });

    testWidgets('a failing lookup hides the list without a message', (tester) async {
      final client = await _pumpHome(tester);
      client.failing = true;
      await _type(tester, 'off');
      expect(find.byKey(const ValueKey('candidate-list')), findsNothing);
      expect(tester.takeException(), isNull);
      // Connecting with the typed ID still works.
      await _go(tester);
      expect(client.mockSessions.single.peerId, 'off');
    });

    testWidgets('a calm line says when nothing matches an ID-like text', (tester) async {
      await _pumpHome(tester);
      await _type(tester, 'zzz-1');
      expect(find.text('No matches. Tap Connect to use it as an ID.'), findsOneWidget);
    });
  });

  group('go and connect', () {
    testWidgets('the one device whose alias is exactly the text connects right away', (
      tester,
    ) async {
      final client = await _pumpHome(tester);
      await client.setRecentAlias('mac-mini', 'Living room');
      await _type(tester, '  LIVING Room ');
      await _go(tester);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(client.mockSessions.single.peerId, 'mac-mini');
      // The field now holds the ID, and no list is left behind.
      final field = find.byKey(const ValueKey('connect-id'), skipOffstage: false);
      expect(tester.widget<TextField>(field).controller!.text, 'mac-mini');
    });

    testWidgets('the one device whose name is exactly the text connects', (tester) async {
      final client = await _pumpHome(tester);
      await _type(tester, 'office pc');
      await _go(tester);
      expect(client.mockSessions.single.peerId, 'office-pc');
    });

    testWidgets('the device name still counts when an alias is what the row shows', (
      tester,
    ) async {
      final client = await _pumpHome(tester);
      await client.setRecentAlias('mac-mini', 'Living room');
      // "Mac mini (living room)" is the device's own name; the row shows the alias.
      await _type(tester, 'mac mini (living room)');
      final row = _candidate('mac-mini');
      expect(find.descendant(of: row, matching: find.text('Living room')), findsOneWidget);
      await _go(tester);
      expect(client.mockSessions.single.peerId, 'mac-mini');
    });

    testWidgets('go does not wait for the debounce', (tester) async {
      final client = await _pumpHome(tester);
      await client.setRecentAlias('mac-mini', 'Living room');
      await tester.enterText(_idField, 'living room');
      await _go(tester);
      expect(client.mockSessions.single.peerId, 'mac-mini');
    });

    testWidgets('the Connect button decides the same way', (tester) async {
      final client = await _pumpHome(tester);
      await client.setRecentAlias('mac-mini', 'Living room');
      await _type(tester, 'living room');
      await tester.tap(_connectButton);
      await settle(tester);
      expect(client.mockSessions.single.peerId, 'mac-mini');
    });

    testWidgets('an exact match wins over longer matches', (tester) async {
      final client = await _pumpHome(tester);
      await client.setRecentAlias('mac-mini', 'Lab');
      await client.setRecentAlias('front-desk', 'Lab 2');
      await _type(tester, 'lab');
      expect(_candidate('front-desk'), findsOneWidget);
      await _go(tester);
      expect(client.mockSessions.single.peerId, 'mac-mini');
    });

    testWidgets('a start-of-ID match is not connected: the ID is used as typed', (tester) async {
      final client = await _pumpHome(tester);
      await client.setRecentAlias('mac-mini', 'Living room');
      // "mac-m" is the beginning of the ID "mac-mini", and an ID-like text.
      await _type(tester, 'mac-m');
      expect(_candidate('mac-mini'), findsOneWidget);
      await _go(tester);
      expect(client.mockSessions.single.peerId, 'mac-m');
    });

    testWidgets('a start-of-name match asks which device is meant instead of connecting', (
      tester,
    ) async {
      final client = await _pumpHome(tester);
      await client.setRecentAlias('mac-mini', 'Living room');
      await _type(tester, 'living r');
      expect(_candidate('mac-mini'), findsOneWidget);
      expect(find.text('1 matching device'), findsOneWidget);

      await _go(tester);
      expect(client.mockSessions, isEmpty);
      expect(find.byType(SessionPage), findsNothing);
      expect(find.text('Not an exact match. Tap the device you mean.'), findsOneWidget);
      expect(find.textContaining('No device named'), findsNothing);
      expect(tester.widget<TextField>(_idField).controller!.text, 'living r');

      await tester.tap(_candidate('mac-mini'));
      await settle(tester);
      expect(client.mockSessions.single.peerId, 'mac-mini');
    });

    testWidgets('several start-of-name matches are not connected: go asks which one', (
      tester,
    ) async {
      final client = await _pumpHome(tester);
      await client.setRecentAlias('build-box', 'My lab one');
      await client.setRecentAlias('front-desk', 'My lab two');
      await _type(tester, 'my lab');
      expect(_candidate('front-desk'), findsOneWidget);
      expect(_candidate('build-box'), findsOneWidget);
      expect(find.text('2 matching devices'), findsOneWidget);

      await _go(tester);
      expect(client.mockSessions, isEmpty);
      expect(find.byType(SessionPage), findsNothing);
      expect(find.text('Several devices match. Tap the one you mean.'), findsOneWidget);
      // The keyboard stays and the text is untouched.
      expect(tester.widget<TextField>(_idField).controller!.text, 'my lab');

      await tester.tap(_candidate('build-box'));
      await settle(tester);
      expect(client.mockSessions.single.peerId, 'build-box');
    });

    testWidgets('two devices that are exactly the text are not decided for the user', (
      tester,
    ) async {
      final client = await _pumpHome(tester);
      await client.setRecentAlias('build-box', 'Dev');
      await client.setRecentAlias('front-desk', 'Dev');
      await _type(tester, 'dev');
      await _go(tester);
      expect(client.mockSessions, isEmpty);
      expect(find.text('Several devices match. Tap the one you mean.'), findsOneWidget);
    });

    testWidgets('devices with the same name are told apart by ID and tappable', (tester) async {
      final client = await _pumpHome(tester);
      await client.setRecentAlias('build-box', 'Dev');
      await client.setRecentAlias('front-desk', 'Dev');
      await _type(tester, 'dev');
      final list = find.byKey(const ValueKey('candidate-list'));
      expect(find.descendant(of: list, matching: find.text('Dev')), findsNWidgets(2));
      expect(find.descendant(of: list, matching: find.text('build-box')), findsOneWidget);
      expect(find.descendant(of: list, matching: find.text('front-desk')), findsOneWidget);
      await tester.tap(_candidate('front-desk'));
      await settle(tester);
      expect(client.mockSessions.single.peerId, 'front-desk');
    });

    testWidgets('the view only option applies to a chosen device', (tester) async {
      final client = await _pumpHome(tester);
      await tester.tap(find.byKey(const ValueKey('options-toggle')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('view-only-switch')));
      await tester.pump();
      await _type(tester, 'mac');
      await tester.tap(_candidate('mac-mini'));
      await settle(tester);
      expect(client.mockSessions.single.viewOnly, isTrue);
    });

    testWidgets('with no match the typed text is used as the ID', (tester) async {
      final client = await _pumpHome(tester);
      await _type(tester, 'zzz-1');
      await _go(tester);
      expect(client.mockSessions.single.peerId, 'zzz-1');
    });

    testWidgets('an ID typed in groups of digits is joined', (tester) async {
      final client = await _pumpHome(tester);
      await _type(tester, '482 907 133');
      await _go(tester);
      expect(client.mockSessions.single.peerId, '482907133');
    });

    testWidgets('a name nobody has is not sent as an ID', (tester) async {
      final client = await _pumpHome(tester);
      await _type(tester, 'Nonexistent box');
      expect(find.text('No matching device.'), findsOneWidget);
      await tester.tap(_connectButton);
      await settle(tester);
      expect(client.mockSessions, isEmpty);
      expect(find.byType(SessionPage), findsNothing);
      expect(find.textContaining('No device named “Nonexistent box”'), findsOneWidget);
      // Editing the text takes the message away.
      await _type(tester, 'Nonexistent');
      expect(find.textContaining('No device named'), findsNothing);
    });

    testWidgets('a guest link goes straight to the guest flow', (tester) async {
      final client = await _pumpHome(tester, account: MockAccounts.plain);
      client.guestApproval = (_) async => true;
      final share = await client.createGuestShare(permissions: {SessionPermission.view});
      await tester.enterText(_idField, share.url);
      await tester.pump(const Duration(milliseconds: 300));
      await _go(tester);
      expect(client.calls, isEmpty);
      expect(find.byType(SessionPage), findsOneWidget);
    });
  });

  group('layout', () {
    for (final (name, size, scale, language, theme) in [
      (
        'small phone, Chinese, dark, large text',
        kSmallPhone,
        1.3,
        LanguageSetting.zh,
        ThemeSetting.dark,
      ),
      ('small phone, English', kSmallPhone, 1.0, LanguageSetting.en, ThemeSetting.light),
      ('phone, Chinese', kPhone, 1.0, LanguageSetting.zh, ThemeSetting.light),
    ]) {
      testWidgets('does not overflow: $name', (tester) async {
        final client = await _pumpHome(
          tester,
          size: size,
          textScale: scale,
          language: language,
          theme: theme,
        );
        await client.setRecentAlias(
          'build-box',
          'A very long alias for the build machine in the lab',
        );
        await client.setRecentAlias('front-desk', 'A very long alias for the front desk machine');
        await _type(tester, 'a very');
        expect(find.byKey(const ValueKey('candidate-list')), findsOneWidget);
        expect(tester.takeException(), isNull);
        await _go(tester);
        // Two start-of-name matches: nothing connected, the list is still there.
        expect(client.mockSessions, isEmpty);
        expect(find.byKey(const ValueKey('candidate-list')), findsOneWidget);
        expect(tester.takeException(), isNull);
        await _type(tester, '没有这个设备');
        await tester.tap(_connectButton);
        await settle(tester);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('the rule for go', () {
    // What the lookup reports: how the text matched, not what the label shows.
    const mini = ConnectCandidate(
      deviceId: 'mac-mini',
      label: 'Living room',
      source: 'alias',
      matchKind: ConnectMatchKind.exact,
      matchField: ConnectMatchField.alias,
    );
    const desk = ConnectCandidate(
      deviceId: 'front-desk',
      label: 'Living room 2',
      source: 'alias',
      matchKind: ConnectMatchKind.prefix,
      matchField: ConnectMatchField.alias,
    );
    const other = ConnectCandidate(
      deviceId: 'mac-mini-2',
      label: 'Mac mini 2',
      source: 'id',
      matchKind: ConnectMatchKind.prefix,
      matchField: ConnectMatchField.deviceId,
    );

    test('the device the lookup matched exactly is the one, whatever field it was', () {
      for (final field in ConnectMatchField.values) {
        final c = ConnectCandidate(
          deviceId: 'mac-mini',
          label: 'Living room',
          source: 'alias',
          matchKind: ConnectMatchKind.exact,
          matchField: field,
        );
        final decision = decideEnter('whatever the text', [c, other]);
        expect(decision.outcome, EnterOutcome.device, reason: field.name);
        expect(decision.exact, c, reason: field.name);
      }
    });

    test('an exact match counts even when other devices start like the text', () {
      expect(decideEnter('living room', [mini, desk]).exact, mini);
    });

    test('the label is not compared: only what the lookup says counts', () {
      // The label equals the text but the lookup found only its beginning ...
      const labelled = ConnectCandidate(
        deviceId: 'mac-mini',
        label: 'Living room',
        source: 'alias',
        matchKind: ConnectMatchKind.prefix,
      );
      expect(decideEnter('living room', [labelled]).outcome, EnterOutcome.choose);
      // ... and the ID equals the text but the lookup did not say so either.
      const unknown = ConnectCandidate(deviceId: 'mac-mini', label: 'mac-mini', source: 'id');
      expect(decideEnter('mac-mini', [unknown]).outcome, EnterOutcome.typedId);
      // A device matched by its own name while its label shows an alias is exact.
      const hidden = ConnectCandidate(
        deviceId: 'mac-mini',
        label: 'Living room',
        source: 'recent',
        matchKind: ConnectMatchKind.exact,
        matchField: ConnectMatchField.deviceName,
      );
      expect(decideEnter('Mac mini (living room)', [hidden]).exact, hidden);
    });

    test('a start-of-name match is never the device: an ID-like text goes out as typed', () {
      expect(decideEnter('mac-m', [desk, other]).outcome, EnterOutcome.typedId);
      expect(decideEnter('482 907', const []).outcome, EnterOutcome.typedId);
    });

    test('a name that is not an ID asks, or is not found', () {
      expect(decideEnter('living r', [desk]).outcome, EnterOutcome.choose);
      expect(decideEnter('living r', [desk, other]).outcome, EnterOutcome.choose);
      expect(decideEnter('没有', const []).outcome, EnterOutcome.notFound);
    });

    test('two exact matches ask, whatever the text looks like', () {
      const twin = ConnectCandidate(
        deviceId: 'build-box',
        label: 'dev',
        source: 'alias',
        matchKind: ConnectMatchKind.exact,
      );
      const twin2 = ConnectCandidate(
        deviceId: 'front-desk',
        label: 'Dev',
        source: 'alias',
        matchKind: ConnectMatchKind.exact,
      );
      expect(decideEnter('dev', [twin, twin2]).outcome, EnterOutcome.choose);
    });
  });

  group('helpers', () {
    test('looksLikeDeviceId separates IDs from names', () {
      expect(looksLikeDeviceId('office-pc'), isTrue);
      expect(looksLikeDeviceId(' 482907133 '), isTrue);
      expect(looksLikeDeviceId('Mac mini'), isFalse);
      expect(looksLikeDeviceId('办公室'), isFalse);
    });

    test('typedPeerId joins digit groups and keeps everything else', () {
      expect(typedPeerId('482 907 133'), '482907133');
      expect(typedPeerId('  desk-1 '), 'desk-1');
      expect(typedPeerId('a b'), 'a b');
    });
  });
}
