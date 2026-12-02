import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/harness.dart';
import '../../support/voice_fakes.dart';

final _picker = find.byKey(const ValueKey('windows-session-picker'));
final _pill = find.byKey(const ValueKey('session-windows-badge'));
final _row = find.byKey(const ValueKey('session-windows-entry'));
final _voiceRow = find.byKey(const ValueKey('session-voice-entry'));

Finder _tile(int id) => find.byKey(ValueKey('windows-session-$id'));

/// A Windows computer with a console at the login screen and one remote desktop
/// (the mock's two sessions), seen from a phone.
Future<MockRemoteSession> _pump(
  WidgetTester tester, {
  Size size = kPhone,
  Brightness brightness = Brightness.light,
  String language = 'en',
  FakeVoiceClient? voice,
}) async {
  final session = MockRemoteSession(
    options: const MockOptions.test(
      platform: DevicePlatform.android,
      windowsSessionSelection: true,
    ),
    sessionId: 'win-1',
    peerId: 'office-pc',
    peerName: 'Office PC',
    peerPlatform: DevicePlatform.windows,
  );
  addTearDown(session.close);
  await pumpMobileApp(
    tester,
    SessionPage(session: session, voice: voice),
    size: size,
    prefs: MobilePrefs(),
    settings: AppSettings(
      serverAddress: kTestServer,
      theme: brightness == Brightness.dark ? ThemeSetting.dark : ThemeSetting.light,
      language: language == 'zh' ? LanguageSetting.zh : LanguageSetting.en,
    ),
    settle: false,
  );
  await tester.pump(const Duration(milliseconds: 500));
  return session;
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _openMore(WidgetTester tester, {Finder? to}) async {
  await tester.tap(find.byIcon(Icons.more_horiz_rounded));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.dragUntilVisible(
    to ?? find.byIcon(Icons.keyboard_command_key_rounded).last,
    find.byType(ListView).first,
    const Offset(0, -80),
  );
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  // The list covers the page; the gesture hint is not what these tests are about.
  setUp(skipSessionCoach);

  group('the first choice', () {
    testWidgets('is asked for with the sessions of the other computer', (tester) async {
      await _pump(tester);
      expect(_picker, findsOneWidget);
      expect(find.text('Choose a Windows session'), findsOneWidget);
      expect(find.textContaining('Office PC has more than one Windows session'), findsOneWidget);
      // The console nobody signed in on, and a remote desktop with its user.
      expect(find.text('Console (login screen)'), findsOneWidget);
      expect(find.text(r'Remote Desktop · EXAMPLE\rdp-user'), findsOneWidget);
      expect(find.text('Active · Nobody is signed in'), findsOneWidget);
      expect(find.textContaining('Active · Signed in 20'), findsOneWidget);
    });

    testWidgets('choosing one shows that session, and names it near the top', (tester) async {
      final session = await _pump(tester);
      await tester.tap(_tile(2));
      await _settle(tester);
      expect(_picker, findsNothing);
      expect(
        find.descendant(of: _pill, matching: find.text(r'Remote Desktop · EXAMPLE\rdp-user')),
        findsOneWidget,
      );
      expect(session.windowsSessions.current!.id, 2);
    });

    testWidgets('a remote desktop that is disconnected is listed greyed out, with the reason', (
      tester,
    ) async {
      final session = await _pump(tester);
      session.simulateRdpConnection(connected: false);
      await _settle(tester);
      expect(find.text('Disconnected · Signed in 20'), findsNothing);
      expect(find.textContaining('Disconnected · Signed in 20'), findsOneWidget);
      expect(find.byKey(const ValueKey('windows-session-why-2')), findsOneWidget);
      expect(find.textContaining('no picture'), findsOneWidget);
      expect(tester.widget<InkWell>(_tile(2)).onTap, isNull);
      await tester.tap(_tile(2), warnIfMissed: false);
      await _settle(tester);
      expect(session.windowsSessions.current, isNull);
      expect(_picker, findsOneWidget);
    });

    testWidgets('can only be left by disconnecting', (tester) async {
      await _pump(tester);
      expect(find.byKey(const ValueKey('windows-session-cancel')), findsNothing);
      expect(find.byKey(const ValueKey('windows-session-disconnect')), findsOneWidget);
    });
  });

  group('switching later', () {
    testWidgets('the row opens the list, marks the current one, and can be cancelled', (
      tester,
    ) async {
      await _pump(tester);
      await tester.tap(_tile(2));
      await _settle(tester);
      await _openMore(tester, to: _row);
      expect(find.text('Switch Windows session'), findsOneWidget);
      // The row names the session that is on, as the pill does.
      expect(
        find.descendant(of: _row, matching: find.text(r'Remote Desktop · EXAMPLE\rdp-user')),
        findsOneWidget,
      );
      await tester.tap(_row);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(_picker, findsOneWidget);
      expect(find.descendant(of: _tile(2), matching: find.text('Current')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('windows-session-cancel')));
      await _settle(tester);
      expect(_picker, findsNothing);
    });

    testWidgets('choosing the console switches to it', (tester) async {
      final session = await _pump(tester);
      await tester.tap(_tile(2));
      await _settle(tester);
      await _openMore(tester, to: _row);
      await tester.tap(_row);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(_tile(1));
      await _settle(tester);
      expect(session.windowsSessions.current!.id, 1);
      expect(
        find.descendant(of: _pill, matching: find.text('Console (login screen)')),
        findsOneWidget,
      );
    });
  });

  group('when the picture stops', () {
    const paused = 'The other side\'s remote desktop disconnected. The picture is paused.';

    testWidgets('says so, and goes by itself when the person reconnects', (tester) async {
      final session = await _pump(tester);
      await tester.tap(_tile(2));
      await _settle(tester);
      expect(find.text(paused), findsNothing);
      session.simulateRdpConnection(connected: false);
      await _settle(tester);
      expect(find.text(paused), findsOneWidget);
      expect(find.text('It carries on by itself when they reconnect.'), findsOneWidget);
      expect(find.textContaining('disconnected'), findsWidgets);
      session.simulateRdpConnection(connected: true);
      await _settle(tester);
      expect(find.text(paused), findsNothing);
    });

    testWidgets('a session that ended says why', (tester) async {
      final session = await _pump(tester);
      await tester.tap(_tile(2));
      await _settle(tester);
      session.simulateWindowsLogoff();
      await _settle(tester);
      expect(find.textContaining('The Windows session you chose has ended.'), findsOneWidget);
      expect(find.textContaining('Connect again to choose a session'), findsOneWidget);
      expect(find.textContaining('windows_session_ended'), findsNothing);
    });
  });

  group('what a remote desktop cannot do', () {
    testWidgets('voice is greyed out, with the reason, and places no call', (tester) async {
      final client = FakeVoiceClient();
      final call = client.sessions[(false, 'win-1')] = FakeVoiceSession();
      final session = await _pump(tester, voice: client);
      await tester.tap(_tile(2));
      await _settle(tester);
      expect(session.windowsSessions.current!.kind, WindowsSessionKind.rdp);
      await _openMore(tester, to: _voiceRow);
      expect(tester.widget<KdNavRow>(_voiceRow).onTap, isNull);
      expect(
        find.text(
          'Voice calls do not work in a Remote Desktop session. Switch to the console session to use them.',
        ),
        findsOneWidget,
      );
      expect(call.log, isEmpty);
    });

    testWidgets('at the login screen it says the console has nobody signed in', (tester) async {
      final client = FakeVoiceClient();
      client.sessions[(false, 'win-1')] = FakeVoiceSession();
      await _pump(tester, voice: client);
      await tester.tap(_tile(1));
      await _settle(tester);
      await _openMore(tester, to: _voiceRow);
      expect(tester.widget<KdNavRow>(_voiceRow).onTap, isNull);
      expect(find.textContaining('sign-in screen'), findsOneWidget);
    });
  });

  group('layout and language', () {
    for (final (size, sizeName) in [
      (kSmallPhone, '320x640'),
      (const Size(320, 568), '320x568'),
      (kPhoneLandscape, 'landscape'),
    ]) {
      for (final (brightness, language) in [
        (Brightness.light, 'zh'),
        (Brightness.dark, 'en'),
      ]) {
        testWidgets(
          'the list, the pill and the notices fit $sizeName, ${brightness.name}, $language',
          (
            tester,
          ) async {
            final session = await _pump(
              tester,
              size: size,
              brightness: brightness,
              language: language,
            );
            expect(tester.takeException(), isNull, reason: 'list');
            session.simulateRdpConnection(connected: false);
            await _settle(tester);
            expect(tester.takeException(), isNull, reason: 'greyed');
            session.simulateRdpConnection(connected: true);
            await _settle(tester);
            await tester.tap(_tile(2));
            await _settle(tester);
            session.simulateRdpConnection(connected: false);
            await _settle(tester);
            expect(tester.takeException(), isNull, reason: 'paused');
          },
        );
      }
    }

    testWidgets('the words come in Chinese', (tester) async {
      final session = await _pump(tester, language: 'zh');
      expect(find.text('选择 Windows 会话'), findsOneWidget);
      expect(find.text('控制台（登录界面）'), findsOneWidget);
      expect(find.text(r'远程桌面 · EXAMPLE\rdp-user'), findsOneWidget);
      await tester.tap(_tile(2));
      await _settle(tester);
      session.simulateRdpConnection(connected: false);
      await _settle(tester);
      expect(find.text('对方的远程桌面已断开，画面暂停。'), findsOneWidget);
    });
  });
}
