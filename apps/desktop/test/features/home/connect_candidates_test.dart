import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/home/connect_card.dart';
import 'package:kubedesk_desktop/features/home/connect_suggestions.dart';

import '_connect_harness.dart';
import '_harness.dart' show idField, pumpApp, settle, submitField, typeId;

Finder _row(String id) => find.byKey(ValueKey('candidate-$id'));
Finder _list() => find.byKey(const ValueKey('connect-suggestions-list'));

/// Gives two recent devices the same alias, so one name matches both.
Future<void> _twoDevicesCalledLab(WidgetTester tester, ConnectEnv env) async {
  await tester.runAsync(() async {
    await env.client.setRecentAlias('office-pc', 'Lab');
    await env.client.setRecentAlias('front-desk', 'Lab');
  });
}

/// The connect card wired like the home page wires it, without the rest of the page.
class _CardHost extends StatefulWidget {
  const _CardHost();

  @override
  State<_CardHost> createState() => _CardHostState();
}

class _CardHostState extends State<_CardHost> {
  final TextEditingController _id = TextEditingController();
  final FocusNode _focus = FocusNode();
  bool _viewOnly = false;
  ConnectPath _path = ConnectPath.auto;

  @override
  void dispose() {
    _id.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _connect(String id, {ResolveConnectPeer? resolvePeer}) {
    if (joinsAsGuest(id)) {
      unawaited(ConnectFlow.runGuest(context, id));
      return;
    }
    unawaited(
      ConnectFlow.run(
        context,
        ConnectRequest(peerId: id, path: _path, viewOnly: _viewOnly),
        resolvePeer: resolvePeer,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.all(16),
    child: Align(
      alignment: Alignment.topCenter,
      child: SizedBox(
        width: 560,
        child: ConnectCard(
          controller: _id,
          focusNode: _focus,
          viewOnly: _viewOnly,
          path: _path,
          onViewOnlyChanged: (v) => setState(() => _viewOnly = v),
          onPathChanged: (p) => setState(() => _path = p),
          onConnect: _connect,
        ),
      ),
    ),
  );
}

Future<void> _pumpHome(WidgetTester tester, {Size size = const Size(1100, 760)}) =>
    pumpApp(tester, const _CardHost(), size: size);

void main() {
  group('matching devices while typing', () {
    testWidgets('a lookup runs after a short pause and the list shows the device', (tester) async {
      final env = await createConnectEnv(tester);
      await _pumpHome(tester);

      await typeId(tester, 'design');
      // Nothing is asked while the user is still typing.
      expect(env.client.lookups, isEmpty);
      await letLookupFinish(tester);

      expect(env.client.lookups, ['design']);
      expect(_list(), findsOneWidget);
      expect(_row('design-imac'), findsOneWidget);
      final row = find.descendant(of: _row('design-imac'), matching: find.byType(Text));
      final texts = tester.widgetList<Text>(row).map((t) => t.data).toList();
      expect(texts, containsAll(['Design iMac', 'design-imac', 'ID', 'Online']));
      expect(find.text('1 matching device'), findsOneWidget);
    });

    testWidgets('an empty field asks nothing and shows no list', (tester) async {
      final env = await createConnectEnv(tester);
      await _pumpHome(tester);
      await tester.tap(idField());
      await letLookupFinish(tester);
      expect(env.client.lookups, isEmpty);
      expect(_list(), findsNothing);
    });

    testWidgets('a guest link bypasses the lookup', (tester) async {
      final env = await createConnectEnv(tester);
      await _pumpHome(tester);
      await typeId(tester, 'https://example.com/g/abc123');
      await letLookupFinish(tester);
      expect(env.client.lookups, isEmpty);
      expect(_list(), findsNothing);
      expect(find.text('No matching device. Enter connects with the ID you typed.'), findsNothing);
    });

    testWidgets('an answer for earlier text is dropped', (tester) async {
      final env = await createConnectEnv(tester);
      final slow = Completer<List<ConnectCandidate>>();
      final fast = Completer<List<ConnectCandidate>>();
      env.client.held['de'] = slow;
      env.client.held['des'] = fast;
      await _pumpHome(tester);

      await typeId(tester, 'de');
      await tester.pump(const Duration(milliseconds: 200));
      await typeId(tester, 'des');
      await tester.pump(const Duration(milliseconds: 200));
      expect(env.client.lookups, ['de', 'des']);

      fast.complete(const [
        ConnectCandidate(deviceId: 'design-imac', label: 'Design iMac', source: 'id'),
      ]);
      await tester.pump();
      slow.complete(const [ConnectCandidate(deviceId: 'old-device', label: 'Old', source: 'id')]);
      await tester.pump();

      expect(_row('design-imac'), findsOneWidget);
      expect(_row('old-device'), findsNothing);
    });

    testWidgets('this computer is never offered as a target', (tester) async {
      final env = await createConnectEnv(tester);
      final own = env.client.localDevice.id!;
      final held = Completer<List<ConnectCandidate>>();
      env.client.held['stu'] = held;
      await _pumpHome(tester);
      await typeId(tester, 'stu');
      await tester.pump(const Duration(milliseconds: 200));
      held.complete([
        ConnectCandidate(deviceId: own, label: 'Studio Mac', source: 'myDevice', online: true),
        const ConnectCandidate(deviceId: 'studio-box', label: 'Studio box', source: 'recent'),
      ]);
      await tester.pump();
      expect(_row(own), findsNothing);
      expect(_row('studio-box'), findsOneWidget);
    });

    testWidgets('a failing lookup hides the list quietly', (tester) async {
      final env = await createConnectEnv(tester);
      final failing = Completer<List<ConnectCandidate>>();
      env.client.held['off'] = failing;
      await _pumpHome(tester);
      await typeId(tester, 'off');
      await tester.pump(const Duration(milliseconds: 200));
      failing.completeError(const KdError(KdErrorCode.network));
      await tester.pump();
      expect(_list(), findsNothing);
      expect(find.textContaining('No matching device'), findsNothing);
    });

    testWidgets('Esc closes the list and the next edit opens it again', (tester) async {
      await createConnectEnv(tester);
      await _pumpHome(tester);
      await typeId(tester, 'design');
      await letLookupFinish(tester);
      expect(_list(), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(_list(), findsNothing);

      await typeId(tester, 'design-');
      await letLookupFinish(tester);
      expect(_list(), findsOneWidget);
    });

    testWidgets('a click elsewhere closes the list', (tester) async {
      await createConnectEnv(tester);
      await _pumpHome(tester);
      await typeId(tester, 'design');
      await letLookupFinish(tester);
      expect(_list(), findsOneWidget);
      await tester.tapAt(const Offset(40, 700));
      await tester.pump();
      expect(_list(), findsNothing);
    });

    testWidgets('the list stays away while a connection runs', (tester) async {
      await createConnectEnv(tester);
      await _pumpHome(tester);
      await typeId(tester, 'design');
      await letLookupFinish(tester);
      expect(_list(), findsOneWidget);
      ConnectFlow.running.value = true;
      await tester.pump();
      expect(_list(), findsNothing);
      ConnectFlow.running.value = false;
      await tester.pump();
      expect(_list(), findsOneWidget);
    });

    testWidgets('no match shows a calm note, and an ID-like text still connects', (tester) async {
      final env = await createConnectEnv(tester);
      await _pumpHome(tester);
      await typeId(tester, 'zzz-9');
      await letLookupFinish(tester);
      expect(
        find.text('No matching device. Enter connects with the ID you typed.'),
        findsOneWidget,
      );

      await submitField(tester);
      await settle(tester);
      expect(env.client.requests.single.peerId, 'zzz-9');
    });
  });

  group('Enter and clicks', () {
    testWidgets('Enter does not connect to a device that only starts like the text', (
      tester,
    ) async {
      final env = await createConnectEnv(tester);
      await _pumpHome(tester);
      // "design" is the start of the ID "design-imac": that is not what was typed.
      await typeId(tester, 'design');
      // Enter straight away: the pending lookup is settled first.
      await submitField(tester);
      await settle(tester);
      expect(env.client.requests.single.peerId, 'design');
      expect(tester.widget<TextField>(idField()).controller!.text, 'design');
    });

    testWidgets('a name that only starts like the text keeps the list and asks to pick', (
      tester,
    ) async {
      final env = await createConnectEnv(tester);
      await tester.runAsync(() => env.client.setRecentAlias('office-pc', 'Lab Rat'));
      await _pumpHome(tester);
      await typeId(tester, 'lab r');
      await letLookupFinish(tester);
      expect(_row('office-pc'), findsOneWidget);
      expect(find.text('1 matching device'), findsOneWidget);

      await submitField(tester);
      await settle(tester);
      expect(env.client.requests, isEmpty);
      expect(_list(), findsOneWidget);
      // Nothing is highlighted for the user, and the footer says what to do.
      expect(find.text('Not an exact match. Pick the device you mean.'), findsOneWidget);
      expect(find.textContaining('No device named'), findsNothing);

      // Typing again takes the prompt away.
      await typeId(tester, 'lab ra');
      await letLookupFinish(tester);
      expect(find.text('Not an exact match. Pick the device you mean.'), findsNothing);
    });

    testWidgets('with the arrow keys the row is chosen, even when it only starts like the text', (
      tester,
    ) async {
      final env = await createConnectEnv(tester);
      await tester.runAsync(() => env.client.setRecentAlias('office-pc', 'Lab Rat'));
      await _pumpHome(tester);
      await typeId(tester, 'lab r');
      await letLookupFinish(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await submitField(tester);
      await settle(tester);
      expect(env.client.requests.single.peerId, 'office-pc');
    });

    testWidgets('a click on a row that only starts like the text connects to it', (tester) async {
      final env = await createConnectEnv(tester);
      await tester.runAsync(() => env.client.setRecentAlias('office-pc', 'Lab Rat'));
      await _pumpHome(tester);
      await typeId(tester, 'lab r');
      await letLookupFinish(tester);
      await tester.tap(_row('office-pc'));
      await settle(tester);
      expect(env.client.requests.single.peerId, 'office-pc');
    });

    testWidgets('the one device whose alias is exactly the text connects, case and spaces aside', (
      tester,
    ) async {
      final env = await createConnectEnv(tester);
      await tester.runAsync(() => env.client.setRecentAlias('office-pc', 'Lab Rat'));
      await _pumpHome(tester);
      await typeId(tester, '  LAB rat ');
      await submitField(tester);
      await settle(tester);
      expect(env.client.requests.single.peerId, 'office-pc');
      expect(tester.widget<TextField>(idField()).controller!.text, 'office-pc');
    });

    testWidgets('the one device whose name is exactly the text connects', (tester) async {
      final env = await createConnectEnv(tester);
      await _pumpHome(tester);
      await typeId(tester, 'office pc');
      await submitField(tester);
      await settle(tester);
      expect(env.client.requests.single.peerId, 'office-pc');
    });

    testWidgets('a device found by its own name still counts when its row shows the alias', (
      tester,
    ) async {
      final env = await createConnectEnv(tester);
      await tester.runAsync(() => env.client.setRecentAlias('office-pc', 'Lab Rat'));
      await _pumpHome(tester);
      // "Office PC" is the name the device reports; the row says "Lab Rat".
      await typeId(tester, 'Office PC');
      await letLookupFinish(tester);
      expect(
        find.descendant(of: _row('office-pc'), matching: find.text('Lab Rat')),
        findsOneWidget,
      );
      await submitField(tester);
      await settle(tester);
      expect(env.client.requests.single.peerId, 'office-pc');
    });

    testWidgets('an exact match connects even when other devices start like the text', (
      tester,
    ) async {
      final env = await createConnectEnv(tester);
      await tester.runAsync(() async {
        await env.client.setRecentAlias('office-pc', 'Lab Rat');
        await env.client.setRecentAlias('front-desk', 'Lab Rat 2');
      });
      await _pumpHome(tester);
      await typeId(tester, 'lab rat');
      await letLookupFinish(tester);
      expect(_row('front-desk'), findsOneWidget);
      await submitField(tester);
      await settle(tester);
      expect(env.client.requests.single.peerId, 'office-pc');
    });

    testWidgets('the options of the card reach the request', (tester) async {
      final env = await createConnectEnv(tester);
      await _pumpHome(tester);
      await tester.tap(find.text('View only'));
      await tester.tap(find.text('Relay'));
      await tester.pump();
      await typeId(tester, 'design');
      await letLookupFinish(tester);
      await tester.tap(_row('design-imac'));
      await settle(tester);
      final request = env.client.requests.single;
      expect(request.peerId, 'design-imac');
      expect(request.viewOnly, isTrue);
      expect(request.path, ConnectPath.relay);
    });

    testWidgets('Enter does not connect while several devices match', (tester) async {
      final env = await createConnectEnv(tester);
      await _twoDevicesCalledLab(tester, env);
      await _pumpHome(tester);
      await typeId(tester, 'lab');
      await letLookupFinish(tester);
      expect(_row('front-desk'), findsOneWidget);
      expect(_row('office-pc'), findsOneWidget);

      await submitField(tester);
      await settle(tester);
      expect(env.client.requests, isEmpty);
      // The list stays, no row is picked for the user, and the footer says what to do.
      expect(_list(), findsOneWidget);
      expect(find.text('Several devices match. Choose one.'), findsOneWidget);
    });

    testWidgets(
      'names that match several devices are told apart by ID and can be chosen with the keys',
      (tester) async {
        final env = await createConnectEnv(tester);
        await _twoDevicesCalledLab(tester, env);
        await _pumpHome(tester);
        await typeId(tester, 'lab');
        await letLookupFinish(tester);

        // Both rows carry the same name, so the IDs are what differs.
        expect(find.descendant(of: _row('front-desk'), matching: find.text('Lab')), findsOneWidget);
        expect(find.descendant(of: _row('office-pc'), matching: find.text('Lab')), findsOneWidget);
        expect(
          find.descendant(of: _row('front-desk'), matching: find.text('front-desk')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: _row('office-pc'), matching: find.text('office-pc')),
          findsOneWidget,
        );
        expect(
          find.text('Several devices match. Choose one.'),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); // first row
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); // second row
        await tester.pump();
        await submitField(tester);
        await settle(tester);
        expect(env.client.requests.single.peerId, 'office-pc');
      },
    );

    testWidgets('the arrow keys wrap around', (tester) async {
      final env = await createConnectEnv(tester);
      await _twoDevicesCalledLab(tester, env);
      await _pumpHome(tester);
      await typeId(tester, 'lab');
      await letLookupFinish(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp); // last row
      await tester.pump();
      await submitField(tester);
      await settle(tester);
      expect(env.client.requests.single.peerId, 'office-pc');
    });

    testWidgets('a click on a row connects to that device', (tester) async {
      final env = await createConnectEnv(tester);
      await _twoDevicesCalledLab(tester, env);
      await _pumpHome(tester);
      await typeId(tester, 'lab');
      await letLookupFinish(tester);
      await tester.tap(_row('front-desk'));
      await settle(tester);
      expect(env.client.requests.single.peerId, 'front-desk');
      expect(_list(), findsNothing);
    });

    testWidgets('an exact name wins over longer matches', (tester) async {
      final env = await createConnectEnv(tester);
      await tester.runAsync(() async {
        await env.client.setRecentAlias('office-pc', 'Lab');
        await env.client.setRecentAlias('front-desk', 'Lab 2');
      });
      await _pumpHome(tester);
      await typeId(tester, 'lab');
      await submitField(tester);
      await settle(tester);
      expect(env.client.requests.single.peerId, 'office-pc');
    });

    testWidgets('text with spaces that matches nothing is explained, not sent', (tester) async {
      final env = await createConnectEnv(tester);
      await _pumpHome(tester);
      await typeId(tester, 'no such box');
      await submitField(tester);
      await settle(tester);
      expect(env.client.requests, isEmpty);
      expect(
        find.text('No device named “no such box”. Check the name, or type the device ID.'),
        findsOneWidget,
      );
      // Editing clears the note.
      await typeId(tester, 'no such bo');
      expect(find.textContaining('No device named'), findsNothing);
    });

    testWidgets('spaces around an ID are trimmed when it connects', (tester) async {
      final env = await createConnectEnv(tester);
      await _pumpHome(tester);
      await typeId(tester, '  zzz-9  ');
      await submitField(tester);
      await settle(tester);
      expect(env.client.requests.single.peerId, 'zzz-9');
    });

    testWidgets('the button behaves like Enter', (tester) async {
      final env = await createConnectEnv(tester);
      await _twoDevicesCalledLab(tester, env);
      await _pumpHome(tester);
      await typeId(tester, 'lab');
      await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
      await settle(tester);
      expect(env.client.requests, isEmpty);
      expect(_list(), findsOneWidget);
    });
  });

  group('the platform of each row', () {
    testWidgets('is the icon of the row, from what the lookup knows', (tester) async {
      await createConnectEnv(tester);
      await _pumpHome(tester);
      await typeId(tester, 'm');
      await letLookupFinish(tester);
      expect(
        find.descendant(of: _row('mac-mini'), matching: find.byIcon(Icons.laptop_mac_rounded)),
        findsOneWidget,
      );
      await typeId(tester, 'off');
      await letLookupFinish(tester);
      expect(
        find.descendant(of: _row('office-pc'), matching: find.byIcon(Icons.window_rounded)),
        findsOneWidget,
      );
    });

    testWidgets('a device of unknown platform gets the plain device icon, a known one its own', (
      tester,
    ) async {
      final env = await createConnectEnv(tester);
      env.client.held['qq'] = Completer()
        ..complete(const [
          ConnectCandidate(deviceId: 'qq-1', label: 'QQ', source: 'id'),
          ConnectCandidate(
            deviceId: 'qq-2',
            label: 'QQ phone',
            source: 'id',
            platform: DevicePlatform.android,
          ),
        ]);
      await _pumpHome(tester);
      await typeId(tester, 'qq');
      await letLookupFinish(tester);
      expect(
        find.descendant(of: _row('qq-1'), matching: find.byIcon(Icons.devices_other_rounded)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _row('qq-2'), matching: find.byIcon(Icons.phone_android_rounded)),
        findsOneWidget,
      );
      expect(tester.getSemantics(_row('qq-2')).label, contains('Android'));
    });
  });

  group('the rule for Enter', () {
    ConnectCandidate hit(String id, ConnectMatchKind? kind, {String label = ''}) =>
        ConnectCandidate(
          deviceId: id,
          label: label.isEmpty ? id : label,
          source: 'alias',
          matchKind: kind,
        );

    test('the one exact match is the device, wherever the lookup found it', () {
      final exact = hit('office-pc', ConnectMatchKind.exact, label: 'Lab Rat');
      final decision = decideEnter('Office PC', [
        exact,
        hit('front-desk', ConnectMatchKind.prefix),
      ]);
      expect(decision.outcome, EnterOutcome.device);
      expect(decision.exact, exact);
    });

    test('the label and the ID are not compared, only the kind of match', () {
      // The label is the text, but the lookup says it matched the beginning only.
      expect(
        decideEnter('lab rat', [
          hit('office-pc', ConnectMatchKind.prefix, label: 'Lab Rat'),
        ]).outcome,
        EnterOutcome.choose,
      );
      // The ID is the text, and the lookup did not say how it matched.
      expect(decideEnter('office-pc', [hit('office-pc', null)]).outcome, EnterOutcome.typedId);
    });

    test('two exact matches ask; start-of-name matches ask or go out as typed', () {
      expect(
        decideEnter('dev', [
          hit('a', ConnectMatchKind.exact, label: 'dev'),
          hit('b', ConnectMatchKind.exact, label: 'Dev'),
        ]).outcome,
        EnterOutcome.choose,
      );
      expect(
        decideEnter('office', [hit('office-pc', ConnectMatchKind.prefix)]).outcome,
        EnterOutcome.typedId,
      );
      expect(
        decideEnter('office p', [hit('office-pc', ConnectMatchKind.prefix)]).outcome,
        EnterOutcome.choose,
      );
      expect(decideEnter('没有', const []).outcome, EnterOutcome.notFound);
    });
  });

  group('layout', () {
    Future<void> pumpCard(WidgetTester tester, double width, {Brightness? dark}) async {
      final controller = TextEditingController();
      final focus = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);
      await pumpApp(
        tester,
        Padding(
          padding: const EdgeInsets.all(16),
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: ConnectCard(
                controller: controller,
                focusNode: focus,
                viewOnly: false,
                path: ConnectPath.auto,
                onViewOnlyChanged: (_) {},
                onPathChanged: (_) {},
                onConnect: (_, {resolvePeer}) {},
              ),
            ),
          ),
        ),
        size: Size(width + 32, 640),
      );
    }

    testWidgets('a 440 px wide card keeps the list inside it', (tester) async {
      final env = await createConnectEnv(tester);
      await _twoDevicesCalledLab(tester, env);
      await pumpCard(tester, 440);
      await tester.enterText(find.byType(TextField), 'lab');
      await letLookupFinish(tester);
      expect(_list(), findsOneWidget);
      final list = tester.getRect(find.byKey(const ValueKey('connect-suggestions-list')));
      expect(list.left, greaterThanOrEqualTo(16));
      expect(list.right, lessThanOrEqualTo(16 + 440));
      expect(tester.takeException(), isNull);
    });

    testWidgets('Chinese, dark, narrow: no overflow', (tester) async {
      final env = await createConnectEnv(
        tester,
        settings: const AppSettings(
          serverAddress: 'https://example.com',
          theme: ThemeSetting.dark,
          language: LanguageSetting.zh,
        ),
      );
      await tester.runAsync(() async {
        await env.client.setRecentAlias('office-pc', '办公室的电脑');
        await env.client.setRecentAlias('front-desk', '办公室的电脑');
      });
      await pumpCard(tester, 380);
      await tester.enterText(find.byType(TextField), '办公室');
      await letLookupFinish(tester);
      expect(find.text('办公室的电脑'), findsNWidgets(2));
      expect(find.text('↑↓ 选择 · ↵ 连接'), findsOneWidget);
      expect(tester.takeException(), isNull);
      // A name without a match says so instead of connecting.
      await tester.enterText(find.byType(TextField), '不存在的设备');
      await letLookupFinish(tester);
      expect(find.text('没有匹配的设备。'), findsOneWidget);
    });
  });
}
