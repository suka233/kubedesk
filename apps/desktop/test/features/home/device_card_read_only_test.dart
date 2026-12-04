import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/home/device_card.dart';

import '_harness.dart';

const _id = '482113906';
const _differentUser = 'Passwords are only shown to the account signed in at this computer';
const _vacantConsole =
    'While nobody is signed in at the computer, only a local administrator can see the password';
const _unavailable = "The control panel isn't available right now";
const _sessionHint = 'When someone connects, they can choose to enter your Remote Desktop session';

final _learnMore = find.byKey(const ValueKey('device-card-learn-more'));
final _dialog = find.byKey(const ValueKey('device-card-service-dialog'));
final _reason = find.byKey(const ValueKey('device-card-read-only-reason'));

/// What the background service tells every sign-in about this computer.
WindowsHostStatus _status({
  String? deviceId = _id,
  String deviceName = 'Example PC',
  ServerStatusKind serverStatus = ServerStatusKind.online,
  HostServiceReadOnlyReason? reason = HostServiceReadOnlyReason.differentConsoleUser,
  int? sessionId = 2,
  WindowsSessionKind kind = WindowsSessionKind.rdp,
  bool selectable = true,
  bool inventory = true,
}) => WindowsHostStatus(
  deviceId: deviceId,
  deviceName: deviceName,
  serverStatus: serverStatus,
  readOnlyReason: reason,
  currentWindowsSessionId: sessionId,
  windowsSessions: inventory
      ? [
          const HostWindowsSession(
            id: 1,
            kind: WindowsSessionKind.console,
            username: 'Example Owner',
            selectable: true,
          ),
          HostWindowsSession(id: 2, kind: kind, username: 'Example User', selectable: selectable),
        ]
      : null,
);

/// A client that has not heard the public status yet, however the access is.
class _SilentClient extends SpyClient {
  _SilentClient({super.options});

  @override
  WindowsHostStatus? get hostServiceStatus => null;
}

Future<void> _pump(WidgetTester tester, {Size size = const Size(460, 1100)}) async {
  await pumpApp(tester, const SingleChildScrollView(child: DeviceCard()), size: size);
  await tester.pump();
  await tester.pump();
}

/// A change the client announces reaches the card one frame later.
Future<void> _next(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

Future<SpyClient> _readOnly(WidgetTester tester, [WindowsHostStatus? status]) async {
  final env = await createEnv(tester);
  env.client.setHostServiceConnection(HostServiceConnection.readOnly, status: status ?? _status());
  await _pump(tester);
  return env.client;
}

void main() {
  group('the card of a sign-in that only gets the public side of the service', () {
    testWidgets('shows who this computer is, with the line instead of the passwords', (
      tester,
    ) async {
      final client = await _readOnly(tester);

      expect(find.byKey(const ValueKey('device-card-read-only')), findsOneWidget);
      expect(find.text('Example PC'), findsOneWidget);
      expect(find.text('Server connected'), findsOneWidget);
      expect(find.text('YOUR ID'), findsOneWidget);
      expect(find.text('482 113 906'), findsOneWidget);
      expect(find.text(_differentUser), findsOneWidget);
      // Not the name of this app, which is another identity.
      expect(find.text(client.localDevice.name), findsNothing);
    });

    testWidgets('shows none of what needs the full panel', (tester) async {
      await _readOnly(tester);

      expect(find.text('ONE-TIME PASSWORD'), findsNothing);
      expect(find.byIcon(Icons.visibility_outlined), findsNothing);
      expect(find.byIcon(Icons.refresh_rounded), findsNothing);
      expect(find.text('Fixed password'), findsNothing);
      expect(find.byKey(const ValueKey('home-unattended-row')), findsNothing);
      expect(find.text('Invite a guest'), findsNothing);
      expect(find.text('Device fingerprint'), findsNothing);
      expect(find.text('Hosted by the background service'), findsNothing);
    });

    testWidgets('has no way to rename the computer', (tester) async {
      await _readOnly(tester);
      expect(find.byKey(const ValueKey('home-rename-device')), findsNothing);
      expect(find.byIcon(Icons.edit_outlined), findsNothing);
    });

    testWidgets('the ID can be copied, from the ID and from the button', (tester) async {
      final copied = captureClipboard(tester);
      await _readOnly(tester);

      await tester.tap(find.text('482 113 906'));
      await tester.pump();
      expect(copied, [_id]);

      await tester.tap(find.byTooltip('Copy ID'));
      await tester.pump();
      expect(copied, [_id, _id]);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('a name the service does not give is "Unnamed device"', (tester) async {
      await _readOnly(tester, _status(deviceName: '  '));
      expect(find.text('Unnamed device'), findsOneWidget);
    });

    group('the reason is told in one line', () {
      const cases = [
        (HostServiceReadOnlyReason.differentConsoleUser, _differentUser),
        (HostServiceReadOnlyReason.vacantConsoleNeedsAdministrator, _vacantConsole),
        (HostServiceReadOnlyReason.fullPanelUnavailable, _unavailable),
        // A reason this app does not know reaches it as no reason at all.
        (null, _unavailable),
      ];
      for (final (reason, words) in cases) {
        testWidgets('$reason', (tester) async {
          await _readOnly(tester, _status(reason: reason));
          expect(find.text(words), findsOneWidget);
          for (final other in {_differentUser, _vacantConsole, _unavailable}.difference({words})) {
            expect(find.text(other), findsNothing);
          }
          expect(find.descendant(of: _reason, matching: find.text(words)), findsOneWidget);
        });
      }
    });

    group('the line about choosing this session', () {
      testWidgets('is there for a Remote Desktop session others can choose', (tester) async {
        await _readOnly(tester);
        expect(find.text(_sessionHint), findsOneWidget);
        expect(find.byKey(const ValueKey('device-card-read-only-session-hint')), findsOneWidget);
      });

      for (final reason in HostServiceReadOnlyReason.values) {
        testWidgets('goes with the reason $reason', (tester) async {
          await _readOnly(tester, _status(reason: reason));
          expect(find.text(_sessionHint), findsOneWidget);
        });
      }

      testWidgets('is not there when the session cannot be chosen', (tester) async {
        await _readOnly(tester, _status(selectable: false));
        expect(find.text(_sessionHint), findsNothing);
      });

      testWidgets('is not there at the computer itself', (tester) async {
        await _readOnly(tester, _status(sessionId: 1, kind: WindowsSessionKind.console));
        expect(find.text(_sessionHint), findsNothing);
      });

      testWidgets('is not there when the session is the console, even if selectable', (
        tester,
      ) async {
        await _readOnly(tester, _status(kind: WindowsSessionKind.console));
        expect(find.text(_sessionHint), findsNothing);
      });

      testWidgets('is not there while Windows gives no list of sessions', (tester) async {
        await _readOnly(tester, _status(inventory: false));
        expect(find.text(_sessionHint), findsNothing);
      });

      testWidgets('is not there while the number of this session is unknown', (tester) async {
        await _readOnly(tester, _status(sessionId: null));
        expect(find.text(_sessionHint), findsNothing);
      });

      testWidgets('is not there for a session the list does not have', (tester) async {
        await _readOnly(tester, _status(sessionId: 9));
        expect(find.text(_sessionHint), findsNothing);
      });

      testWidgets('is not on the full card, which keeps its old look', (tester) async {
        final env = await createEnv(tester);
        env.client.setHostServiceConnection(HostServiceConnection.attached, status: _status());
        await _pump(tester);
        expect(find.text(_sessionHint), findsNothing);
        expect(find.byKey(const ValueKey('device-card-read-only')), findsNothing);
      });
    });

    group('the state of the server is the service\'s, not the app\'s', () {
      testWidgets('shows what the service says even when the app itself is online', (
        tester,
      ) async {
        final client = await _readOnly(tester, _status(serverStatus: ServerStatusKind.offline));
        expect(client.currentServerStatus.isOnline, isTrue);
        expect(find.text('Not connected'), findsOneWidget);
        expect(find.text('Server connected'), findsNothing);
      });

      testWidgets('connecting and failing read like on the full card', (tester) async {
        final client = await _readOnly(
          tester,
          _status(serverStatus: ServerStatusKind.connecting, deviceId: null),
        );
        expect(find.text('Reconnecting…'), findsOneWidget);
        // The ID is on its way, which is not "none".
        expect(find.text('Registering…'), findsOneWidget);

        client.setHostServiceConnection(
          HostServiceConnection.readOnly,
          status: _status(serverStatus: ServerStatusKind.error),
        );
        await _next(tester);
        expect(find.text("Can't reach the server"), findsOneWidget);
        expect(find.text('Reconnecting…'), findsNothing);
      });

      testWidgets('offers nothing to do about it: these buttons act on the app, not the service', (
        tester,
      ) async {
        final client = await _readOnly(tester, _status(serverStatus: ServerStatusKind.error));
        expect(find.text('Retry'), findsNothing);
        expect(find.text('Server settings'), findsNothing);

        client.setHostServiceConnection(
          HostServiceConnection.readOnly,
          status: _status(serverStatus: ServerStatusKind.offline),
        );
        await _next(tester);
        expect(find.text('Server settings'), findsNothing);
        expect(find.text('Retry now'), findsNothing);
      });

      testWidgets('an ID that is not there says so, and does not send you to the settings', (
        tester,
      ) async {
        await _readOnly(tester, _status(deviceId: null, serverStatus: ServerStatusKind.offline));
        expect(find.text('Not registered'), findsOneWidget);
        expect(find.textContaining('Connect to a server'), findsNothing);
      });
    });

    testWidgets('while the first public status is on its way: one quiet line, no ID', (
      tester,
    ) async {
      final env = await createEnv(
        tester,
        createClient: (options) => _SilentClient(options: options),
      );
      env.client.setHostServiceConnection(HostServiceConnection.readOnly);
      await _pump(tester);

      expect(find.text('Connecting to the background service…'), findsOneWidget);
      expect(find.text('YOUR ID'), findsNothing);
      expect(find.text('ONE-TIME PASSWORD'), findsNothing);
      expect(find.byKey(const ValueKey('home-rename-device')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('the card follows the service', () {
    testWidgets('full to read-only leaves no password behind, and it comes back hidden', (
      tester,
    ) async {
      final env = await createEnv(tester);
      final password = env.client.oneTimePassword;
      expect(password, isNotEmpty);
      await _pump(tester);
      expect(find.text('ONE-TIME PASSWORD'), findsOneWidget);
      // The user had the password showing.
      await tester.tap(find.byIcon(Icons.visibility_outlined));
      await tester.pump();
      expect(find.text(password), findsOneWidget);

      // The console changes hands: this sign-in keeps only the public side.
      env.client.setHostServiceConnection(HostServiceConnection.readOnly, status: _status());
      await _next(tester);
      expect(find.text(password), findsNothing);
      expect(find.text('•' * password.length), findsNothing);
      expect(find.textContaining(password), findsNothing);
      expect(find.text('ONE-TIME PASSWORD'), findsNothing);
      expect(find.text('Fixed password'), findsNothing);
      expect(find.text(_differentUser), findsOneWidget);

      // And back: a new password is not shown just because the old one was.
      env.client.setHostServiceConnection(HostServiceConnection.attached, status: _status());
      await _next(tester);
      expect(find.text('ONE-TIME PASSWORD'), findsOneWidget);
      expect(find.text(env.client.oneTimePassword), findsNothing);
      expect(find.text('•' * env.client.oneTimePassword.length), findsOneWidget);
      expect(find.text(_differentUser), findsNothing);
      expect(find.byKey(const ValueKey('home-rename-device')), findsOneWidget);
    });

    testWidgets('read-only to full shows the whole card', (tester) async {
      final client = await _readOnly(tester);
      client.setHostServiceConnection(HostServiceConnection.attached);
      await _next(tester);

      expect(find.byKey(const ValueKey('device-card-read-only')), findsNothing);
      expect(find.text('YOUR ID'), findsOneWidget);
      expect(find.text('ONE-TIME PASSWORD'), findsOneWidget);
      expect(find.text('Fixed password'), findsOneWidget);
      expect(find.text('Device fingerprint'), findsOneWidget);
    });

    testWidgets('the reason changes while the card stays read-only', (tester) async {
      final client = await _readOnly(tester);
      expect(find.text(_differentUser), findsOneWidget);

      client.setHostServiceConnection(
        HostServiceConnection.readOnly,
        readOnlyReason: HostServiceReadOnlyReason.vacantConsoleNeedsAdministrator,
      );
      await _next(tester);
      expect(find.text(_vacantConsole), findsOneWidget);
      expect(find.text(_differentUser), findsNothing);

      client.setHostServiceConnection(
        HostServiceConnection.readOnly,
        readOnlyReason: HostServiceReadOnlyReason.fullPanelUnavailable,
      );
      await _next(tester);
      expect(find.text(_unavailable), findsOneWidget);
      expect(find.text(_vacantConsole), findsNothing);
    });

    testWidgets('the name, the ID, the state and the session line follow the status', (
      tester,
    ) async {
      final client = await _readOnly(tester);
      expect(find.text(_sessionHint), findsOneWidget);

      client.setHostServiceConnection(
        HostServiceConnection.readOnly,
        status: _status(
          deviceName: 'Renamed PC',
          deviceId: '100200300',
          serverStatus: ServerStatusKind.offline,
          selectable: false,
        ),
      );
      await _next(tester);
      expect(find.text('Renamed PC'), findsOneWidget);
      expect(find.text('Example PC'), findsNothing);
      expect(find.text('100 200 300'), findsOneWidget);
      expect(find.text('482 113 906'), findsNothing);
      expect(find.text('Not connected'), findsOneWidget);
      expect(find.text(_sessionHint), findsNothing);

      client.setHostServiceConnection(
        HostServiceConnection.readOnly,
        status: _status(selectable: true),
      );
      await _next(tester);
      expect(find.text(_sessionHint), findsOneWidget);
    });

    testWidgets('moves between the full card, the read-only card and the older service', (
      tester,
    ) async {
      final client = await _readOnly(tester);
      expect(find.byKey(const ValueKey('device-card-read-only')), findsOneWidget);

      client.setHostServiceConnection(HostServiceConnection.otherSession);
      await _next(tester);
      expect(find.byKey(const ValueKey('device-card-read-only')), findsNothing);
      expect(find.text('Hosted by the background service'), findsOneWidget);
      expect(find.text('YOUR ID'), findsNothing);

      client.setHostServiceConnection(HostServiceConnection.readOnly, status: _status());
      await _next(tester);
      expect(find.byKey(const ValueKey('device-card-read-only')), findsOneWidget);
      expect(find.text('Hosted by the background service'), findsNothing);
      expect(find.text('YOUR ID'), findsOneWidget);

      client.setHostServiceConnection(HostServiceConnection.notRunning);
      await _next(tester);
      expect(find.byKey(const ValueKey('device-card-read-only')), findsNothing);
      expect(find.text('ONE-TIME PASSWORD'), findsOneWidget);
    });

    testWidgets('an open explanation stays while the card changes under it', (tester) async {
      final client = await _readOnly(tester);
      await tester.tap(_learnMore);
      await tester.pumpAndSettle();
      expect(_dialog, findsOneWidget);

      client.setHostServiceConnection(
        HostServiceConnection.readOnly,
        readOnlyReason: HostServiceReadOnlyReason.vacantConsoleNeedsAdministrator,
      );
      await tester.pumpAndSettle();
      expect(_dialog, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Learn more', () {
    testWidgets('opens a short explanation of the service, the passwords and the sessions', (
      tester,
    ) async {
      await _readOnly(tester);
      expect(_dialog, findsNothing);

      await tester.tap(_learnMore);
      await tester.pumpAndSettle();
      expect(_dialog, findsOneWidget);
      expect(find.text('Background service and Remote Desktop'), findsOneWidget);
      expect(find.text('The background service'), findsOneWidget);
      expect(find.textContaining('hosted by the background service'), findsOneWidget);
      expect(find.text('Who can see the passwords'), findsOneWidget);
      expect(find.textContaining('only a local administrator can see them'), findsOneWidget);
      expect(find.text('How others choose a session'), findsOneWidget);
      expect(find.textContaining('choose which signed-in session to enter'), findsOneWidget);
    });

    testWidgets('closes with the button and with Escape, and opens again', (tester) async {
      await _readOnly(tester);

      await tester.tap(_learnMore);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(_dialog, findsNothing);

      await tester.tap(_learnMore);
      await tester.pumpAndSettle();
      expect(_dialog, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(_dialog, findsNothing);

      await tester.tap(_learnMore);
      await tester.pumpAndSettle();
      expect(_dialog, findsOneWidget);
    });
  });

  group('words and room', () {
    testWidgets('reads in Chinese and dark without overflowing a narrow card', (tester) async {
      final env = await createEnv(tester);
      await setLanguage(tester, env, LanguageSetting.zh);
      await setDark(tester, env);
      env.client.setHostServiceConnection(HostServiceConnection.readOnly, status: _status());
      await pumpApp(
        tester,
        const SingleChildScrollView(child: DeviceCard()),
        size: const Size(360, 1100),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('密码只对在这台电脑前登录的账号显示'), findsOneWidget);
      expect(find.text('别人连进来时，可以选择进入你这个远程桌面会话'), findsOneWidget);
      expect(find.text('了解更多'), findsOneWidget);
      expect(find.text('本机 ID'.toUpperCase()), findsOneWidget);
      expect(tester.takeException(), isNull);

      env.client.setHostServiceConnection(
        HostServiceConnection.readOnly,
        readOnlyReason: HostServiceReadOnlyReason.vacantConsoleNeedsAdministrator,
      );
      await _next(tester);
      expect(find.text('控制台没人登录时，只有本机管理员能查看密码'), findsOneWidget);

      env.client.setHostServiceConnection(
        HostServiceConnection.readOnly,
        readOnlyReason: HostServiceReadOnlyReason.fullPanelUnavailable,
      );
      await _next(tester);
      expect(find.text('控制面板暂时不可用'), findsOneWidget);

      await tester.tap(_learnMore);
      await tester.pumpAndSettle();
      expect(find.text('后台服务与远程桌面'), findsOneWidget);
      expect(find.text('谁能看到密码'), findsOneWidget);
      expect(find.text('别人怎么选会话'), findsOneWidget);
      expect(find.text('关闭'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the longest line and the dialog fit a narrow card and a small window', (
      tester,
    ) async {
      final env = await createEnv(tester);
      env.client.setHostServiceConnection(
        HostServiceConnection.readOnly,
        status: _status(reason: HostServiceReadOnlyReason.vacantConsoleNeedsAdministrator),
      );
      await pumpApp(
        tester,
        const SingleChildScrollView(child: DeviceCard()),
        size: const Size(320, 480),
      );
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(_learnMore);
      await tester.pump();
      await tester.tap(_learnMore);
      await tester.pumpAndSettle();
      expect(_dialog, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
