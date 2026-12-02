import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/harness.dart';

/// A session whose direct path has no known kind, as an older host reports it.
class _PlainDirectSession extends MockRemoteSession {
  _PlainDirectSession()
    : super(
        options: const MockOptions.test(platform: DevicePlatform.android),
        sessionId: 's1',
        peerId: 'office-pc',
        peerName: 'Office PC',
      );

  final _stats = StreamController<SessionStats>.broadcast();

  static const _plain = SessionStats(
    fps: 30,
    bitrateKbps: 4200,
    rttMs: 18,
    path: LinkPath.direct,
    codec: 'VP9',
  );

  @override
  SessionStats get currentStats => _plain;

  @override
  Stream<SessionStats> get stats => _stats.stream;
}

Future<MockRemoteSession> _open(
  WidgetTester tester, {
  MockRemoteSession? session,
  MockOptions options = const MockOptions.test(platform: DevicePlatform.android),
  LanguageSetting language = LanguageSetting.en,
  ThemeSetting theme = ThemeSetting.light,
  Size size = kPhone,
  double textScale = 1,
}) async {
  resetSessionCoach();
  final s =
      session ??
      MockRemoteSession(
        options: options,
        sessionId: 's1',
        peerId: 'office-pc',
        peerName: 'Office PC',
      );
  await pumpMobileApp(
    tester,
    SessionPage(session: s),
    size: size,
    textScale: textScale,
    prefs: MobilePrefs(),
    settings: AppSettings(serverAddress: kTestServer, language: language, theme: theme),
  );
  if (find.text('Got it').evaluate().isNotEmpty) {
    await tester.tap(find.text('Got it'));
    await tester.pump(const Duration(milliseconds: 300));
  }
  await tester.tap(find.byTooltip(language == LanguageSetting.zh ? '更多' : 'More'));
  await tester.pumpAndSettle();
  final info = find.text(language == LanguageSetting.zh ? '连接详情' : 'Connection details');
  await tester.dragUntilVisible(
    info,
    find.descendant(of: find.byType(BottomSheet), matching: find.byType(Scrollable)).first,
    const Offset(0, -300),
  );
  await tester.pumpAndSettle();
  await tester.tap(info);
  await tester.pumpAndSettle();
  return s;
}

Future<void> _deliver(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

String _hint(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('session-path-hint'))).data!;

void main() {
  setUp(resetSessionCoach);

  group('the connection details', () {
    testWidgets('call a path on the local network "LAN direct" and say what it is', (
      tester,
    ) async {
      await _open(tester);
      expect(find.text('LAN direct'), findsOneWidget);
      expect(
        _hint(tester),
        'A direct link inside the same local network. Usually the fastest kind.',
      );
    });

    testWidgets('call a punched-through direct path "Internet direct"', (tester) async {
      await _open(
        tester,
        options: const MockOptions.test(
          platform: DevicePlatform.android,
          directRoute: DirectRoute.internet,
        ),
      );
      expect(find.text('Internet direct'), findsOneWidget);
      expect(_hint(tester), contains('punching through NAT'));
    });

    testWidgets('call an overlay path that and say it may be relaying too', (tester) async {
      final s = await _open(
        tester,
        options: const MockOptions.test(
          platform: DevicePlatform.android,
          directRoute: DirectRoute.overlay,
        ),
      );
      expect(find.text('Overlay network'), findsOneWidget);
      expect(
        _hint(tester),
        'Data goes through an overlay network tool, VPN or proxy (such as Tailscale). They may be '
        'relaying as well, so this is not always faster than a relay.',
      );
      expect(s.currentStats.directRoute, DirectRoute.overlay);
    });

    testWidgets('keep "Direct" for a direct path of which the kind is not known', (tester) async {
      await _open(tester, session: _PlainDirectSession());
      expect(find.text('Direct'), findsOneWidget);
      expect(_hint(tester), startsWith('A direct link between the two devices.'));
    });

    testWidgets('follow the path while the sheet is open', (tester) async {
      final s = await _open(tester);
      expect(find.text('LAN direct'), findsOneWidget);

      s.simulateStatsOverlay();
      await _deliver(tester);
      expect(find.text('Overlay network'), findsOneWidget);
      expect(find.text('LAN direct'), findsNothing);

      s.simulateStatsDegrade(webSocket: false);
      await _deliver(tester);
      expect(find.text('Relay (QUIC)'), findsOneWidget);
      expect(_hint(tester), contains('QUIC'));

      s.simulateStatsDegrade();
      await _deliver(tester);
      expect(find.text('Relay (WebSocket)'), findsOneWidget);
      expect(_hint(tester), contains('WebSocket'));
    });

    testWidgets('show what was sent and received, about', (tester) async {
      await _open(tester);
      expect(find.text('Traffic (approx.)'), findsOneWidget);
      // What the mock starts with: 1800 bytes sent, 64000 received.
      expect(find.text('↑\u00A01.76\u00A0KB  ↓\u00A062.5\u00A0KB'), findsOneWidget);
    });

    testWidgets('read in Chinese and dark mode', (tester) async {
      await _open(
        tester,
        options: const MockOptions.test(
          platform: DevicePlatform.android,
          directRoute: DirectRoute.overlay,
        ),
        language: LanguageSetting.zh,
        theme: ThemeSetting.dark,
      );
      expect(find.text('组网直连'), findsOneWidget);
      expect(find.text('流量（约）'), findsOneWidget);
      expect(find.text('↑\u00A01.76\u00A0KB  ↓\u00A062.5\u00A0KB'), findsOneWidget);
      expect(_hint(tester), contains('不一定比中继快'));
      expect(tester.takeException(), isNull);
    });

    for (final (name, size, scale) in const [
      ('a small phone', kSmallPhone, 1.0),
      ('large text', kPhone, 1.6),
      ('a small phone with large text', kSmallPhone, 1.4),
    ]) {
      testWidgets('do not overflow on $name', (tester) async {
        final s = await _open(tester, size: size, textScale: scale);
        s.simulateStatsDegrade();
        await _deliver(tester);
        expect(tester.takeException(), isNull);
        s.simulateStatsOverlay();
        await _deliver(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('Overlay network'), findsOneWidget);
      });
    }

    testWidgets('say the figures in words to a screen reader', (tester) async {
      final handle = tester.ensureSemantics();
      await _open(tester);
      expect(find.bySemanticsLabel('Sent 1.76 KB, received 62.5 KB'), findsOneWidget);
      handle.dispose();
    });
  });
}
