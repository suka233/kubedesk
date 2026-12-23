import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/connect/connect_flow.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/settings/settings_page.dart';
import 'package:kubedesk_mobile/shell/routes.dart';

import '../../support/harness.dart';
import 'settle.dart';

/// A page with one button that starts a connection.
class _Host extends StatelessWidget {
  const _Host({required this.request, this.replace = false});

  final ConnectRequest request;
  final bool replace;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: FilledButton(
        onPressed: () => unawaited(ConnectFlow.run(context, request, replaceCurrentRoute: replace)),
        child: const Text('go'),
      ),
    ),
  );
}

Future<MockKubeDeskClient> _pump(
  WidgetTester tester,
  String peerId, {
  String? password,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
  Size size = kPhone,
  double textScale = 1,
}) => pumpMobileApp(
  tester,
  _Host(
    request: ConnectRequest(peerId: peerId, password: password),
  ),
  settings: settings,
  size: size,
  textScale: textScale,
);

Future<void> _go(WidgetTester tester) async {
  await tester.tap(find.text('go'));
  await settle(tester);
}

/// Name of the route the session page is shown on.
String? _routeNameOf(WidgetTester tester, Finder finder) =>
    ModalRoute.of(tester.element(finder))?.settings.name;

/// A client whose `connect` waits until the test lets it through.
class _GatedClient extends MockKubeDeskClient {
  _GatedClient() : super(options: const MockOptions.test());

  final Completer<void> gate = Completer<void>();
  int connectCalls = 0;
  RemoteSession? delivered;

  @override
  Future<RemoteSession> connect(ConnectRequest request, {String viewerName = 'You'}) async {
    connectCalls++;
    request.onStage?.call(SessionStateKind.waitingApproval);
    await gate.future;
    return delivered = await super.connect(request, viewerName: viewerName);
  }
}

/// A client that remembers what it was asked to connect to.
class _RecordingClient extends MockKubeDeskClient {
  _RecordingClient() : super(options: const MockOptions.test());

  final List<ConnectRequest> requests = [];

  @override
  Future<RemoteSession> connect(ConnectRequest request, {String viewerName = 'You'}) {
    requests.add(request);
    return super.connect(request, viewerName: viewerName);
  }
}

void main() {
  // A test that ends with a sheet still open leaves the static flag set.
  setUp(() => ConnectFlow.running.value = false);

  group('success', () {
    testWidgets('opens the session page on the named route', (tester) async {
      final client = await _pump(tester, 'office-pc');
      await _go(tester);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(_routeNameOf(tester, find.byType(SessionPage)), AppRoutes.sessionRouteName);
      expect(client.mockSessions.single.peerId, 'office-pc');
      expect(ConnectFlow.running.value, isFalse);
      // No sheet is left behind.
      expect(find.text('Connecting to office-pc'), findsNothing);
    });

    testWidgets('the request options reach the core', (tester) async {
      final client = await pumpMobileApp(
        tester,
        const _Host(
          request: ConnectRequest(peerId: 'mac-mini', viewOnly: true, path: ConnectPath.relay),
        ),
      );
      await _go(tester);
      expect(client.mockSessions.single.viewOnly, isTrue);
    });
  });

  group('a session that ended', () {
    Future<_RecordingClient> open(WidgetTester tester, ConnectRequest request) async {
      await pumpMobileApp(tester, _Host(request: request));
      final client = _RecordingClient();
      KubeDeskClient.instance = client;
      await client.start(dataDir: 'unused');
      await _go(tester);
      expect(find.byType(SessionPage), findsOneWidget);
      return client;
    }

    testWidgets('is connected again in place, without what was good for one time only', (
      tester,
    ) async {
      final modes = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
        call,
      ) async {
        if (call.method == 'SystemChrome.setEnabledSystemUIMode') modes.add(call.arguments);
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final client = await open(
        tester,
        const ConnectRequest(
          peerId: 'office-pc',
          password: 'typed once',
          connectCode: 'code',
          viewOnly: true,
          path: ConnectPath.relay,
        ),
      );
      client.mockSessions.single.mockEndSession(KdErrorCode.network);
      await settle(tester);
      await tester.tap(find.text('Reconnect'));
      await settle(tester);

      expect(find.byType(SessionPage), findsOneWidget);
      expect(find.text('Session ended'), findsNothing);
      expect(client.requests, hasLength(2));
      final again = client.requests.last;
      expect((again.peerId, again.viewOnly, again.path), ('office-pc', true, ConnectPath.relay));
      expect((again.password, again.connectCode), (null, ''));
      expect(client.mockSessions.last.currentState.isClosed, isFalse);
      // The page that went away did not bring the system bars back.
      expect(modes.last, 'SystemUiMode.immersiveSticky');

      // It took the place of the old page, and can be connected again as well.
      client.mockSessions.last.mockEndSession(KdErrorCode.network);
      await settle(tester);
      expect(find.text('Reconnect'), findsOneWidget);
      await tester.tap(find.text('Back to home'));
      await settle(tester);
      expect(find.byType(SessionPage), findsNothing);
      expect(find.text('go'), findsOneWidget);
      expect(modes.last, 'SystemUiMode.edgeToEdge');
    });

    testWidgets('stays on its page when connecting again fails or is cancelled', (tester) async {
      final client = await open(tester, const ConnectRequest(peerId: 'office-pc'));
      client.mockSessions.single.mockEndSession(KdErrorCode.connectionLost);
      await settle(tester);
      client.failNextConnect(const KdError(KdErrorCode.offline));
      await tester.tap(find.text('Reconnect'));
      await settle(tester);
      expect(find.text('Device is offline'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await settle(tester);
      expect(find.text('Session ended'), findsOneWidget);
      expect(find.text('Reconnect'), findsOneWidget);
    });

    for (final reason in [KdErrorCode.disconnectedByHost, KdErrorCode.endedByPolicy]) {
      testWidgets('is not offered again at once after $reason', (tester) async {
        final client = await open(tester, const ConnectRequest(peerId: 'office-pc'));
        client.mockSessions.single.mockEndSession(reason);
        await settle(tester);
        expect(find.text('Session ended'), findsOneWidget);
        expect(find.text('Reconnect'), findsNothing);
      });
    }
  });

  group('progress', () {
    testWidgets('shows the stage and can be cancelled; a late session is closed', (tester) async {
      await pumpMobileApp(
        tester,
        const _Host(request: ConnectRequest(peerId: 'office-pc')),
      );
      final gated = _GatedClient();
      KubeDeskClient.instance = gated;
      await gated.start(dataDir: 'unused');

      await _go(tester);
      expect(find.text('Connecting to office-pc'), findsOneWidget);
      expect(find.text('Waiting for the other side to accept…'), findsOneWidget);
      expect(ConnectFlow.running.value, isTrue);

      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(find.text('Connecting to office-pc'), findsNothing);
      expect(find.byType(SessionPage), findsNothing);
      expect(ConnectFlow.running.value, isFalse);

      // The core finishes after the user gave up: the session must not leak.
      gated.gate.complete();
      await settle(tester);
      expect(gated.delivered, isNotNull);
      expect(gated.delivered!.currentState.isClosed, isTrue);
      expect(find.byType(SessionPage), findsNothing);
    });

    testWidgets('the system back button cancels as well', (tester) async {
      await pumpMobileApp(
        tester,
        const _Host(request: ConnectRequest(peerId: 'office-pc')),
      );
      final gated = _GatedClient();
      KubeDeskClient.instance = gated;
      await gated.start(dataDir: 'unused');

      await _go(tester);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('Connecting to office-pc'), findsNothing);
      expect(ConnectFlow.running.value, isFalse);
    });

    testWidgets('a second request while one is running is ignored', (tester) async {
      await pumpMobileApp(
        tester,
        const _Host(request: ConnectRequest(peerId: 'office-pc')),
      );
      final gated = _GatedClient();
      KubeDeskClient.instance = gated;
      await gated.start(dataDir: 'unused');

      final context = tester.element(find.text('go'));
      unawaited(ConnectFlow.run(context, const ConnectRequest(peerId: 'office-pc')));
      await settle(tester, steps: 2);
      unawaited(ConnectFlow.run(context, const ConnectRequest(peerId: 'mac-mini')));
      await settle(tester, steps: 2);
      expect(gated.connectCalls, 1);

      gated.gate.complete();
      await settle(tester);
      expect(find.byType(SessionPage), findsOneWidget);
    });
  });

  group('errors', () {
    final cases = <(String, String, bool)>[
      // peer ID, sheet title, offers a retry
      ('offline', 'Device is offline', true),
      ('notfound', 'Device not found', false),
      ('reject', 'Connection declined', true),
      ('pending-approval', 'This device is not approved yet', true),
      ('timeout', 'No answer', true),
      ('ratelimit', 'Too many attempts', true),
      ('network', 'Network problem', true),
    ];
    for (final (peer, title, retry) in cases) {
      testWidgets('$peer explains itself', (tester) async {
        await _pump(tester, peer);
        await _go(tester);
        expect(find.text(title), findsOneWidget);
        expect(find.text('Retry'), retry ? findsOneWidget : findsNothing);
        expect(find.text('Close'), findsOneWidget);
        expect(find.byType(SessionPage), findsNothing);

        await tester.tap(find.text('Close'));
        await settle(tester);
        expect(find.text(title), findsNothing);
        expect(ConnectFlow.running.value, isFalse);
      });
    }

    // What a Linux computer says when it cannot take the connection: the title of the sheet and
    // whether it offers to try again.
    final linuxCases = <(String, String)>[
      (KdErrorCode.linuxWaylandSignIn, 'The sign-in screen can’t be controlled'),
      (KdErrorCode.linuxTextConsole, 'The computer is at a text console'),
      (KdErrorCode.linuxNoGraphicalSession, 'There is no desktop to control'),
      (KdErrorCode.linuxDesktopHelperPending, 'The desktop is getting ready'),
      (KdErrorCode.linuxDesktopConfirmationUnavailable, 'No one can confirm this connection'),
    ];
    for (final (code, title) in linuxCases) {
      testWidgets('$code gets its own sheet, with a retry', (tester) async {
        final client = await _pump(tester, 'office-pc');
        client.failNextConnect(KdError(code, 'test'));
        await _go(tester);
        expect(find.text(title), findsOneWidget);
        expect(find.text('Could not connect'), findsNothing);
        expect(find.text('Retry'), findsOneWidget);
        expect(find.text('Close'), findsOneWidget);
        expect(find.byType(SessionPage), findsNothing);

        await tester.tap(find.text('Close'));
        await settle(tester);
        expect(find.text(title), findsNothing);
        expect(ConnectFlow.running.value, isFalse);
      });
    }

    testWidgets('a Linux refusal reads in Chinese too, and Retry connects once it is over', (
      tester,
    ) async {
      final client = await _pump(
        tester,
        'office-pc',
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      client.failNextConnect(const KdError(KdErrorCode.linuxDesktopHelperPending));
      await _go(tester);
      expect(find.text('对方桌面正在准备'), findsOneWidget);
      expect(find.text('请稍等片刻后重试。'), findsOneWidget);

      await tester.tap(find.text('重试'));
      await settle(tester);
      expect(find.byType(SessionPage), findsOneWidget);
    });

    testWidgets('a device waiting for approval gets its own explanation', (tester) async {
      final client = await _pump(tester, 'office-pc');
      client.failNextConnect(const KdError(KdErrorCode.pendingApproval));
      await _go(tester);
      expect(find.text('This device is not approved yet'), findsOneWidget);
      expect(find.textContaining('requires device approval'), findsOneWidget);
      expect(find.textContaining('approve it in the admin console'), findsOneWidget);
      expect(find.text('Connection declined'), findsNothing);
    });

    testWidgets('a device the server disabled is told so, without a retry', (tester) async {
      final client = await _pump(tester, 'office-pc');
      client.failNextConnect(const KdError(KdErrorCode.blocked));
      await _go(tester);
      expect(find.text('Disabled by the server'), findsOneWidget);
      expect(find.textContaining('has been disabled by the server'), findsOneWidget);
      expect(find.textContaining('office-pc'), findsWidgets);
      expect(find.text('If you have questions, contact the server administrator.'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      expect(find.text('Could not connect'), findsNothing);
      expect(find.byType(SessionPage), findsNothing);
    });

    testWidgets('a block reads in Chinese too', (tester) async {
      final client = await _pump(
        tester,
        'office-pc',
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      client.failNextConnect(const KdError(KdErrorCode.blocked));
      await _go(tester);
      expect(find.text('已被服务器停用'), findsOneWidget);
      expect(find.text('如有疑问，请联系服务器管理员。'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
    });

    testWidgets('too many attempts no longer promises a minute', (tester) async {
      await _pump(tester, 'ratelimit');
      await _go(tester);
      expect(find.text('Too many attempts'), findsOneWidget);
      expect(find.textContaining('minute'), findsNothing);
      expect(
        find.text(
          'Please wait a while before trying again. If this keeps happening, contact the server '
          'administrator.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('an unexpected error code is shown with its code', (tester) async {
      final client = await _pump(tester, 'office-pc');
      client.failNextConnect(const KdError('weird_thing'));
      await _go(tester);
      expect(find.text('Could not connect'), findsOneWidget);
      expect(find.textContaining('weird_thing'), findsOneWidget);
    });

    testWidgets('retry runs the attempt again', (tester) async {
      final client = await _pump(tester, 'office-pc');
      client.failNextConnect(const KdError(KdErrorCode.network));
      await _go(tester);
      expect(find.text('Network problem'), findsOneWidget);

      await tester.tap(find.text('Retry'));
      await settle(tester);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(client.mockSessions, hasLength(1));
    });

    testWidgets('a server key mismatch offers the server settings', (tester) async {
      await _pump(tester, 'srvkey');
      await _go(tester);
      expect(find.text('Server identity does not match'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);

      await tester.tap(find.text('Open server settings'));
      await settle(tester);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(ConnectFlow.running.value, isFalse);
    });

    testWidgets('sheets fit a small phone with large text', (tester) async {
      await _pump(tester, 'offline', size: kSmallPhone, textScale: 1.3);
      await _go(tester);
      expect(find.text('Device is offline'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('password', () {
    testWidgets('asks for it, shows "wrong" the second time, then connects', (tester) async {
      final client = await _pump(tester, 'pw-1');
      await _go(tester);
      expect(find.text('Password required'), findsOneWidget);

      // Not accepted while empty.
      expect(
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Connect')).onPressed,
        isNull,
      );
      await tester.enterText(find.byType(TextField), 'nope');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
      await settle(tester);
      expect(find.text('Wrong password'), findsOneWidget);
      expect(find.textContaining('not accepted'), findsOneWidget);

      await tester.enterText(find.byType(TextField), MockKubeDeskClient.peerPassword);
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
      await settle(tester);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(client.mockSessions.single.peerId, 'pw-1');
    });

    testWidgets('can show the password and be cancelled', (tester) async {
      await _pump(tester, 'pw-1');
      await _go(tester);
      expect(tester.widget<TextField>(find.byType(TextField)).obscureText, isTrue);
      await tester.tap(find.byTooltip('Show password'));
      await tester.pump();
      expect(tester.widget<TextField>(find.byType(TextField)).obscureText, isFalse);

      await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
      await settle(tester);
      expect(find.text('Password required'), findsNothing);
      expect(find.byType(SessionPage), findsNothing);
      expect(ConnectFlow.running.value, isFalse);
    });

    testWidgets('a supplied password is used at once', (tester) async {
      final client = await _pump(tester, 'pw-1', password: MockKubeDeskClient.peerPassword);
      await _go(tester);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(client.mockSessions, hasLength(1));
    });
  });

  group('changed device key', () {
    testWidgets('needs the checkbox before "Connect anyway"', (tester) async {
      final client = await _pump(tester, 'keychanged');
      await _go(tester);
      expect(find.text('Device identity changed'), findsOneWidget);

      Finder anyway() => find.widgetWithText(FilledButton, 'Connect anyway');
      expect(tester.widget<FilledButton>(anyway()).onPressed, isNull);

      await tester.tap(find.byKey(const ValueKey('key-confirm')));
      await tester.pump();
      expect(tester.widget<FilledButton>(anyway()).onPressed, isNotNull);

      await tester.tap(anyway());
      await settle(tester);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(client.mockSessions.single.peerId, 'keychanged');
    });

    testWidgets('cancel connects to nothing', (tester) async {
      final client = await _pump(tester, 'keychanged');
      await _go(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Cancel'));
      await settle(tester);
      expect(find.byType(SessionPage), findsNothing);
      expect(client.mockSessions, isEmpty);
      expect(ConnectFlow.running.value, isFalse);
    });

    testWidgets('tapping outside closes the warning without connecting', (tester) async {
      await _pump(tester, 'keychanged');
      await _go(tester);
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
      expect(find.byType(SessionPage), findsNothing);
      expect(ConnectFlow.running.value, isFalse);
    });
  });

  group('replacing the current route', () {
    testWidgets('going back from the session returns to the page below the scanner', (
      tester,
    ) async {
      await pumpMobileApp(
        tester,
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const Scaffold(
                      body: _Host(request: ConnectRequest(peerId: 'office-pc'), replace: true),
                    ),
                  ),
                ),
                child: const Text('open scanner'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open scanner'));
      await settle(tester);
      expect(find.text('go'), findsOneWidget);

      await tester.tap(find.text('go'));
      await settle(tester);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(_routeNameOf(tester, find.byType(SessionPage)), AppRoutes.sessionRouteName);

      Navigator.of(tester.element(find.byType(SessionPage))).pop();
      await settle(tester);
      expect(find.text('open scanner'), findsOneWidget);
      expect(find.text('go'), findsNothing);
    });
  });

  testWidgets('Chinese texts in the error sheet', (tester) async {
    await _pump(
      tester,
      'offline',
      settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
    );
    await _go(tester);
    expect(find.text('对方设备不在线'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });
}
