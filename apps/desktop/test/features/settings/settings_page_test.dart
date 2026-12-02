import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_bridge/native.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/settings/settings_accept.dart';
import 'package:kubedesk_desktop/features/settings/settings_page.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';

import '../../../../../flutter_packages/kd_bridge/test/native/_settings_api.dart';
import '../onboarding/_harness.dart';

const _configured = AppSettings(serverAddress: 'https://example.com');

/// Counts the requests to reconnect the server right now.
class _ReconnectCounter extends MockKubeDeskClient {
  _ReconnectCounter({super.options});

  int reconnects = 0;

  @override
  Future<void> reconnectServer() {
    reconnects++;
    return super.reconnectServer();
  }
}

Future<void> _pumpSettings(
  WidgetTester tester, {
  VoidCallback? onBack,
  // Tests render with a wide placeholder font, so the default surface is tall.
  Size size = const Size(940, 7000),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  setTestSize(tester, size);
  await tester.pumpWidget(
    harness(
      SettingsPage(onBack: onBack ?? () {}),
      brightness: brightness,
      locale: locale,
    ),
  );
  await tester.pumpAndSettle();
}

Finder _in(String key, String text) =>
    find.descendant(of: find.byKey(ValueKey(key)), matching: find.text(text));

void main() {
  testWidgets('macOS settings permission queries stay bounded when idle', (tester) async {
    final api = FakeSettingsApi()..install();
    final directory = Directory.systemTemp.createTempSync('settings-permissions-');
    final client = NativeKubeDeskClient();
    final settings = SettingsController(client);
    final messenger = tester.binding.defaultBinaryMessenger;
    var permissionCalls = 0;
    Completer<void>? nextCheck;
    messenger.setMockMethodCallHandler(const MethodChannel('kubedesk/texture'), (call) async {
      expect(call.method, 'permissions');
      nextCheck?.complete();
      nextCheck = null;
      if (++permissionCalls > 20) throw PlatformException(code: 'permission_query_limit');
      return {'applicable': true, 'screenRecording': true, 'accessibility': true};
    });
    messenger.setMockMethodCallHandler(
      const MethodChannel('kubedesk/maintenance'),
      (call) async => throw PlatformException(code: 'unavailable'),
    );
    KubeDeskClient.instance = client;
    SettingsController.instance = settings;
    try {
      await tester.runAsync(() async {
        await client.start(dataDir: directory.path);
        await settings.load();
      });
      await _pumpSettings(tester);
      expect(find.text('Unattended access'), findsOneWidget);
      final afterMount = permissionCalls;
      expect(afterMount, inInclusiveRange(2, 4));

      await tester.runAsync(() async {
        final nextPoll = Completer<void>();
        nextCheck = nextPoll;
        await nextPoll.future.timeout(const Duration(seconds: 5));
      });
      await tester.pump(const Duration(seconds: 1));
      expect(permissionCalls, afterMount + 1);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      settings.dispose();
      await tester.runAsync(() async {
        await client.dispose();
        await api.dispose();
        await directory.delete(recursive: true);
      });
    }
  }, skip: !Platform.isMacOS);

  testWidgets('shows the saved state of every control', (tester) async {
    await TestEnv.create(
      initial: const AppSettings(
        serverAddress: 'https://example.com',
        theme: ThemeSetting.dark,
        tabBarPosition: TabBarPosition.left,
        language: LanguageSetting.en,
        keyboardMode: KeyboardMode.translate,
        approvalMode: ApprovalMode.passwordDirect,
        otpLength: 8,
        launchAtLogin: true,
        defaultPermissions: {Permission.view, Permission.file},
      ),
    );
    await _pumpSettings(tester);

    expect(find.text('https://example.com'), findsOneWidget);
    expect(find.text('Online'), findsOneWidget);
    expect(
      tester.widget<AcceptModeOptions>(find.byType(AcceptModeOptions)).value,
      ApprovalMode.passwordDirect,
    );
    expect(
      tester.widget<Switch>(find.byKey(const ValueKey('settings-launch-at-login'))).value,
      isTrue,
    );
    expect(find.text('Not set'), findsOneWidget);
    expect(find.text('Set password…'), findsOneWidget);
    expect(find.text('KubeDesk Dev'), findsWidgets);
    expect(find.text('desk-482907'), findsOneWidget);
    expect(find.text('Studio Mac'), findsWidgets);
    expect(find.text('a3f2'), findsOneWidget);
    expect(find.text('7c3a'), findsOneWidget);
  });

  testWidgets('without a server the page offers to set one up', (tester) async {
    final env = await TestEnv.create();
    await _pumpSettings(tester);
    expect(find.text('Not configured'), findsOneWidget);
    expect(find.text('Set up server…'), findsOneWidget);
    expect(find.text('Online'), findsNothing);
    expect(find.text('Not registered'), findsOneWidget);
    expect(env.client.localDevice.id, isNull);
  });

  testWidgets('theme, tab bar position and language are saved immediately', (tester) async {
    final env = await TestEnv.create(initial: _configured);
    await _pumpSettings(tester);

    await tester.tap(_in('settings-theme', 'Dark'));
    await tester.pump();
    expect(env.settings.value.theme, ThemeSetting.dark);
    expect((await env.client.loadSettings()).theme, ThemeSetting.dark);

    await tester.tap(_in('settings-tab-bar', 'Left'));
    await tester.pump();
    expect(env.settings.value.tabBarPosition, TabBarPosition.left);
    expect((await env.client.loadSettings()).tabBarPosition, TabBarPosition.left);

    await tester.tap(_in('settings-language', '中文'));
    await tester.pump();
    expect(env.settings.value.language, LanguageSetting.zh);
    expect((await env.client.loadSettings()).language, LanguageSetting.zh);

    await tester.tap(_in('settings-theme', 'Light'));
    await tester.tap(_in('settings-language', 'System'));
    await tester.pump();
    expect(env.settings.value.theme, ThemeSetting.light);
    expect(env.settings.value.language, LanguageSetting.system);
  });

  testWidgets('connection defaults are saved', (tester) async {
    final env = await TestEnv.create(initial: _configured);
    await _pumpSettings(tester);

    await tester.tap(_in('settings-quality', 'Speed'));
    await tester.tap(_in('settings-keyboard', 'Translate'));
    await tester.pump();
    final saved = await env.client.loadSettings();
    expect(saved.defaultQuality, QualityPreset.speed);
    expect(saved.keyboardMode, KeyboardMode.translate);

    await tester.tap(_in('settings-quality', 'Quality'));
    await tester.tap(_in('settings-keyboard', 'Mapped'));
    await tester.pump();
    final again = await env.client.loadSettings();
    expect(again.defaultQuality, QualityPreset.quality);
    expect(again.keyboardMode, KeyboardMode.mapped);
  });

  testWidgets('the Mac-style shortcuts default is on and is saved', (tester) async {
    final env = await TestEnv.create(initial: _configured);
    await _pumpSettings(tester);
    final tile = find.byKey(const ValueKey('settings-mac-shortcuts'));
    expect(find.text('Mac-style shortcuts'), findsOneWidget);
    expect(tester.widget<Switch>(tile).value, isTrue);

    await tester.tap(tile);
    await tester.pump();
    expect(tester.widget<Switch>(tile).value, isFalse);
    expect((await env.client.loadSettings()).macShortcutMapping, isFalse);

    await tester.tap(tile);
    await tester.pump();
    expect((await env.client.loadSettings()).macShortcutMapping, isTrue);
  });

  testWidgets('the accept mode, background switch and password length are saved', (tester) async {
    final env = await TestEnv.create(initial: _configured);
    await _pumpSettings(tester);
    expect(
      tester.widget<AcceptModeOptions>(find.byType(AcceptModeOptions)).value,
      ApprovalMode.fixedPasswordDirect,
    );

    await tester.tap(find.byKey(const ValueKey('settings-accept-passwordDirect')));
    await tester.tap(find.byKey(const ValueKey('settings-launch-at-login')));
    await tester.pump();
    var saved = await env.client.loadSettings();
    expect(saved.approvalMode, ApprovalMode.passwordDirect);
    expect(saved.launchAtLogin, isTrue);

    await tester.tap(_in('settings-otp-length', '10'));
    await tester.pump();
    saved = await env.client.loadSettings();
    expect(saved.otpLength, 10);
    expect(env.client.oneTimePassword, hasLength(10));

    await tester.tap(find.byKey(const ValueKey('settings-accept-alwaysConfirm')));
    await tester.pump();
    expect((await env.client.loadSettings()).approvalMode, ApprovalMode.alwaysConfirm);
    await tester.tap(find.byKey(const ValueKey('settings-accept-fixedPasswordDirect')));
    await tester.pump();
    expect((await env.client.loadSettings()).approvalMode, ApprovalMode.fixedPasswordDirect);
  });

  testWidgets('default permission chips toggle, and viewing stays locked on', (tester) async {
    final env = await TestEnv.create(initial: _configured);
    await _pumpSettings(tester);

    Set<Permission> perms() => env.settings.value.defaultPermissions;
    expect(perms(), contains(Permission.clipboard));

    await tester.tap(find.text('Clipboard'));
    await tester.pump();
    expect(perms(), isNot(contains(Permission.clipboard)));
    expect((await env.client.loadSettings()).defaultPermissions, perms());

    await tester.tap(find.text('Audio'));
    await tester.pump();
    expect(perms(), contains(Permission.audio));

    await tester.tap(find.text('Clipboard'));
    await tester.pump();
    expect(perms(), contains(Permission.clipboard));

    // The locked chip ignores taps.
    await tester.tap(find.text('View screen'));
    await tester.pump();
    expect(perms(), contains(Permission.view));
    expect(find.byIcon(Icons.lock_outline_rounded), findsOneWidget);
  });

  testWidgets('the arrow keys change a segmented value once it has focus', (tester) async {
    final env = await TestEnv.create(initial: _configured);
    await _pumpSettings(tester);

    await tester.tap(_in('settings-theme', 'Light'));
    await tester.pump();
    expect(env.settings.value.theme, ThemeSetting.light);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(env.settings.value.theme, ThemeSetting.dark);
    // Already at the end: stays.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(env.settings.value.theme, ThemeSetting.dark);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(env.settings.value.theme, ThemeSetting.light);
  });

  testWidgets('the back button and Escape both leave the page', (tester) async {
    await TestEnv.create(initial: _configured);
    var backs = 0;
    await _pumpSettings(tester, onBack: () => backs++);
    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    expect(backs, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(backs, 2);
  });

  group('server', () {
    testWidgets('changing the server runs the verification dialog and saves the address', (
      tester,
    ) async {
      final env = await TestEnv.create(initial: _configured);
      await _pumpSettings(tester);

      await tester.tap(find.text('Change server…'));
      await tester.pumpAndSettle();
      expect(find.text('Change server'), findsOneWidget);
      // The dialog starts from the current address.
      final dialogField = find.descendant(
        of: find.byType(KdDialog),
        matching: find.byType(TextField),
      );
      expect(tester.widget<TextField>(dialogField).controller!.text, 'https://example.com');

      await tester.enterText(dialogField, 'new.example.com');
      await tester.pump();
      await tester.tap(find.text('Check server'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Trust and continue'));
      await tester.pumpAndSettle();

      expect(find.text('Change server'), findsNothing);
      expect(find.text('Server updated'), findsOneWidget);
      expect(env.settings.value.serverAddress, 'https://new.example.com');
      expect((await env.client.loadSettings()).serverAddress, 'https://new.example.com');
    });

    testWidgets('cancelling the dialog keeps the address', (tester) async {
      final env = await TestEnv.create(initial: _configured);
      await _pumpSettings(tester);
      await tester.tap(find.text('Change server…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(env.settings.value.serverAddress, 'https://example.com');
    });

    testWidgets('the status pill follows the server status', (tester) async {
      final env = await TestEnv.create(initial: _configured);
      await _pumpSettings(tester);
      expect(find.text('Online'), findsOneWidget);

      env.client.setServerStatus(const ServerStatus.offline());
      await tester.pumpAndSettle();
      expect(find.text('Offline'), findsOneWidget);

      env.client.setServerStatus(const ServerStatus.error(KdErrorCode.network));
      await tester.pumpAndSettle();
      expect(find.text('Connection problem'), findsOneWidget);

      env.client.setServerStatus(const ServerStatus.online('desk-482907'));
      await tester.pumpAndSettle();
      expect(find.text('Online'), findsOneWidget);
    });

    testWidgets('Reconnect shows while the server cannot be reached and asks for a try now', (
      tester,
    ) async {
      final env = await TestEnv.create(
        initial: _configured,
        createClient: (options) => _ReconnectCounter(options: options),
      );
      final client = env.client as _ReconnectCounter;
      await _pumpSettings(tester);
      final reconnect = find.byKey(const ValueKey('settings-server-reconnect'));
      expect(reconnect, findsNothing);

      // Trying right now: nothing to hurry.
      client.setServerStatus(const ServerStatus.connecting());
      await tester.pump();
      await tester.pump();
      expect(reconnect, findsNothing);

      client.setServerStatus(ServerStatus.connecting(retryAt: DateTime.now()));
      await tester.pump();
      await tester.pump();
      expect(reconnect, findsOneWidget);
      expect(find.text('Reconnect'), findsOneWidget);

      client.setServerStatus(const ServerStatus.error(KdErrorCode.network));
      await tester.pump();
      await tester.pump();
      await tester.tap(reconnect);
      await tester.pump();
      expect(client.reconnects, 1);

      client.setServerStatus(const ServerStatus.online('desk-482907'));
      await tester.pump();
      await tester.pump();
      expect(reconnect, findsNothing);
    });
  });

  group('fixed password', () {
    Future<void> openDialog(WidgetTester tester) async {
      await tester.tap(find.text('Set password…'));
      await tester.pumpAndSettle();
    }

    testWidgets('validates length and confirmation before it can be saved', (tester) async {
      final env = await TestEnv.create(initial: _configured);
      await _pumpSettings(tester);
      await openDialog(tester);

      FilledButton save() => tester.widget(find.widgetWithText(FilledButton, 'Save'));
      expect(save().onPressed, isNull);

      await tester.enterText(find.byKey(const ValueKey('fixed-password')), 'abc');
      await tester.pump();
      expect(find.text('Use at least 6 characters'), findsOneWidget);
      expect(save().onPressed, isNull);

      await tester.enterText(find.byKey(const ValueKey('fixed-password')), 'correct-horse');
      await tester.enterText(find.byKey(const ValueKey('fixed-password-confirm')), 'correct');
      await tester.pump();
      expect(find.text('Use at least 6 characters'), findsNothing);
      expect(find.text('The passwords do not match'), findsOneWidget);
      expect(save().onPressed, isNull);

      await tester.enterText(find.byKey(const ValueKey('fixed-password-confirm')), 'correct-horse');
      await tester.pump();
      expect(find.text('The passwords do not match'), findsNothing);
      expect(save().onPressed, isNotNull);

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(env.client.hasFixedPassword, isTrue);
      expect(env.client.debugFixedPassword, 'correct-horse');
      expect(find.text('Fixed password saved'), findsOneWidget);
      expect(find.text('Set'), findsOneWidget);
      expect(find.text('Change password…'), findsOneWidget);
    });

    testWidgets('Enter in the confirmation field saves', (tester) async {
      final env = await TestEnv.create(initial: _configured);
      await _pumpSettings(tester);
      await openDialog(tester);
      await tester.enterText(find.byKey(const ValueKey('fixed-password')), 'secret1');
      await tester.enterText(find.byKey(const ValueKey('fixed-password-confirm')), 'secret1');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(env.client.debugFixedPassword, 'secret1');
    });

    testWidgets('background hosting accepts only its supported password byte lengths', (
      tester,
    ) async {
      final env = await TestEnv.create(initial: _configured);
      env.client.setHostBackend(HostBackend.service);
      await _pumpSettings(tester);
      await openDialog(tester);

      Future<void> enterPassword(String password) async {
        await tester.enterText(find.byKey(const ValueKey('fixed-password')), password);
        await tester.enterText(find.byKey(const ValueKey('fixed-password-confirm')), password);
        await tester.pump();
      }

      FilledButton save() => tester.widget(find.widgetWithText(FilledButton, 'Save'));
      await enterPassword('secret1');
      expect(save().onPressed, isNull);
      expect(find.text('Use 8–4096 UTF-8 bytes for background hosting'), findsOneWidget);
      await enterPassword('密' * 1366);
      expect(save().onPressed, isNull);
      await enterPassword('secret12');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(env.client.debugFixedPassword, 'secret12');

      await tester.tap(find.text('Change password…'));
      await tester.pumpAndSettle();
      await enterPassword('安全密码示例');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(env.client.debugFixedPassword, '安全密码示例');
      expect(find.byKey(const ValueKey('fixed-password')), findsNothing);
    });

    testWidgets('the show button reveals what is typed', (tester) async {
      await TestEnv.create(initial: _configured);
      await _pumpSettings(tester);
      await openDialog(tester);
      TextField field() => tester.widget(find.byKey(const ValueKey('fixed-password')));
      expect(field().obscureText, isTrue);
      await tester.tap(find.byTooltip('Show').first);
      await tester.pump();
      expect(field().obscureText, isFalse);
      expect(find.byTooltip('Hide'), findsWidgets);
    });

    testWidgets('cancel leaves the password untouched', (tester) async {
      final env = await TestEnv.create(initial: _configured);
      await _pumpSettings(tester);
      await openDialog(tester);
      await tester.enterText(find.byKey(const ValueKey('fixed-password')), 'secret1');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(env.client.hasFixedPassword, isFalse);
    });

    testWidgets('removing from the dialog asks inline first', (tester) async {
      final env = await TestEnv.create(initial: _configured);
      await env.client.setFixedPassword('already-set');
      await _pumpSettings(tester);
      expect(find.text('Set'), findsOneWidget);
      await tester.tap(find.text('Change password…'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Remove fixed password'));
      await tester.pumpAndSettle();
      expect(env.client.hasFixedPassword, isTrue);
      expect(find.text('Clear the fixed password?'), findsOneWidget);

      await tester.tap(find.text('Keep it'));
      await tester.pumpAndSettle();
      expect(find.text('Clear the fixed password?'), findsNothing);
      expect(env.client.hasFixedPassword, isTrue);

      await tester.tap(find.text('Remove fixed password'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Clear'));
      await tester.pumpAndSettle();
      expect(env.client.hasFixedPassword, isFalse);
      expect(find.text('Fixed password cleared'), findsOneWidget);
      expect(find.text('Not set'), findsOneWidget);
    });

    testWidgets('the Clear button on the page confirms and clears', (tester) async {
      final env = await TestEnv.create(initial: _configured);
      await env.client.setFixedPassword('already-set');
      await _pumpSettings(tester);

      await tester.tap(find.widgetWithText(TextButton, 'Clear'));
      await tester.pumpAndSettle();
      expect(env.client.hasFixedPassword, isTrue);
      await tester.tap(find.widgetWithText(FilledButton, 'Clear'));
      await tester.pumpAndSettle();
      expect(env.client.hasFixedPassword, isFalse);
      expect(find.text('Not set'), findsOneWidget);
    });
  });

  for (final dark in [false, true]) {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      for (final width in [940.0, 720.0, 480.0]) {
        testWidgets(
          'renders without overflow at ${width.toInt()} wide, ${dark ? 'dark' : 'light'} ${locale.languageCode}',
          (tester) async {
            await TestEnv.create(initial: _configured);
            await _pumpSettings(
              tester,
              size: Size(width, 700),
              brightness: dark ? Brightness.dark : Brightness.light,
              locale: locale,
            );
            expect(tester.takeException(), isNull);
            expect(find.byType(SettingsPage), findsOneWidget);
            // The page scrolls to its end.
            await tester.drag(find.byType(SingleChildScrollView).first, const Offset(0, -6000));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  testWidgets('shows Chinese texts when the locale is zh', (tester) async {
    await TestEnv.create(initial: _configured);
    await _pumpSettings(tester, locale: const Locale('zh'));
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('浅色'), findsOneWidget);
    expect(find.text('接受连接的方式'), findsOneWidget);
    expect(find.text('密码正确就直接连接'), findsOneWidget);
    expect(find.text('固定密码'), findsOneWidget);
  });
  group('diagnostics: the identity of the app itself', () {
    testWidgets('is not there while the app hosts', (tester) async {
      await TestEnv.create(initial: _configured);
      await _pumpSettings(tester);
      expect(find.byKey(const ValueKey('settings-app-identity')), findsNothing);
      expect(find.text('Diagnostics: this app’s own identity'), findsNothing);
    });

    testWidgets('shows the app identity, read only, while a service hosts', (tester) async {
      final env = await TestEnv.create(initial: _configured);
      env.client.setHostBackend(HostBackend.service);
      await _pumpSettings(tester);

      final box = find.byKey(const ValueKey('settings-app-identity'));
      expect(box, findsOneWidget);
      expect(find.text('Diagnostics: this app’s own identity'), findsOneWidget);
      final app = env.client.applicationDevice!;
      expect(find.descendant(of: box, matching: find.text(app.id!)), findsOneWidget);
      expect(find.descendant(of: box, matching: find.text(app.name)), findsOneWidget);
      expect(find.descendant(of: box, matching: find.text(app.fingerprint)), findsOneWidget);
      // Nothing in it can be edited or switched.
      expect(find.descendant(of: box, matching: find.byType(TextField)), findsNothing);
      expect(find.descendant(of: box, matching: find.byType(Switch)), findsNothing);
      // The identity others connect to stays the service's.
      expect(find.text(env.client.localDevice.id!), findsOneWidget);
    });

    testWidgets('appears and goes with the service, without a restart', (tester) async {
      final env = await TestEnv.create(initial: _configured);
      await _pumpSettings(tester);
      expect(find.byKey(const ValueKey('settings-app-identity')), findsNothing);

      env.client.setHostBackend(HostBackend.service);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-app-identity')), findsOneWidget);

      env.client.setHostBackend(HostBackend.app);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-app-identity')), findsNothing);
    });

    testWidgets('reads in Chinese and dark', (tester) async {
      final env = await TestEnv.create(initial: _configured);
      env.client.setHostBackend(HostBackend.service);
      await _pumpSettings(tester, brightness: Brightness.dark, locale: const Locale('zh'));

      expect(tester.takeException(), isNull);
      expect(find.text('诊断：App 自身身份'), findsOneWidget);
    });
  });
}
