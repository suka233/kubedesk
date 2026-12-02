import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/host/host_panel_page.dart';
import 'package:kubedesk_desktop/features/host/host_session_widgets.dart';
import 'package:kubedesk_desktop/features/host/host_sessions_card.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '../home/_harness.dart' show pumpApp;
import '_host_harness.dart';

/// A host that reports the figures it is told to, as the real one does every
/// couple of seconds.
class _TrafficClient extends HostSpyClient {
  _TrafficClient()
    : super(
        options: const MockOptions.test(
          initialSettings: AppSettings(serverAddress: 'https://example.com'),
        ),
      );

  int sent = 12897484;
  int received = 1331439862;

  HostSessionInfo _told(HostSessionInfo s) => s.withTraffic(
    path: s.path,
    directRoute: s.directRoute,
    bytesSent: sent,
    bytesReceived: received,
  );

  @override
  List<HostSessionInfo> get currentHostSessions => [
    for (final s in super.currentHostSessions) _told(s),
  ];

  @override
  Stream<List<HostSessionInfo>> get hostSessions =>
      super.hostSessions.map((all) => [for (final s in all) _told(s)]);

  /// Delivers the sessions again with the figures as they are now.
  Future<void> report() async {
    final s = super.currentHostSessions.first;
    await setHostPermissions(s.sessionId, s.sessionPermissions);
  }
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

AppLocalizations _en() => lookupAppLocalizations(const Locale('en'));

HostPanelController _controller(HostEnv env) {
  final c = HostPanelController(
    client: env.client,
    workspace: env.workspace,
    l10n: _en,
    topLeftFor: (size) => const Offset(900, 60),
  );
  addTearDown(c.dispose);
  return c;
}

/// The ways a session can reach this computer, as the panel tells them.
const _paths = <(LinkPath, DirectRoute?, String, String)>[
  (LinkPath.direct, DirectRoute.lan, 'LAN direct', '局域网直连'),
  (LinkPath.direct, DirectRoute.internet, 'Internet direct', '公网直连'),
  (LinkPath.direct, DirectRoute.overlay, 'Overlay network', '组网直连'),
  (LinkPath.relayQuic, null, 'Via relay', '经中继'),
  (LinkPath.relayWs, null, 'Via relay', '经中继'),
];

void main() {
  group('how the session reaches this computer', () {
    for (final (path, route, en, zh) in _paths) {
      testWidgets('is told as "$en" on the panel ($path, $route)', (tester) async {
        final env = await HostEnv.create(tester);
        final c = _controller(env);
        env.client.simulateHostSession(path: path, directRoute: route);
        c.start();
        c.toggleCollapsed();
        await pumpApp(tester, HostPanelPage(controller: c), size: const Size(420, 560));
        expect(find.text('You allowed it  ·  $en'), findsOneWidget);
      });

      testWidgets('is told as "$zh" on the card in Chinese ($path, $route)', (tester) async {
        final env = await HostEnv.create(tester);
        await env.useChineseAndDark(tester);
        env.client.simulateHostSession(path: path, directRoute: route);
        await pumpApp(
          tester,
          const SingleChildScrollView(child: HostSessionsCard(gap: 20)),
          size: const Size(420, 900),
        );
        await _flush(tester);
        // In Chinese the dot is drawn, not typed: the line is the two parts with a dot between.
        final line = find.byWidgetPredicate(
          (w) => w is Text && w.textSpan?.toPlainText() == '你已允许\u{FFFC}$zh',
        );
        expect(line, findsOneWidget);
        expect(
          find.descendant(of: line, matching: find.byKey(const ValueKey('fact-dot'))),
          findsOneWidget,
        );
        expect(find.textContaining('·'), findsNothing);
      });
    }

    for (final collapsed in [true, false]) {
      testWidgets(
        'draws the dots on the ${collapsed ? 'slim bar' : 'expanded panel'} in Chinese, '
        'and types none',
        (tester) async {
          final env = await HostEnv.create(tester);
          await env.useChineseAndDark(tester);
          final c = HostPanelController(
            client: env.client,
            workspace: env.workspace,
            l10n: () => lookupAppLocalizations(const Locale('zh')),
            topLeftFor: (size) => const Offset(900, 60),
          );
          addTearDown(c.dispose);
          env.client.simulateHostSession(path: LinkPath.direct, directRoute: DirectRoute.lan);
          c.start();
          if (!collapsed) c.toggleCollapsed();
          await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.byKey(const ValueKey('fact-dot')), findsWidgets);
          expect(find.textContaining('·'), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('a direct path of an unknown kind is plainly "Direct"', (tester) async {
      await HostEnv.create(tester);
      for (final (language, text) in const [('en', 'Direct'), ('zh', '直连')]) {
        final l = lookupAppLocalizations(Locale(language));
        await tester.pumpWidget(
          MaterialApp(
            theme: KdTheme.light(),
            locale: Locale(language),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: HostSessionSourceLine(
                info: HostSessionInfo(
                  sessionId: 'host-1',
                  controllerName: 'Alex',
                  controllerId: 'alex',
                  startedAt: DateTime(2026, 11, 25),
                  permissions: const {},
                  path: LinkPath.direct,
                ),
              ),
            ),
          ),
        );
        // English types the dot between two spaces; Chinese draws it.
        final dot = language == 'zh' ? '\u{FFFC}' : '  ·  ';
        expect(
          find.byWidgetPredicate(
            (w) => w is Text && w.textSpan?.toPlainText() == '${l.hostPanelSourceUser}$dot$text',
          ),
          findsOneWidget,
        );
      }
    });

    testWidgets('a session with no known path says nothing about it', (tester) async {
      final env = await HostEnv.create(tester);
      env.client.simulateHostSession(path: null);
      await pumpApp(
        tester,
        const SingleChildScrollView(child: HostSessionsCard(gap: 20)),
        size: const Size(420, 900),
      );
      await _flush(tester);
      expect(find.text('You allowed it'), findsOneWidget);
    });
  });

  group('the traffic of the session', () {
    testWidgets('shows on the card, under how it travels, with a tooltip', (tester) async {
      final env = await HostEnv.create(tester, spy: _TrafficClient());
      env.client.simulateHostSession();
      await pumpApp(
        tester,
        const SingleChildScrollView(child: HostSessionsCard(gap: 20)),
        size: const Size(420, 900),
      );
      await _flush(tester);

      final line = find.text('Traffic (approx.): ↑\u00A012.3\u00A0MB  ↓\u00A01.24\u00A0GB');
      expect(line, findsOneWidget);
      final source = find.text('You allowed it  ·  LAN direct');
      expect(
        tester.getTopLeft(line).dy,
        greaterThan(tester.getBottomLeft(source).dy - 1),
        reason: 'a line of its own below the source',
      );
      expect(tester.getTopLeft(line).dx, tester.getTopLeft(source).dx);
      expect(
        find.byTooltip(
          'Data this computer sent (↑) and received (↓) in this session. Counted after '
          'encryption, without the overhead of the connection itself, so the figure is '
          'approximate.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('follows the figures the host reports', (tester) async {
      final client = _TrafficClient()
        ..sent = 0
        ..received = 0;
      final env = await HostEnv.create(tester, spy: client);
      env.client.simulateHostSession();
      await pumpApp(
        tester,
        const SingleChildScrollView(child: HostSessionsCard(gap: 20)),
        size: const Size(420, 900),
      );
      await _flush(tester);
      expect(find.text('Traffic (approx.): ↑\u00A00\u00A0B  ↓\u00A00\u00A0B'), findsOneWidget);

      client
        ..sent = 1023
        ..received = 1024;
      await client.report();
      await _flush(tester);
      expect(
        find.text('Traffic (approx.): ↑\u00A01023\u00A0B  ↓\u00A01.00\u00A0KB'),
        findsOneWidget,
      );

      client
        ..sent = 1024 * 1024
        ..received = 5 * 1024 * 1024 * 1024;
      await client.report();
      await _flush(tester);
      expect(
        find.text('Traffic (approx.): ↑\u00A01.00\u00A0MB  ↓\u00A05.00\u00A0GB'),
        findsOneWidget,
      );
    });

    testWidgets('shows on the expanded panel, which has room for the extra line', (tester) async {
      final env = await HostEnv.create(tester, spy: _TrafficClient());
      final c = _controller(env);
      env.client.simulateHostSession();
      c.start();
      c.toggleCollapsed();
      await pumpApp(
        tester,
        HostPanelPage(controller: c),
        size: const Size(
          HostPanelController.width,
          HostPanelController.expandedHeight + HostPanelController.outsideNoteHeight,
        ),
      );
      expect(
        find.text('Traffic (approx.): ↑\u00A012.3\u00A0MB  ↓\u00A01.24\u00A0GB'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('is not on the slim bar, which has no room for it', (tester) async {
      final env = await HostEnv.create(tester, spy: _TrafficClient());
      final c = _controller(env);
      env.client.simulateHostSession();
      c.start();
      await pumpApp(
        tester,
        HostPanelPage(controller: c),
        size: const Size(420, HostPanelController.collapsedHeight),
      );
      expect(find.textContaining('Traffic'), findsNothing);
    });

    testWidgets('reads in Chinese, in words a screen reader can say', (tester) async {
      final handle = tester.ensureSemantics();
      final env = await HostEnv.create(tester, spy: _TrafficClient());
      await env.useChineseAndDark(tester);
      env.client.simulateHostSession();
      await pumpApp(
        tester,
        const SingleChildScrollView(child: HostSessionsCard(gap: 20)),
        size: const Size(420, 900),
      );
      await _flush(tester);
      expect(find.text('流量（约）：↑\u00A012.3\u00A0MB  ↓\u00A01.24\u00A0GB'), findsOneWidget);
      expect(find.bySemanticsLabel('流量（约）: 已发送 12.3 MB，已接收 1.24 GB'), findsOneWidget);
      handle.dispose();
    });

    for (final (name, width) in const [('narrow', 260.0), ('very narrow', 200.0)]) {
      for (final (language, dark) in const [('English', false), ('Chinese', true)]) {
        testWidgets('does not overflow the card when $name ($language)', (tester) async {
          final client = _TrafficClient()
            ..sent = 1023 * 1024 * 1024 * 1024
            ..received = 1023 * 1024 * 1024 * 1024;
          final env = await HostEnv.create(tester, spy: client);
          if (dark || language == 'Chinese') await env.useChineseAndDark(tester);
          // The longest path words and the largest figures there are.
          env.client.simulateHostSession(
            controllerName: 'A long name of a controller that goes on',
            approval: SessionApproval.automatic,
            path: LinkPath.relayWs,
          );
          env.client.simulateHostSession(
            controllerName: 'Second',
            path: LinkPath.direct,
            directRoute: DirectRoute.overlay,
          );
          await pumpApp(
            tester,
            const SingleChildScrollView(child: HostSessionsCard(gap: 20)),
            size: Size(width + 80, 1200),
          );
          await _flush(tester);
          expect(tester.takeException(), isNull);
          expect(find.byType(HostSessionTrafficLine), findsNWidgets(2));
          for (final line in tester.widgetList<HostSessionTrafficLine>(
            find.byType(HostSessionTrafficLine),
          )) {
            expect(line.info.bytesSent, 1023 * 1024 * 1024 * 1024);
          }
          // Every line stays inside the card.
          final card = tester.getRect(find.byType(HostSessionsCard));
          for (final line in find.byType(HostSessionTrafficLine).evaluate()) {
            expect(tester.getRect(find.byWidget(line.widget)).right, lessThanOrEqualTo(card.right));
          }
        });
      }
    }
  });
}
