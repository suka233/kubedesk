import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/brand.dart';
import 'package:kubedesk_desktop/features/connect/connect_cards.dart';
import 'package:kubedesk_desktop/features/connect/connect_dialogs.dart';
import 'package:kubedesk_desktop/features/connect/connect_errors.dart';
import 'package:kubedesk_desktop/features/connect/connection_tab.dart';
import 'package:kubedesk_desktop/features/session/brand_bricks.dart';
import 'package:kubedesk_desktop/features/session/session_loading.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '../session/_harness.dart';

const _peer = 'Design Mac mini';

extension on ConnectionTab {
  /// Puts a card in the tab and leaves the answer to the card's own callback.
  void show<T>(Widget Function(ValueChanged<T?>) build, {required ConnectCardKind kind}) =>
      unawaited(ask<T>(build, kind: kind));
}

Future<ConnectionTab> _pumpTab(
  WidgetTester tester, {
  Size size = const Size(960, 600),
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
}) async {
  final tab = ConnectionTab(_peer)..begin(usePassword: () {});
  await pumpSession(
    tester,
    ConnectionTabPage(connection: tab, onClose: () => tab.close()),
    size: size,
    locale: locale,
    brightness: brightness,
  );
  return tab;
}

/// Lets what opens or folds away on the page finish. Things that open inside a
/// card are followed by the room the card makes for them, so it takes two rounds.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump(const Duration(milliseconds: 600));
}

AppLocalizations _l(Locale locale) => lookupAppLocalizations(locale);

void main() {
  setUp(() => Brand.productName = 'KubeDesk');

  group('formatSas', () {
    test('six digits are shown in two groups, anything else as it came', () {
      expect(formatSas('483921'), '483 921');
      expect(formatSas(' 483921 '), '483 921');
      expect(formatSas('483 921'), '483 921');
      expect(formatSas('ABC-123'), 'ABC-123');
      expect(formatSas('12345'), '12345');
    });
  });

  group('the password card', () {
    Future<List<PasswordEntry?>> open(
      WidgetTester tester, {
      bool wrong = false,
      bool canRemember = true,
      String? notice,
      Locale locale = const Locale('en'),
      Size size = const Size(960, 600),
    }) async {
      final tab = await _pumpTab(tester, locale: locale, size: size);
      final answers = <PasswordEntry?>[];
      tab.show<PasswordEntry>(
        (answer) => ConnectPasswordCard(
          peerName: _peer,
          wasWrong: wrong,
          canRemember: canRemember,
          notice: notice,
          onAnswer: (entry) {
            answers.add(entry);
            answer(entry);
          },
        ),
        kind: ConnectCardKind.password,
      );
      await tester.pump();
      await _settle(tester);
      return answers;
    }

    testWidgets('explains why, has the focus in the field and Enter sends it', (tester) async {
      final answers = await open(tester);
      expect(find.text('Password required'), findsOneWidget);
      expect(find.textContaining('$_peer uses a password'), findsOneWidget);
      expect(find.text('Use its one-time password or its fixed password.'), findsOneWidget);
      final field = tester.widget<TextField>(find.byKey(const ValueKey('connect-password-field')));
      expect(field.focusNode!.hasPrimaryFocus, isTrue);

      // Nothing is sent while the field is empty.
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pump();
      expect(answers, isEmpty);
      expect(field.focusNode!.hasPrimaryFocus, isTrue);

      await tester.enterText(find.byType(TextField), 'swordfish');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pump();
      expect(answers.single!.password, 'swordfish');
      expect(answers.single!.remember, isFalse);
    });

    testWidgets('a refused password is said kindly next to the field', (tester) async {
      await open(tester, wrong: true);
      expect(find.text('Wrong password'), findsOneWidget);
      expect(find.textContaining('One-time passwords can change'), findsOneWidget);
      expect(find.text('That password was not accepted. Check it and try again.'), findsOneWidget);
      // The reason for the password was said the first time.
      expect(find.textContaining('uses a password'), findsNothing);
      final field = tester.widget<TextField>(find.byKey(const ValueKey('connect-password-field')));
      expect(field.focusNode!.hasPrimaryFocus, isTrue);
    });

    testWidgets('the box to remember is only offered where it can work', (tester) async {
      final answers = await open(tester);
      await tester.enterText(find.byType(TextField), 'pw');
      await tester.tap(find.byKey(const ValueKey('remember-password')));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
      await tester.pump();
      expect(answers.single!.remember, isTrue);
    });

    testWidgets('without it the box is not there, and Cancel answers null', (tester) async {
      final answers = await open(tester, canRemember: false, notice: 'Saved one stopped working');
      expect(find.byKey(const ValueKey('remember-password')), findsNothing);
      expect(find.text('Saved one stopped working'), findsOneWidget);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
      await tester.pump();
      expect(answers, [null]);
    });

    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('fits a narrow window in $locale', (tester) async {
        await open(
          tester,
          wrong: true,
          notice: 'x' * 60,
          size: const Size(320, 480),
          locale: locale,
        );
        expect(tester.takeException(), isNull);
        final card = tester.getRect(find.byType(ConnectCardFrame));
        expect(const Rect.fromLTWH(0, 0, 320, 480).inflate(0.5).contains(card.topLeft), isTrue);
        expect(const Rect.fromLTWH(0, 0, 320, 480).inflate(0.5).contains(card.bottomRight), isTrue);
      });
    }
  });

  group('the identity card', () {
    testWidgets('names the risk and the way to judge it, and gates the risky button', (
      tester,
    ) async {
      final tab = await _pumpTab(tester);
      final answers = <bool?>[];
      tab.show<bool>(
        (answer) => ConnectKeyChangedCard(
          peerName: _peer,
          onAnswer: (accepted) {
            answers.add(accepted);
            answer(accepted);
          },
        ),
        kind: ConnectCardKind.identity,
      );
      await tester.pump();
      await _settle(tester);

      expect(find.text('Device identity changed'), findsOneWidget);
      expect(find.textContaining('KubeDesk keeps the security key'), findsOneWidget);
      expect(find.textContaining('someone is posing as the device'), findsOneWidget);
      expect(find.textContaining('not through this connection'), findsOneWidget);

      final anyway = find.widgetWithText(OutlinedButton, 'Connect anyway');
      final cancel = find.widgetWithText(FilledButton, 'Cancel');
      expect(tester.widget<OutlinedButton>(anyway).onPressed, isNull);
      expect(tester.widget<FilledButton>(cancel).autofocus, isTrue);

      await tester.tap(find.byKey(const ValueKey('confirm-new-identity')));
      await tester.pump();
      expect(tester.widget<OutlinedButton>(anyway).onPressed, isNotNull);
      await tester.tap(anyway);
      await tester.pump();
      expect(answers, [true]);
    });

    testWidgets('the safe way out answers false', (tester) async {
      final tab = await _pumpTab(tester, locale: const Locale('zh'));
      final answers = <bool?>[];
      tab.show<bool>(
        (answer) => ConnectKeyChangedCard(
          peerName: _peer,
          onAnswer: (accepted) {
            answers.add(accepted);
            answer(accepted);
          },
        ),
        kind: ConnectCardKind.identity,
      );
      await tester.pump();
      await _settle(tester);
      expect(find.text('设备身份发生了变化'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '取消'));
      await tester.pump();
      expect(answers, [false]);
    });
  });

  group('the failure card', () {
    Future<List<ConnectErrorAction>> open(
      WidgetTester tester,
      KdError error, {
      Locale locale = const Locale('en'),
      Size size = const Size(960, 600),
      bool retryEnabled = true,
    }) async {
      final tab = await _pumpTab(tester, locale: locale, size: size);
      final info = describeConnectError(_l(locale), error, peerId: _peer);
      final actions = <ConnectErrorAction>[];
      tab.show<ConnectErrorAction>(
        (answer) => ConnectErrorCard(
          info: info,
          retryEnabled: retryEnabled,
          onAction: (action) {
            actions.add(action);
            answer(action);
          },
        ),
        kind: ConnectCardKind.failure,
      );
      await tester.pump();
      await _settle(tester);
      return actions;
    }

    testWidgets('Retry is the main button and Close tab the quiet one', (tester) async {
      final actions = await open(tester, const KdError(KdErrorCode.offline));
      expect(find.text('Device is offline'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Retry'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Close tab'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Retry')).autofocus,
        isTrue,
      );
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(actions, [ConnectErrorAction.retry]);
    });

    testWidgets('where nothing can be retried, closing is the main button', (tester) async {
      final actions = await open(tester, const KdError(KdErrorCode.notFound));
      expect(find.text('Retry'), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Close tab'), findsOneWidget);
      await tester.tap(find.text('Close tab'));
      await tester.pump();
      expect(actions, [ConnectErrorAction.close]);
    });

    testWidgets('Retry waits while another connection is being made', (tester) async {
      await open(tester, const KdError(KdErrorCode.network), retryEnabled: false);
      expect(
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Retry')).onPressed,
        isNull,
      );
    });

    testWidgets('a wrong server key leads to the settings', (tester) async {
      final actions = await open(tester, const KdError(KdErrorCode.serverKeyMismatch));
      expect(find.widgetWithText(FilledButton, 'Open server settings'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      await tester.tap(find.text('Open server settings'));
      await tester.pump();
      expect(actions, [ConnectErrorAction.openSettings]);
    });

    testWidgets('the technical details are folded until asked for', (tester) async {
      await open(
        tester,
        const KdError.withReason(KdErrorCode.network, 'idle_timeout', 'closed after 30s'),
      );
      expect(find.text('Technical details'), findsOneWidget);
      expect(find.text('idle_timeout'), findsNothing);
      expect(find.text('closed after 30s'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('connect-error-details')));
      await tester.pump();
      await _settle(tester);
      expect(find.text('network'), findsOneWidget);
      expect(find.text('idle_timeout'), findsOneWidget);
      expect(find.text('closed after 30s'), findsOneWidget);
      expect(find.byTooltip('Copy details'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('connect-error-details')));
      await tester.pump();
      await _settle(tester);
      expect(find.text('idle_timeout'), findsNothing);
    });

    testWidgets('the details leave out what the core did not say', (tester) async {
      await open(tester, const KdError(KdErrorCode.offline));
      await tester.tap(find.byKey(const ValueKey('connect-error-details')));
      await tester.pump();
      await _settle(tester);
      expect(find.text('Error code'), findsOneWidget);
      expect(find.text('Reason'), findsNothing);
      expect(find.text('Message'), findsNothing);
    });

    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('fits a narrow window with the details open in $locale', (tester) async {
        await open(
          tester,
          const KdError.withReason(
            KdErrorCode.serverUnavailable,
            'dns_failure_for_a_very_long_host_name_that_does_not_break',
            'lookup of kubedesk.example.invalid failed: no such host, no such host, no such host',
          ),
          locale: locale,
          size: const Size(320, 480),
        );
        await tester.tap(find.byKey(const ValueKey('connect-error-details')));
        await tester.pump();
        await _settle(tester);
        expect(tester.takeException(), isNull);
        final card = tester.getRect(find.byType(ConnectCardFrame));
        expect(const Rect.fromLTWH(0, 0, 320, 480).inflate(0.5).contains(card.topLeft), isTrue);
        expect(const Rect.fromLTWH(0, 0, 320, 480).inflate(0.5).contains(card.bottomRight), isTrue);
      });
    }

    testWidgets('the failed step is marked', (tester) async {
      final tab = await _pumpTab(tester);
      tab.stage(SessionStateKind.waitingApproval);
      tab.show<ConnectErrorAction>(
        (answer) => ConnectErrorCard(
          info: describeConnectError(
            _l(const Locale('en')),
            const KdError(KdErrorCode.rejected),
            peerId: _peer,
          ),
          onAction: answer,
        ),
        kind: ConnectCardKind.failure,
      );
      await tester.pump();
      await _settle(tester);
      final layer = tester.widget<SessionLoadingView>(find.byType(SessionLoadingView));
      expect(layer.progress.failed, isTrue);
      expect(layer.progress.stage, SessionLoadStage.approval);
      expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    });
  });

  group('the security code', () {
    testWidgets('is shown big while waiting for the other side, and only then', (tester) async {
      final tab = await _pumpTab(tester);
      tab.sas('483921');
      await tester.pump();
      await _settle(tester);
      expect(find.byType(ConnectSasPanel), findsNothing);

      tab.stage(SessionStateKind.waitingApproval);
      await tester.pump();
      await _settle(tester);
      expect(find.byType(ConnectSasPanel), findsOneWidget);
      expect(find.text('Check the security code'), findsOneWidget);
      expect(find.text('483 921'), findsOneWidget);
      expect(find.textContaining('$_peer shows a security code'), findsOneWidget);
      expect(find.bySemanticsLabel('Security code: 4 8 3 9 2 1'), findsOneWidget);
      // The waiting buttons are still there.
      expect(find.byKey(const ValueKey('connect-cancel')), findsOneWidget);
      expect(find.byKey(const ValueKey('use-password')), findsOneWidget);
    });

    testWidgets('fits a narrow window together with a notice', (tester) async {
      final tab = ConnectionTab(_peer)..begin(notice: 'The saved password no longer works.');
      await pumpSession(
        tester,
        ConnectionTabPage(connection: tab, onClose: () {}),
        size: const Size(320, 480),
      );
      tab
        ..stage(SessionStateKind.waitingApproval)
        ..sas('483921');
      await tester.pump();
      await _settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('483 921'), findsOneWidget);
      final box = tester.getRect(find.byKey(const ValueKey('connect-cancel')));
      expect(const Rect.fromLTWH(0, 0, 320, 480).inflate(0.5).contains(box.bottomRight), isTrue);
    });
  });

  group('the card and the loading screen are one', () {
    testWidgets('the bricks keep going when a card comes and goes', (tester) async {
      final tab = await _pumpTab(tester);
      tab.stage(SessionStateKind.authenticating);
      await tester.pump();
      final before = tester.state(find.byType(BrickLoader));

      tab.show<PasswordEntry>(
        (answer) => ConnectPasswordCard(
          peerName: _peer,
          wasWrong: false,
          canRemember: false,
          onAnswer: answer,
        ),
        kind: ConnectCardKind.password,
      );
      await tester.pump();
      await _settle(tester);
      expect(find.byType(ConnectPasswordCard), findsOneWidget);
      expect(tester.state(find.byType(BrickLoader)), same(before));
      // The sentence about connecting gives way to the card.
      expect(find.text('Connecting to $_peer'), findsNothing);

      tab.begin();
      await tester.pump();
      await _settle(tester);
      expect(find.byType(ConnectPasswordCard), findsNothing);
      expect(find.text('Connecting to $_peer'), findsOneWidget);
      expect(tester.state(find.byType(BrickLoader)), same(before));
    });

    testWidgets('a password or identity card sits on the step of the secure link', (tester) async {
      final tab = await _pumpTab(tester);
      tab
        ..stage(SessionStateKind.waitingApproval)
        ..show<PasswordEntry>(
          (answer) => ConnectPasswordCard(
            peerName: _peer,
            wasWrong: false,
            canRemember: false,
            onAnswer: answer,
          ),
          kind: ConnectCardKind.password,
        );
      await tester.pump();
      final view = tester.widget<SessionLoadingView>(find.byType(SessionLoadingView));
      expect(view.progress.stage, SessionLoadStage.authenticating);
      // The other side is not asked when a password is typed.
      expect(view.progress.approvalSeen, isFalse);
      expect(view.progress.failed, isFalse);
    });

    testWidgets('Escape closes the tab from a card too', (tester) async {
      final tab = await _pumpTab(tester);
      tab.show<PasswordEntry>(
        (answer) => ConnectPasswordCard(
          peerName: _peer,
          wasWrong: false,
          canRemember: false,
          onAnswer: answer,
        ),
        kind: ConnectCardKind.password,
      );
      await tester.pump();
      await _settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(tab.isClosed, isTrue);
    });

    for (final dark in [false, true]) {
      testWidgets('every card draws without an exception (${dark ? 'dark' : 'light'})', (
        tester,
      ) async {
        final tab = await _pumpTab(
          tester,
          brightness: dark ? Brightness.dark : Brightness.light,
        );
        for (final code in [KdErrorCode.timeout, KdErrorCode.linuxTextConsole, 'weird']) {
          tab.show<ConnectErrorAction>(
            (answer) => ConnectErrorCard(
              info: describeConnectError(_l(const Locale('en')), KdError(code), peerId: _peer),
              onAction: answer,
            ),
            kind: ConnectCardKind.failure,
          );
          await tester.pump();
          await _settle(tester);
          expect(find.byType(ConnectErrorCard), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      });
    }
  });
}
