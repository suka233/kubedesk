import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart';
import 'package:kd_bridge/src/native/generated/api.dart' as rust;
import 'package:kubedesk_desktop/features/rdp/rdp_tunnels.dart';
import 'package:kubedesk_desktop/features/rdp/rdp_tunnels_card.dart';

import '../../../../../flutter_packages/kd_bridge/test/native/_settings_api.dart';
import '../home/_harness.dart';

const _row = 'Remote Desktop · Office PC';

/// What the core emits, taken in by the real native client, down to the card on the home page.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late FakeSettingsApi api;
  late NativeKubeDeskClient client;

  setUp(() async {
    api = FakeSettingsApi()
      ..connectReply = const rust.SessionInfo(
        sessionId: 'tunnel',
        peerId: 'office-pc',
        peerName: 'Office PC',
        peerPlatform: 'windows',
        sas: '',
        textureId: 0,
        displays: [],
        inputAllowed: false,
        passwordSaved: false,
        cursorFollow: false,
        macShortcutMapping: false,
        remoteInputMethod: false,
        permissions: ['tunnel'],
        path: 'direct',
        workspaceCapabilities: [],
        supportsMultipleDisplays: false,
      )
      ..onFeatureCall = ((request) async => request['kind'] == 'forward_open'
          ? '{"id":"forward-0","address":"127.0.0.1:53000"}'
          : throw const rust.BridgeError(code: 'unsupported', message: ''))
      ..install();
    addTearDown(api.dispose);
    final directory = await Directory.systemTemp.createTemp('native-rdp-');
    addTearDown(() => directory.delete(recursive: true));
    for (final name in ['kubedesk/texture', 'kubedesk/maintenance']) {
      final channel = MethodChannel(name);
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'unavailable'),
      );
      addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    }
    client = NativeKubeDeskClient(serverAddress: '');
    addTearDown(client.dispose);
    await client.start(dataDir: directory.path);
  });

  testWidgets(
    'live connections show on the home page and keep the tunnel open',
    (tester) async {
      await createEnv(tester);
      final session = (await tester.runAsync(
        () => client.connect(const ConnectRequest(peerId: 'office-pc', tunnelOnly: true)),
      ))!;
      await pumpApp(tester, const RdpTunnelsCard(gap: 0));
      // On a Mac the client runs on its own: only its connections tell that it is used.
      RdpTunnels.instance.add(
        peerId: 'office-pc',
        name: 'Office PC',
        session: session,
        forward: (await tester.runAsync(
          () => session.openPortForward(remoteHost: '127.0.0.1', remotePort: 3389),
        ))!,
      );
      await settle(tester);
      expect(find.text(_row), findsOneWidget);
      expect(find.text('Waiting for you to sign in'), findsOneWidget);

      Future<void> connections(int count) async {
        api.emit(
          'forward',
          '{"handle":"forward-0","connections":$count}',
          sessionId: 'tunnel',
        );
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await settle(tester);
      }

      await connections(1);
      expect(find.text('Connected'), findsOneWidget);
      await tester.pump(kRdpIdleLimit * 2);
      expect(find.text('Connected'), findsOneWidget);
      expect(session.currentState.isClosed, isFalse);

      await connections(0);
      expect(find.text('Waiting for you to sign in'), findsOneWidget);
      await tester.pump(kRdpIdleLimit - const Duration(seconds: 2));
      expect(find.text(_row), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await settle(tester);
      expect(find.text(_row), findsNothing);
      expect(session.currentState.isClosed, isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
