import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';

import '_harness.dart';
import '_lan_harness.dart';

const _hint = 'Guest link: you join as a guest and the other side still has to confirm.';
const _extra = 'The link may have expired or was already used.';

/// A fresh one-time link from the mock host, created outside the fake clock.
Future<GuestShare> _share(WidgetTester tester, LanTestClient client) async =>
    (await tester.runAsync(
      () => client.createGuestShare(permissions: {SessionPermission.view, SessionPermission.chat}),
    ))!;

/// Opacity of the connection option labelled [label], or null when it is not dimmed.
double? _dimmed(WidgetTester tester, String label) {
  final dim = find.ancestor(of: find.text(label), matching: find.byType(Opacity));
  return dim.evaluate().isEmpty ? null : tester.widget<Opacity>(dim.first).opacity;
}

void main() {
  group('looksLikeGuestLink', () {
    test('recognises the guest scheme, ignoring case and surrounding spaces', () {
      expect(
        looksLikeGuestLink('kubedesk://guest?server=https%3A%2F%2Fexample.com&id=a&code=b'),
        isTrue,
      );
      expect(looksLikeGuestLink('  KubeDesk://Guest?id=a'), isTrue);
      expect(looksLikeGuestLink('kubedesk://guest'), isTrue);
    });

    test('plain IDs and other links are not guest links', () {
      for (final text in [
        '',
        'office-pc',
        '123456789',
        'kubedesk://connect?id=a',
        'https://example.com/kubedesk://guest',
        'kubedesk:/guest',
      ]) {
        expect(looksLikeGuestLink(text), isFalse, reason: text);
      }
    });

    testWidgets('joinsAsGuest also needs a client that can join through a link', (tester) async {
      await createLanEnv(tester);
      expect(joinsAsGuest('kubedesk://guest?id=a'), isTrue);
      expect(joinsAsGuest('office-pc'), isFalse);
      KubeDeskClient.instance = BareClient(const []);
      expect(joinsAsGuest('kubedesk://guest?id=a'), isFalse);
    });
  });

  group('the connect field', () {
    testWidgets('shows a hint and greys the options out while a guest link is typed', (
      tester,
    ) async {
      final (_, client) = await createLanEnv(tester);
      final share = await _share(tester, client);
      await pumpApp(tester, const HomePage());

      expect(find.text(_hint), findsNothing);
      expect(_dimmed(tester, 'View only'), isNull);
      expect(_dimmed(tester, 'Route'), isNull);

      await typeId(tester, share.url);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(_hint), findsOneWidget);
      expect(_dimmed(tester, 'View only'), 0.45);
      expect(find.byTooltip('Connection options do not apply to guest links.'), findsOneWidget);
      // Toggling a greyed option does nothing.
      await tester.tap(find.text('View only'), warnIfMissed: false);
      await tester.pump();
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);

      await typeId(tester, 'office-pc');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(_hint), findsNothing);
      expect(_dimmed(tester, 'View only'), isNull);
    });

    testWidgets('Enter on a guest link joins through it and opens a session tab', (tester) async {
      final (env, client) = await createLanEnv(tester);
      client.guestApproval = (_) async => true;
      final share = await _share(tester, client);
      await pumpApp(tester, const HomePage());

      await typeId(tester, share.url);
      await submitField(tester);
      await settle(tester);

      expect(env.workspace.mainWindow.tabs, hasLength(2));
      final id = Uri.parse(share.url).queryParameters['id'];
      expect(client.requests.single.peerId, id);
      // The session only has what the link granted.
      expect(client.mockSessions.single.assistance.grantedPermissions, share.permissions);
      expect(ConnectFlow.running.value, isFalse);
    });

    testWidgets('the Connect button does the same and the progress names the device', (
      tester,
    ) async {
      final (env, client) = await createLanEnv(tester);
      client.guestApproval = (_) async => true;
      client.gate = Completer<void>();
      final share = await _share(tester, client);
      await pumpApp(tester, const HomePage());

      await typeId(tester, share.url);
      await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
      await tester.pump();
      await tester.pump();
      expect(
        find.text('Connecting to ${Uri.parse(share.url).queryParameters['id']}'),
        findsOneWidget,
      );
      client.gate!.complete();
      await settle(tester);
      expect(env.workspace.mainWindow.tabs, hasLength(2));
    });

    testWidgets('a host that declines leads to an explanation without Retry', (tester) async {
      final (env, client) = await createLanEnv(tester);
      final share = await _share(tester, client);
      await pumpApp(tester, const HomePage());

      await typeId(tester, share.url);
      await submitField(tester);
      await settle(tester);

      expect(find.text('Connection declined'), findsOneWidget);
      expect(find.textContaining(_extra), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      expect(env.workspace.mainWindow.tabs, hasLength(2));

      await tester.tap(find.text('Close tab'));
      await settle(tester);
      expect(ConnectFlow.running.value, isFalse);
      // The field keeps the link so the user can see what was tried.
      expect(tester.widget<TextField>(idField()).controller!.text, share.url);
    });

    testWidgets('a link that was used before is refused with the same explanation', (
      tester,
    ) async {
      final (_, client) = await createLanEnv(tester);
      client.guestApproval = (_) async => true;
      final share = await _share(tester, client);
      await pumpApp(tester, const HomePage());

      await typeId(tester, share.url);
      await submitField(tester);
      await settle(tester);
      await typeId(tester, share.url);
      await submitField(tester);
      await settle(tester);
      expect(find.textContaining(_extra), findsOneWidget);
    });

    testWidgets('an ordinary ID still goes through the normal connect', (tester) async {
      final (_, client) = await createLanEnv(tester);
      await pumpApp(tester, const HomePage());
      await typeId(tester, 'demo');
      await submitField(tester);
      await settle(tester);
      expect(client.requests.single.peerId, 'demo');
    });
  });

  group('looks', () {
    for (final dark in [false, true]) {
      testWidgets('the hint fits in Chinese${dark ? ' dark' : ''}', (tester) async {
        final (env, client) = await createLanEnv(tester);
        await env.settings.update(
          (s) => s.copyWith(
            language: LanguageSetting.zh,
            theme: dark ? ThemeSetting.dark : ThemeSetting.light,
          ),
        );
        final share = await _share(tester, client);
        await pumpApp(tester, const HomePage(), size: const Size(560, 700));
        await typeId(tester, share.url);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('访客链接：你将以访客身份加入，对方仍需确认。'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await submitField(tester);
        await settle(tester);
        expect(find.textContaining('链接可能已过期，或已被使用过。'), findsOneWidget);
      });
    }
  });
}
