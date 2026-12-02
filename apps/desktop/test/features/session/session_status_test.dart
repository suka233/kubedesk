import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_status.dart';

import '_harness.dart';

/// The six things the status can say about the path: the five kinds and a
/// direct path whose kind is not known.
const _paths = <(LinkPath, DirectRoute?)>[
  (LinkPath.direct, DirectRoute.lan),
  (LinkPath.direct, DirectRoute.internet),
  (LinkPath.direct, DirectRoute.overlay),
  (LinkPath.direct, null),
  (LinkPath.relayQuic, null),
  (LinkPath.relayWs, null),
];

SessionStats _stats(
  LinkPath path,
  DirectRoute? route, {
  int sent = 12897484,
  int received = 1331439862,
}) => SessionStats(
  fps: 60,
  bitrateKbps: 4200,
  rttMs: 12,
  path: path,
  directRoute: route,
  bytesSent: sent,
  bytesReceived: received,
  codec: 'VP9',
  decodeMs: 2.1,
);

Future<ValueNotifier<SessionStats>> _pumpChip(
  WidgetTester tester,
  SessionStats stats, {
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
}) async {
  final notifier = ValueNotifier(stats);
  addTearDown(notifier.dispose);
  await pumpSession(
    tester,
    Center(child: SessionStatChip(stats: notifier)),
    locale: locale,
    brightness: brightness,
  );
  return notifier;
}

Future<ValueNotifier<SessionStats>> _pumpTable(
  WidgetTester tester,
  SessionStats stats, {
  double width = 268,
  bool pathHint = false,
  String? peer = 'Office PC (office-pc)',
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
}) async {
  final notifier = ValueNotifier(stats);
  addTearDown(notifier.dispose);
  await pumpSession(
    tester,
    Center(
      child: SizedBox(
        width: width,
        child: SessionStatsTable(
          stats: notifier,
          sas: 'A1-B2-C3',
          peer: peer,
          pathHint: pathHint,
        ),
      ),
    ),
    locale: locale,
    brightness: brightness,
  );
  return notifier;
}

String _chipText(WidgetTester tester) {
  final texts = tester.widgetList<Text>(
    find.descendant(of: find.byType(SessionStatChip), matching: find.byType(Text)),
  );
  final text = texts.single;
  // A dot that is drawn, as in Chinese, reads as \u{FFFC}.
  return text.data ?? text.textSpan!.toPlainText();
}

void main() {
  group('the status pill', () {
    testWidgets('draws the dots between its parts in Chinese, and types them in English', (
      tester,
    ) async {
      await _pumpChip(tester, _stats(LinkPath.direct, DirectRoute.lan), locale: const Locale('zh'));
      // Two dots for three parts; none of the typed kind, which sits against the word before it.
      expect(
        find.descendant(
          of: find.byType(SessionStatChip),
          matching: find.byKey(const ValueKey('fact-dot')),
        ),
        findsNWidgets(2),
      );
      expect(_chipText(tester), isNot(contains('·')));
      expect(_chipText(tester), '局域网\u{FFFC}12 毫秒\u{FFFC}60 帧/秒');

      await _pumpChip(tester, _stats(LinkPath.direct, DirectRoute.lan));
      expect(find.byKey(const ValueKey('fact-dot')), findsNothing);
      expect(_chipText(tester), 'LAN  ·  12 ms  ·  60 fps');
    });

    testWidgets('names the kind of path in short, with latency and frame rate', (tester) async {
      final stats = await _pumpChip(tester, _stats(LinkPath.direct, DirectRoute.lan));
      const expected = [
        'LAN  ·  12 ms  ·  60 fps',
        'Internet  ·  12 ms  ·  60 fps',
        'Overlay  ·  12 ms  ·  60 fps',
        'Direct  ·  12 ms  ·  60 fps',
        'Relay (QUIC)  ·  12 ms  ·  60 fps',
        'Relay (WebSocket)  ·  12 ms  ·  60 fps',
      ];
      for (var i = 0; i < _paths.length; i++) {
        final (path, route) = _paths[i];
        stats.value = _stats(path, route);
        await tester.pump();
        expect(_chipText(tester), expected[i], reason: '$path $route');
      }
    });

    testWidgets('says the same in Chinese', (tester) async {
      final stats = await _pumpChip(
        tester,
        _stats(LinkPath.direct, DirectRoute.lan),
        locale: const Locale('zh'),
      );
      const expected = [
        '局域网\u{FFFC}12 毫秒\u{FFFC}60 帧/秒',
        '公网\u{FFFC}12 毫秒\u{FFFC}60 帧/秒',
        '组网\u{FFFC}12 毫秒\u{FFFC}60 帧/秒',
        '直连\u{FFFC}12 毫秒\u{FFFC}60 帧/秒',
        '中继 (QUIC)\u{FFFC}12 毫秒\u{FFFC}60 帧/秒',
        '中继 (WebSocket)\u{FFFC}12 毫秒\u{FFFC}60 帧/秒',
      ];
      for (var i = 0; i < _paths.length; i++) {
        final (path, route) = _paths[i];
        stats.value = _stats(path, route);
        await tester.pump();
        expect(_chipText(tester), expected[i], reason: '$path $route');
      }
    });

    testWidgets('a direct path without a known kind still reads "Direct"', (tester) async {
      await _pumpChip(tester, _stats(LinkPath.direct, null));
      expect(_chipText(tester), startsWith('Direct  ·'));
    });

    testWidgets('is no wider than the pill of a relay, which it always could show', (tester) async {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        final stats = await _pumpChip(tester, _stats(LinkPath.relayWs, null), locale: locale);
        final widest = tester.getSize(find.byType(SessionStatChip)).width;
        for (final (path, route) in _paths) {
          stats.value = _stats(path, route);
          await tester.pump();
          expect(
            tester.getSize(find.byType(SessionStatChip)).width,
            lessThanOrEqualTo(widest),
            reason: '$locale $path $route',
          );
        }
      }
    });

    testWidgets('fits a narrow window in Chinese and dark mode', (tester) async {
      await _pumpChip(
        tester,
        _stats(LinkPath.relayWs, null),
        locale: const Locale('zh'),
        brightness: Brightness.dark,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('the table of numbers', () {
    testWidgets('gives the path its full name', (tester) async {
      final stats = await _pumpTable(tester, _stats(LinkPath.direct, DirectRoute.lan));
      const expected = [
        'LAN direct',
        'Internet direct',
        'Overlay network',
        'Direct',
        'Relay (QUIC)',
        'Relay (WebSocket)',
      ];
      for (var i = 0; i < _paths.length; i++) {
        final (path, route) = _paths[i];
        stats.value = _stats(path, route);
        await tester.pump();
        expect(find.text(expected[i]), findsOneWidget, reason: '$path $route');
        expect(find.text('Connection'), findsOneWidget);
      }
    });

    testWidgets('gives it in Chinese too', (tester) async {
      final stats = await _pumpTable(
        tester,
        _stats(LinkPath.direct, DirectRoute.lan),
        locale: const Locale('zh'),
      );
      const expected = ['局域网直连', '公网直连', '组网直连', '直连', '中继 (QUIC)', '中继 (WebSocket)'];
      for (var i = 0; i < _paths.length; i++) {
        final (path, route) = _paths[i];
        stats.value = _stats(path, route);
        await tester.pump();
        expect(find.text(expected[i]), findsOneWidget, reason: '$path $route');
        expect(find.text('连接方式'), findsOneWidget);
      }
    });

    testWidgets('shows what was sent and received, about', (tester) async {
      final stats = await _pumpTable(tester, _stats(LinkPath.direct, DirectRoute.lan));
      expect(find.text('Traffic (approx.)'), findsOneWidget);
      expect(find.text('↑\u00A012.3\u00A0MB  ↓\u00A01.24\u00A0GB'), findsOneWidget);

      stats.value = _stats(LinkPath.direct, DirectRoute.lan, sent: 0, received: 0);
      await tester.pump();
      expect(find.text('↑\u00A00\u00A0B  ↓\u00A00\u00A0B'), findsOneWidget);

      stats.value = _stats(LinkPath.direct, DirectRoute.lan, sent: 1023, received: 1024);
      await tester.pump();
      expect(find.text('↑\u00A01023\u00A0B  ↓\u00A01.00\u00A0KB'), findsOneWidget);

      stats.value = _stats(
        LinkPath.direct,
        DirectRoute.lan,
        sent: 1024 * 1024,
        received: 1024 * 1024 * 1024,
      );
      await tester.pump();
      expect(find.text('↑\u00A01.00\u00A0MB  ↓\u00A01.00\u00A0GB'), findsOneWidget);
    });

    testWidgets('says in Chinese that the traffic is approximate', (tester) async {
      await _pumpTable(
        tester,
        _stats(LinkPath.direct, DirectRoute.lan),
        locale: const Locale('zh'),
      );
      expect(find.text('流量（约）'), findsOneWidget);
      expect(find.text('↑\u00A012.3\u00A0MB  ↓\u00A01.24\u00A0GB'), findsOneWidget);
    });

    testWidgets('explains what the figures count in a tooltip and for a screen reader', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await _pumpTable(tester, _stats(LinkPath.direct, DirectRoute.lan));
      expect(
        find.byTooltip(
          'Data sent (↑) and received (↓) in this session. Counted after encryption, without '
          'the overhead of the connection itself, so the figure is approximate.',
        ),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('Sent 12.3 MB, received 1.24 GB'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('puts a sentence under the path only where there is room for it', (tester) async {
      await _pumpTable(tester, _stats(LinkPath.direct, DirectRoute.overlay));
      expect(find.byKey(const ValueKey('session-path-hint')), findsNothing);

      await _pumpTable(tester, _stats(LinkPath.direct, DirectRoute.overlay), pathHint: true);
      final hint = find.byKey(const ValueKey('session-path-hint'));
      expect(hint, findsOneWidget);
      // The point for an overlay network: VPNs and proxies count, and they may be relaying as well.
      final text = tester.widget<Text>(hint).data!;
      expect(text, contains('Tailscale'));
      expect(text, contains('VPN'));
      expect(text, contains('proxy'));
      expect(text, contains('relaying'));
      expect(text, contains('not always faster than a relay'));
    });

    testWidgets('the sentence changes with the path', (tester) async {
      final stats = await _pumpTable(
        tester,
        _stats(LinkPath.direct, DirectRoute.lan),
        pathHint: true,
      );
      final seen = <String>{};
      for (final (path, route) in _paths) {
        stats.value = _stats(path, route);
        await tester.pump();
        seen.add(tester.widget<Text>(find.byKey(const ValueKey('session-path-hint'))).data!);
      }
      expect(seen, hasLength(_paths.length));
    });

    // The test font is as wide as it is high for every letter, far wider than
    // a real one: these widths are the narrowest that hold the longest label.
    for (final (name, locale, brightness, width) in const [
      ('English, light', Locale('en'), Brightness.light, 340.0),
      ('Chinese, dark', Locale('zh'), Brightness.dark, 192.0),
    ]) {
      testWidgets('fits $width wide with the longest words ($name)', (tester) async {
        // The widest path and the largest figures there are.
        await _pumpTable(
          tester,
          _stats(
            LinkPath.relayWs,
            null,
            sent: 1023 * 1024 * 1024 * 1024,
            received: 1023 * 1024 * 1024 * 1024,
          ),
          width: width,
          pathHint: true,
          peer: null,
          locale: locale,
          brightness: brightness,
        );
        expect(tester.takeException(), isNull);
        await _pumpTable(
          tester,
          _stats(LinkPath.direct, DirectRoute.overlay, sent: 1023 * 1024 * 1024, received: 999),
          width: width,
          pathHint: true,
          peer: null,
          locale: locale,
          brightness: brightness,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('lets the traffic break between sent and received when it is tight', (
      tester,
    ) async {
      await _pumpTable(
        tester,
        _stats(LinkPath.direct, DirectRoute.lan),
        width: 192,
        peer: null,
        locale: const Locale('zh'),
      );
      const text = '↑\u00A012.3\u00A0MB  ↓\u00A01.24\u00A0GB';
      final value = find.text(text);
      // Two lines of 12 px text, not one cut-off line.
      expect(tester.getSize(value).height, greaterThan(20));
      expect(find.textContaining('…'), findsNothing);
      // The first line is the sent figure whole, the second the received one.
      final paragraph = tester.renderObject<RenderParagraph>(value);
      final firstLineEnd = paragraph.getPositionForOffset(Offset(paragraph.size.width, 2)).offset;
      expect(text.substring(0, firstLineEnd).trim(), '↑\u00A012.3\u00A0MB');
      expect(text.substring(firstLineEnd).trim(), '↓\u00A01.24\u00A0GB');
    });
  });

  group('the statistics on the picture', () {
    // In Chinese: the test font makes every English label far wider than a
    // real one would be in this card.
    testWidgets('has the path and the traffic in a card 220 wide', (tester) async {
      final stats = ValueNotifier(_stats(LinkPath.direct, DirectRoute.internet));
      addTearDown(stats.dispose);
      await pumpSession(
        tester,
        Align(
          alignment: Alignment.topRight,
          child: SessionStatsOverlay(stats: stats, sas: 'A1-B2-C3'),
        ),
        locale: const Locale('zh'),
      );
      expect(find.text('公网直连'), findsOneWidget);
      expect(find.text('↑\u00A012.3\u00A0MB  ↓\u00A01.24\u00A0GB'), findsOneWidget);
      // No room for the sentence on the picture.
      expect(find.byKey(const ValueKey('session-path-hint')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('the info menu of the session', () {
    testWidgets('follows the path from the session and explains it', (tester) async {
      final s = FakeRemoteSession();
      await giveFrame(tester, s);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.emitStats(_stats(LinkPath.direct, DirectRoute.overlay));
      await tester.pump();
      await tester.pump();

      await tester.tap(find.byIcon(Icons.info_outline_rounded));
      await tester.pumpAndSettle();
      expect(find.text('Overlay network'), findsOneWidget);
      expect(find.text('↑\u00A012.3\u00A0MB  ↓\u00A01.24\u00A0GB'), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('session-path-hint'))).data,
        contains('Tailscale'),
      );

      // The numbers keep moving while the menu is open.
      s.emitStats(_stats(LinkPath.relayQuic, null, sent: 13000000, received: 1400000000));
      await tester.pump();
      await tester.pump();
      expect(find.text('Relay (QUIC)'), findsOneWidget);
      expect(find.text('Overlay network'), findsNothing);
      expect(find.text('↑\u00A012.4\u00A0MB  ↓\u00A01.30\u00A0GB'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('and the pill under the toolbar says it in short', (tester) async {
      final s = FakeRemoteSession();
      await giveFrame(tester, s);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.emitStats(_stats(LinkPath.direct, DirectRoute.overlay));
      await tester.pump();
      await tester.pump();
      expect(find.text('Overlay  ·  12 ms  ·  60 fps'), findsOneWidget);
    });
  });
}
