import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/rdp/rdp_client.dart';
import 'package:kubedesk_desktop/features/rdp/rdp_open.dart';
import 'package:kubedesk_desktop/features/rdp/rdp_tunnels.dart';
import 'package:kubedesk_desktop/features/rdp/rdp_tunnels_card.dart';
import 'package:kubedesk_desktop/util/desktop_process.dart';
import 'package:kubedesk_desktop/util/open_link.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../home/_harness.dart';

const _row = 'Remote Desktop · Office PC';

/// Keeps the sessions it hands out.
class _Client extends SpyClient {
  _Client({super.options});

  final sessions = <MockRemoteSession>[];

  /// Ends every attempt to connect with this.
  KdError? refusal;

  @override
  Future<RemoteSession> connect(ConnectRequest request, {String viewerName = 'You'}) async {
    if (refusal case final error?) throw error;
    final session = await super.connect(request, viewerName: viewerName);
    sessions.add(session as MockRemoteSession);
    return session;
  }
}

/// Stands in for the programs of the system: remembers what was started, and
/// ends a program when the test says so.
class _Programs {
  _Programs() {
    desktopProcess = (executable, arguments) {
      started.add([executable, ...arguments]);
      if (failure case final error?) return Future.error(error);
      final exit = Completer<ProcessResult>();
      _running.add(exit);
      if (exitCode case final code?) exit.complete(ProcessResult(1, code, '', ''));
      return exit.future;
    };
    addTearDown(() => desktopProcess = Process.run);
  }

  final started = <List<String>>[];
  final _running = <Completer<ProcessResult>>[];

  /// Ends every program at once with this; null leaves them running.
  int? exitCode;
  Object? failure;

  void close() => _running.removeAt(0).complete(ProcessResult(1, 0, '', ''));
}

Future<_Client> _pump(
  WidgetTester tester, {
  bool explained = true,
  RemotePortStatus port = RemotePortStatus.open,
}) async {
  final env = await createEnv(
    tester,
    settings: AppSettings(
      serverAddress: 'https://example.com',
      remoteDesktopExplained: explained,
    ),
    createClient: (options) => _Client(
      options: MockOptions.test(
        initialSettings: options.initialSettings,
        remotePortStatus: port,
      ),
    ),
  );
  addTearDown(() async {
    for (final tunnel in RdpTunnels.instance.all) {
      await tunnel.close();
    }
  });
  await pumpApp(
    tester,
    Column(
      children: [
        const RdpTunnelsCard(gap: 0),
        Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                unawaited(openWithRdp(context, peerId: 'office-pc', name: 'Office PC')),
            child: const Text('Go'),
          ),
        ),
      ],
    ),
  );
  return env.client as _Client;
}

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.text('Go'));
  await settle(tester);
}

/// Runs [body] as on Windows, where the client can be followed until it closes.
void _testOnWindows(String description, WidgetTesterCallback body) => testWidgets(
  description,
  body,
  variant: TargetPlatformVariant.only(TargetPlatform.windows),
);

void main() {
  _testOnWindows('explains once, then opens the client on a tunnel of its own', (tester) async {
    final programs = _Programs();
    final client = await _pump(tester, explained: false);
    await _open(tester);
    expect(
      find.text(
        "After you sign in, the other computer's screen locks. Sign in with the Windows account "
        'and password of that computer, not the KubeDesk password.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(client.requests, isEmpty);

    await _open(tester);
    await tester.tap(find.text('Continue'));
    await settle(tester);
    expect(client.requests.single.peerId, 'office-pc');
    expect(client.requests.single.tunnelOnly, isTrue);
    expect((await client.loadSettings()).remoteDesktopExplained, isTrue);
    final forward = client.sessions.single.mockForwards.single;
    expect(forward.remoteAddress, '127.0.0.1:3389');
    expect(programs.started, [
      ['mstsc.exe', '/v:${forward.localAddress}'],
    ]);
    expect(find.text(_row), findsOneWidget);
    expect(find.text('Waiting for you to sign in'), findsOneWidget);
    forward.simulateConnections(1);
    await settle(tester);
    expect(find.text('Connected'), findsOneWidget);

    // Asked for again, the same tunnel serves one more client, without a word.
    await _open(tester);
    expect(find.text('Continue'), findsNothing);
    expect(client.requests, hasLength(1));
    expect(programs.started, hasLength(2));
  });

  _testOnWindows('ends the tunnel when the client is closed, not before', (tester) async {
    final programs = _Programs();
    final client = await _pump(tester);
    await _open(tester);
    // Somebody may take long to type a password.
    await tester.pump(kRdpIdleLimit * 2);
    final forward = client.sessions.single.mockForwards.single..simulateConnections(1);
    await settle(tester);
    // The client connects again by itself after a short break.
    forward.simulateConnections(0);
    await tester.pump(kRdpIdleLimit * 2);
    expect(find.text(_row), findsOneWidget);

    programs.close();
    await settle(tester);
    expect(find.text(_row), findsNothing);
    expect(client.sessions.single.currentState.isClosed, isTrue);
  });

  _testOnWindows('ends a tunnel that nothing uses after a while', (tester) async {
    final client = await _pump(tester);
    final session = await tester.runAsync(
      () => client.connect(const ConnectRequest(peerId: 'office-pc', tunnelOnly: true)),
    );
    final forward = await session!.openPortForward(remoteHost: '127.0.0.1', remotePort: 3389);
    RdpTunnels.instance.add(
      peerId: 'office-pc',
      name: 'Office PC',
      session: session,
      forward: forward,
    );
    final mock = forward as MockPortForward;
    await tester.pump(kRdpIdleLimit - const Duration(seconds: 1));
    mock.simulateConnections(1);
    await tester.pump(kRdpIdleLimit * 2);
    expect(find.text(_row), findsOneWidget);
    // Quitting would end it, so that is asked about first.
    final workspace = Workspace.instance;
    expect(workspace.sessionsAffectedByClosing(workspace.mainWindow), 1);

    mock.simulateConnections(0);
    await tester.pump(kRdpIdleLimit - const Duration(seconds: 1));
    expect(session.currentState.isClosed, isFalse);
    expect(workspace.sessionsAffectedByClosing(workspace.mainWindow), 0);
    await tester.pump(const Duration(seconds: 2));
    expect(session.currentState.isClosed, isTrue);
    await tester.pump();
    expect(find.text(_row), findsNothing);
  });

  _testOnWindows('waits out a short break and offers to open a lost connection again', (
    tester,
  ) async {
    final programs = _Programs();
    final client = await _pump(tester);
    await _open(tester);
    final session = client.sessions.single;
    session.mockForwards.single.simulateConnections(1);
    session.simulateLinkReconnecting();
    await settle(tester);
    expect(find.text('Connection interrupted, reconnecting'), findsOneWidget);
    session.simulateLinkStatus(LinkStatus.good);
    await settle(tester);
    expect(find.text('Connected'), findsOneWidget);

    session.simulateRemoteDisconnect();
    await settle(tester);
    expect(find.text('Disconnected'), findsOneWidget);
    await tester.tap(find.text('Open again'));
    await settle(tester);
    expect(client.requests, hasLength(2));
    expect(programs.started, hasLength(2));
    expect(find.text(_row), findsOneWidget);
    expect(find.text('Waiting for you to sign in'), findsOneWidget);
  });

  _testOnWindows('can be ended by hand', (tester) async {
    _Programs();
    final client = await _pump(tester);
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('rdp-close-office-pc')));
    await settle(tester);
    expect(find.text(_row), findsNothing);
    expect(client.sessions.single.currentState.isClosed, isTrue);
  });

  for (final (status, title) in [
    (RemotePortStatus.refused, 'Remote Desktop is off on the other computer'),
    (RemotePortStatus.unreachable, 'Remote Desktop is off on the other computer'),
    (RemotePortStatus.denied, 'Port forwarding is not allowed'),
    (RemotePortStatus.loginBound, 'Update KubeDesk on the other computer'),
  ]) {
    _testOnWindows('says why it cannot work: ${status.name}', (tester) async {
      final programs = _Programs();
      final client = await _pump(tester, port: status);
      await _open(tester);
      expect(find.text(title), findsOneWidget);
      expect(find.text('Opening Remote Desktop…'), findsNothing);
      expect(programs.started, isEmpty);
      expect(client.sessions.single.currentState.isClosed, isTrue);
      expect(find.text(_row), findsNothing);
    });
  }

  _testOnWindows('says where port forwarding is turned on when the device refuses it', (
    tester,
  ) async {
    final programs = _Programs();
    final client = await _pump(tester);
    client.refusal = const KdError(KdErrorCode.permissionDenied, 'operation is not permitted');
    await _open(tester);
    expect(find.text('Port forwarding is not allowed'), findsOneWidget);
    expect(find.textContaining('Policies › Permissions › Port forwarding'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
    await tester.tap(find.text('Close'));
    await settle(tester);
    expect(find.text('Port forwarding is not allowed'), findsNothing);
    expect(programs.started, isEmpty);
  });

  _testOnWindows('says that the client did not start', (tester) async {
    _Programs().failure = const ProcessException('mstsc.exe', []);
    final client = await _pump(tester);
    await _open(tester);
    expect(find.text('Remote Desktop did not open'), findsOneWidget);
    expect(client.sessions.single.currentState.isClosed, isTrue);
    expect(find.text(_row), findsNothing);
  });

  testWidgets(
    'tells a Mac without the client where to get it, before connecting',
    (tester) async {
      final programs = _Programs()..exitCode = 1;
      final links = <Uri>[];
      final opener = linkOpener;
      linkOpener = (url) async {
        links.add(url);
        return true;
      };
      addTearDown(() => linkOpener = opener);
      final client = await _pump(tester);
      await _open(tester);
      expect(find.text('Windows App is not installed'), findsOneWidget);
      await tester.tap(find.text('Open the App Store'));
      await settle(tester);
      expect(links, [windowsAppPage]);
      expect(programs.started.single.first, 'osascript');
      expect(client.requests, isEmpty);
      expect(find.text('Windows App is not installed'), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  test('hands the client of the Mac a file without a password, and removes it', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final programs = _Programs()..exitCode = 0;
    final client = RdpClient(address: '127.0.0.1:53000', name: 'Office/PC: 2');
    expect(await client.open(), isFalse);
    final [program, flag, app, path] = programs.started.single;
    expect([program, flag, app], ['open', '-b', 'com.microsoft.rdc.macos']);
    expect(path, endsWith('/Office PC  2.rdp'));
    expect(File(path).readAsStringSync(), 'full address:s:127.0.0.1:53000\r\n');
    await client.dispose();
    expect(File(path).parent.existsSync(), isFalse);

    programs.exitCode = 1;
    await expectLater(client.open(), throwsA(isA<ProcessException>()));
    await client.dispose();
  });

  test('is offered for Windows computers, on systems with a client', () {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    for (final (system, offered) in [
      (TargetPlatform.windows, true),
      (TargetPlatform.macOS, true),
      (TargetPlatform.linux, false),
    ]) {
      debugDefaultTargetPlatformOverride = system;
      expect(RdpMenuItem.offeredFor(DevicePlatform.windows), offered);
      expect(RdpMenuItem.offeredFor(DevicePlatform.macos), isFalse);
      expect(RdpMenuItem.offeredFor(DevicePlatform.unknown), isFalse);
    }
  });
}
