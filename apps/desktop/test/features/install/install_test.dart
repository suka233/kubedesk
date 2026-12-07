import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/home/device_card.dart';
import 'package:kubedesk_desktop/features/settings/settings_page.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/util/open_link.dart';

import '../onboarding/_harness.dart';

/// A mock whose installation advances only when the test says so, so that every
/// step of the progress can be looked at, whose calls can be made to fail, and
/// that tells the interface about its install state the way the core does.
class _StagedClient extends MockKubeDeskClient {
  _StagedClient({super.options});

  final _events = StreamController<InstallProgress>.broadcast();
  final _changes = StreamController<WindowsInstallState>.broadcast();
  final calls = <({bool shortcut, bool service})>[];
  var relaunches = 0;
  var uninstalls = 0;
  var cancels = 0;

  /// Completes (or fails) the running installation.
  Completer<void> finish = Completer();

  /// The next install, uninstall or relaunch throws this.
  Object? failWith;

  /// Whether [cancelInstall] is accepted: the install then ends as cancelled.
  bool acceptCancel = true;

  /// An install that fails after it started leaves the state at "installing", as
  /// the core does when setup ran out of time but is still going.
  bool stayBusyOnError = false;

  WindowsInstallState? _forced;

  @override
  WindowsInstallState get installState => _forced ?? super.installState;

  @override
  Stream<WindowsInstallState> get installStateChanges => _changes.stream;

  @override
  Stream<InstallProgress> get installProgress => _events.stream;

  void emit(InstallProgress progress) => _events.add(progress);

  /// Changes the state the interface sees, and says so on the stream.
  void force(WindowsInstallState state) {
    _forced = state;
    _changes.add(state);
  }

  Never _throwPending() {
    final error = failWith!;
    failWith = null;
    throw error;
  }

  @override
  Future<void> install({required bool desktopShortcut, required bool service}) async {
    calls.add((shortcut: desktopShortcut, service: service));
    if (failWith != null) _throwPending();
    finish = Completer();
    force(WindowsInstallState.installing);
    _events.add(InstallProgress.elevating);
    try {
      await finish.future;
    } on Object {
      if (!stayBusyOnError) force(WindowsInstallState.portable);
      rethrow;
    }
    force(WindowsInstallState.installed);
  }

  @override
  Future<bool> cancelInstall() async {
    cancels++;
    if (!acceptCancel || finish.isCompleted) return false;
    finish.completeError(const KdError(KdErrorCode.cancelled));
    return true;
  }

  @override
  Future<void> uninstall() async {
    uninstalls++;
    if (failWith != null) _throwPending();
    force(WindowsInstallState.portable);
  }

  @override
  Future<void> relaunchInstalled() async {
    relaunches++;
    if (failWith != null) _throwPending();
  }
}

Future<_StagedClient> _env(
  WidgetTester tester, {
  DevicePlatform platform = DevicePlatform.windows,
  bool installed = false,
  bool launcher = true,
  MockInstallOutcome outcome = MockInstallOutcome.success,
}) async {
  final client = _StagedClient(
    options: MockOptions.test(
      platform: platform,
      windowsInstalled: installed,
      windowsInstallAvailable: launcher,
      windowsInstallOutcome: outcome,
      initialSettings: const AppSettings(serverAddress: 'https://example.com'),
    ),
  );
  KubeDeskClient.instance = client;
  await tester.runAsync(() => client.start(dataDir: 'test'));
  final settings = SettingsController(client);
  SettingsController.instance = settings;
  await tester.runAsync(settings.load);
  addTearDown(() => unawaited(client.dispose()));
  return client;
}

/// The shipped mock client, whose install runs by itself.
Future<MockKubeDeskClient> _plainEnv(
  WidgetTester tester, {
  MockInstallOutcome outcome = MockInstallOutcome.success,
  bool installed = false,
  String reason = InstallFailureReason.filesInUse,
}) async {
  final client = MockKubeDeskClient(
    options: MockOptions.test(
      platform: DevicePlatform.windows,
      windowsInstalled: installed,
      windowsInstallOutcome: outcome,
      windowsInstallFailureReason: reason,
      initialSettings: const AppSettings(serverAddress: 'https://example.com'),
    ),
  );
  KubeDeskClient.instance = client;
  await tester.runAsync(() => client.start(dataDir: 'test'));
  final settings = SettingsController(client);
  SettingsController.instance = settings;
  await tester.runAsync(settings.load);
  addTearDown(() => unawaited(client.dispose()));
  return client;
}

Future<void> _settle(WidgetTester tester) async {
  // Not pumpAndSettle: a running step shows a spinner that never settles.
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

Future<void> _pumpCard(
  WidgetTester tester, {
  Size size = const Size(560, 1100),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  setTestSize(tester, size);
  await tester.pumpWidget(const SizedBox());
  await tester.pumpWidget(
    harness(
      const SingleChildScrollView(child: DeviceCard()),
      brightness: brightness,
      locale: locale,
    ),
  );
  await _settle(tester);
}

Future<void> _pumpSettings(
  WidgetTester tester, {
  Size size = const Size(940, 7000),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  setTestSize(tester, size);
  await tester.pumpWidget(const SizedBox());
  await tester.pumpWidget(
    harness(
      SettingsPage(onBack: () {}),
      brightness: brightness,
      locale: locale,
    ),
  );
  await _settle(tester);
}

Finder _key(String name) => find.byKey(ValueKey(name));
Finder _step(String name) => _key('install-step-$name');

Finder _spinnerIn(Finder step) =>
    find.descendant(of: step, matching: find.byType(CircularProgressIndicator));
Finder _checkIn(Finder step) => find.descendant(
  of: step,
  matching: find.byWidgetPredicate((w) => w is Icon && w.icon == Icons.check_circle_rounded),
);

Future<void> _openInstallFromHome(WidgetTester tester) async {
  await tester.tap(_key('home-install'));
  await _settle(tester);
}

void main() {
  group('entries', () {
    testWidgets('portable Windows: the home card says what that costs and offers to install', (
      tester,
    ) async {
      await _env(tester);
      await _pumpCard(tester);
      expect(_key('home-portable-note'), findsOneWidget);
      expect(
        find.text(
          'Running without installing: it can’t be reached after you sign out or restart, '
          'and it can’t operate UAC prompts or the sign-in screen.',
        ),
        findsOneWidget,
      );
      expect(find.text('Install on this computer'), findsOneWidget);
      // A note and a link, not a banner.
      expect(find.byType(MaterialBanner), findsNothing);

      await _openInstallFromHome(tester);
      expect(_key('install-dialog'), findsOneWidget);
    });

    testWidgets('portable Windows: settings and the wizard turn "after installing" into Install', (
      tester,
    ) async {
      await _env(tester);
      await _pumpSettings(tester);
      expect(_key('settings-background-install'), findsOneWidget);
      expect(find.text('Install…'), findsOneWidget);
      expect(_key('settings-background-state'), findsNothing);
      expect(_key('settings-uninstall'), findsNothing);

      await tester.tap(_key('settings-background-install'));
      await _settle(tester);
      expect(_key('install-dialog'), findsOneWidget);
    });

    testWidgets('installed Windows: no install entries, the uninstall tile is there', (
      tester,
    ) async {
      final client = await _env(tester, installed: true);
      client.setHostBackend(HostBackend.service);
      await _pumpCard(tester);
      expect(_key('home-portable-note'), findsNothing);
      expect(_key('home-install'), findsNothing);

      await _pumpSettings(tester);
      expect(_key('settings-background-install'), findsNothing);
      expect(find.text('Running'), findsOneWidget);
      expect(_key('settings-uninstall'), findsOneWidget);
      expect(find.text('Uninstall KubeDesk'), findsOneWidget);
      expect(
        find.text(
          'Removes the program and its background service from this computer. '
          'Your device identity and settings are kept.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('not Windows: nothing about installing anywhere', (tester) async {
      await _env(tester, platform: DevicePlatform.macos);
      await _pumpCard(tester);
      expect(_key('home-portable-note'), findsNothing);
      expect(find.text('Install on this computer'), findsNothing);

      await _pumpSettings(tester);
      expect(_key('settings-background-install'), findsNothing);
      expect(_key('settings-uninstall'), findsNothing);
      expect(find.text('Install…'), findsNothing);
    });

    testWidgets('a copy that cannot install itself shows no install entry, from the start', (
      tester,
    ) async {
      final client = await _env(tester, launcher: false);
      await _pumpCard(tester);
      expect(_key('home-portable-note'), findsNothing);
      expect(find.text('Install on this computer'), findsNothing);

      await _pumpSettings(tester);
      expect(_key('settings-background-install'), findsNothing);
      // The settings fall back to the plain "after installing" state.
      expect(_key('settings-background-state'), findsOneWidget);
      expect(_key('settings-uninstall'), findsNothing);
      // Nothing was asked of the installer to find out.
      expect(client.calls, isEmpty);
    });

    testWidgets('an installed copy without a launcher can still be uninstalled', (tester) async {
      final client = await _env(tester, installed: true, launcher: false);
      client.setHostBackend(HostBackend.service);
      await _pumpSettings(tester);
      expect(_key('settings-background-install'), findsNothing);
      expect(_key('settings-uninstall'), findsOneWidget);
      await tester.tap(_key('settings-uninstall'));
      await _settle(tester);
      expect(_key('uninstall-dialog'), findsOneWidget);
      await tester.tap(_key('uninstall-confirm'));
      await _settle(tester);
      expect(client.uninstalls, 1);
    });

    testWidgets('the entries follow the install state as the stream reports it', (tester) async {
      final client = await _env(tester);
      await _pumpCard(tester);
      expect(_key('home-portable-note'), findsOneWidget);
      // Someone else installed it: no dialog was involved.
      client.force(WindowsInstallState.installed);
      await _settle(tester);
      expect(_key('home-portable-note'), findsNothing);
      client.force(WindowsInstallState.portable);
      await _settle(tester);
      expect(_key('home-portable-note'), findsOneWidget);
    });

    testWidgets('while setup is busy the entry cannot start a second one', (tester) async {
      final client = await _env(tester);
      await _pumpSettings(tester);
      client.force(WindowsInstallState.installing);
      await _settle(tester);
      expect(tester.widget<OutlinedButton>(_key('settings-background-install')).onPressed, isNull);
    });
  });

  group('install dialog', () {
    testWidgets('says what installing brings and has the two options with their defaults', (
      tester,
    ) async {
      await _env(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);

      expect(find.text('Install KubeDesk'), findsOneWidget);
      expect(find.text('KubeDesk runs automatically at startup'), findsOneWidget);
      expect(find.text('The lock screen and sign-in screen can be controlled'), findsOneWidget);
      expect(find.text('UAC administrator prompts can be operated'), findsOneWidget);
      expect(find.text('A Start menu shortcut'), findsOneWidget);

      // Desktop shortcut off, unattended service on.
      expect(
        tester
            .widget<Checkbox>(
              find.descendant(
                of: _key('install-option-service'),
                matching: find.byType(Checkbox),
              ),
            )
            .value,
        isTrue,
      );
      expect(
        tester
            .widget<Checkbox>(
              find.descendant(
                of: _key('install-option-shortcut'),
                matching: find.byType(Checkbox),
              ),
            )
            .value,
        isFalse,
      );

      // The three things worth knowing, in one sentence each.
      expect(find.text('Windows will ask for administrator confirmation once.'), findsOneWidget);
      expect(
        find.text(
          'The device ID stays the same. If this computer had the service installed before, '
          'that ID is kept.',
        ),
        findsOneWidget,
      );
      expect(
        find.text('Installing adds the firewall rule, so Windows stops asking about the firewall.'),
        findsOneWidget,
      );
    });

    testWidgets('ends with the privacy line, whose link opens the privacy notice', (tester) async {
      final opened = <Uri>[];
      final old = linkOpener;
      linkOpener = (url) async {
        opened.add(url);
        return true;
      };
      addTearDown(() => linkOpener = old);
      await _env(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);

      final note = _key('install-note-privacy');
      expect(note, findsOneWidget);
      expect(
        find.descendant(
          of: note,
          matching: find.textContaining(
            'keeps using the server you chose now. Automatic update checks can be turned off in '
            'Settings.',
            findRichText: true,
          ),
        ),
        findsOneWidget,
      );
      await tester.tap(find.descendant(of: note, matching: _key('privacy-link')));
      await tester.pump();
      expect(opened, [Uri.parse('https://desk.usekube.com/en/privacy/')]);
      // The dialog stays where it was.
      expect(_key('install-dialog'), findsOneWidget);
    });

    testWidgets('without the service, the benefits that need it are marked', (tester) async {
      await _env(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      expect(find.textContaining('needs the service'), findsNothing);
      await tester.tap(_key('install-option-service'));
      await _settle(tester);
      expect(find.textContaining('needs the service'), findsNWidgets(3));
    });

    testWidgets('Install passes the two options to the client', (tester) async {
      final client = await _env(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-option-shortcut'));
      await tester.tap(_key('install-option-service'));
      await _settle(tester);
      await tester.tap(_key('install-start'));
      await _settle(tester);
      expect(client.calls, [(shortcut: true, service: false)]);
    });

    testWidgets('progress goes through the approval, the copy, the service and the end', (
      tester,
    ) async {
      final client = await _env(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-start'));
      await _settle(tester);

      // Waiting for the Windows prompt: the first step runs, the others wait.
      expect(client.calls.single.service, isTrue);
      expect(_spinnerIn(_step('elevating')), findsOneWidget);
      expect(find.text('Waiting for administrator approval'), findsOneWidget);
      expect(find.textContaining('behind other windows'), findsOneWidget);
      expect(_spinnerIn(_step('copying')), findsNothing);
      expect(_key('install-start'), findsNothing);

      client.emit(InstallProgress.copying);
      await _settle(tester);
      expect(_checkIn(_step('elevating')), findsOneWidget);
      expect(_spinnerIn(_step('copying')), findsOneWidget);
      expect(find.textContaining('behind other windows'), findsNothing);

      client.emit(InstallProgress.service);
      await _settle(tester);
      expect(_checkIn(_step('copying')), findsOneWidget);
      expect(_spinnerIn(_step('service')), findsOneWidget);
      expect(find.text('Installing the service'), findsOneWidget);

      client.finish.complete();
      await _settle(tester);
      for (final name in ['elevating', 'copying', 'service', 'done']) {
        expect(_checkIn(_step(name)), findsOneWidget, reason: name);
      }
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(_key('install-done'), findsOneWidget);
      expect(find.text('Installed'), findsOneWidget);
    });

    testWidgets('without the service there is no service step', (tester) async {
      final client = await _env(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-option-service'));
      await tester.tap(_key('install-start'));
      await _settle(tester);

      expect(_step('service'), findsNothing);
      expect(find.text('Installing the service'), findsNothing);
      expect(_step('elevating'), findsOneWidget);
      expect(_step('copying'), findsOneWidget);
      expect(_step('done'), findsOneWidget);

      client.emit(InstallProgress.copying);
      await _settle(tester);
      client.finish.complete();
      await _settle(tester);
      for (final name in ['elevating', 'copying', 'done']) {
        expect(_checkIn(_step(name)), findsOneWidget, reason: name);
      }
    });

    testWidgets('it cannot be closed while it works', (tester) async {
      final client = await _env(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-start'));
      await _settle(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(_key('install-dialog'), findsOneWidget);
      await tester.tapAt(const Offset(4, 4));
      await _settle(tester);
      expect(_key('install-dialog'), findsOneWidget);

      client.finish.complete();
      await _settle(tester);
      // Once it is done it can.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(_key('install-dialog'), findsNothing);
    });

    testWidgets('done: "Reopen" starts the installed copy', (tester) async {
      final client = await _env(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-start'));
      await _settle(tester);
      client.finish.complete();
      await _settle(tester);

      expect(find.text('Reopen installed app'), findsOneWidget);
      expect(client.relaunches, 0);
      await tester.tap(_key('install-relaunch'));
      await _settle(tester);
      expect(client.relaunches, 1);
      expect(_key('install-dialog'), findsNothing);
    });

    testWidgets('done: "Later" closes it, and the entries now show the installed state', (
      tester,
    ) async {
      final client = await _env(tester);
      await _pumpCard(tester);
      expect(_key('home-portable-note'), findsOneWidget);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-start'));
      await _settle(tester);
      client.finish.complete();
      await _settle(tester);

      await tester.tap(_key('install-later'));
      await _settle(tester);
      expect(client.relaunches, 0);
      expect(_key('install-dialog'), findsNothing);
      expect(_key('home-portable-note'), findsNothing);
    });

    testWidgets('done: a reopen that fails says why and can be tried again', (tester) async {
      final client = await _env(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-start'));
      await _settle(tester);
      client.finish.complete();
      await _settle(tester);

      client.failWith = const KdError('busy', 'End active sessions before changing setup');
      await tester.tap(_key('install-relaunch'));
      await _settle(tester);
      expect(find.text('A remote session is still running'), findsOneWidget);
      expect(_key('install-relaunch'), findsOneWidget);

      await tester.tap(_key('install-relaunch'));
      await _settle(tester);
      expect(client.relaunches, 2);
      expect(_key('install-dialog'), findsNothing);
    });
  });

  group('install outcomes', () {
    testWidgets('a dismissed Windows prompt goes quietly back to the options', (tester) async {
      final client = await _env(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      client.failWith = const KdError(KdErrorCode.cancelled);
      await tester.tap(_key('install-start'));
      await _settle(tester);

      // No error, no message: the dialog is as it was, and the choices are kept.
      expect(_key('install-error'), findsNothing);
      expect(find.textContaining('didn’t finish'), findsNothing);
      expect(_key('install-start'), findsOneWidget);
      expect(find.text('Install'), findsWidgets);
      expect(find.text('Retry'), findsNothing);
      expect(_key('home-portable-note'), findsOneWidget);

      // Trying again works.
      await tester.tap(_key('install-start'));
      await _settle(tester);
      expect(_spinnerIn(_step('elevating')), findsOneWidget);
    });

    testWidgets('a failure says which step failed and allows a retry with the same choices', (
      tester,
    ) async {
      final client = await _env(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-option-shortcut'));
      client.failWith = const KdError.withReason(
        'install_failed',
        InstallFailureReason.filesInUse,
        'Unable to copy program files',
      );
      await tester.tap(_key('install-start'));
      await _settle(tester);

      expect(_key('install-error'), findsOneWidget);
      expect(find.text('The installation didn’t finish'), findsOneWidget);
      expect(find.textContaining('Some files couldn’t be written or removed'), findsOneWidget);
      // The installer's own words wait under "Details".
      expect(find.text('Unable to copy program files'), findsNothing);
      expect(find.text('Retry'), findsOneWidget);
      expect(_key('home-portable-note'), findsOneWidget);

      await tester.tap(_key('install-start'));
      await _settle(tester);
      // The retry sent the choices again; the error is gone while it runs.
      expect(client.calls, [(shortcut: true, service: true), (shortcut: true, service: true)]);
      expect(_key('install-error'), findsNothing);
      client.finish.complete();
      await _settle(tester);
      expect(_key('install-done'), findsOneWidget);
    });

    testWidgets('a failure without a reason still reads well, and has no details', (tester) async {
      final client = await _env(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      client.failWith = const KdError('install_failed');
      await tester.tap(_key('install-start'));
      await _settle(tester);
      expect(find.text('The setup program stopped for a reason it didn’t name.'), findsOneWidget);
      expect(_key('install-details-toggle'), findsNothing);
      expect(find.text('Retry'), findsOneWidget);
    });

    testWidgets('running sessions: asks to end them first, and can try again', (tester) async {
      final client = await _env(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      client.failWith = const KdError('busy', 'End active sessions before changing setup');
      await tester.tap(_key('install-start'));
      await _settle(tester);
      expect(find.text('A remote session is still running'), findsOneWidget);
      expect(find.text('End the active sessions first, then try again.'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    });

    testWidgets('the shipped mock installs: all steps in one go, ending installed', (
      tester,
    ) async {
      final client = await _plainEnv(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-start'));
      await _settle(tester);
      expect(_key('install-done'), findsOneWidget);
      expect(client.installState, WindowsInstallState.installed);
    });

    testWidgets('the shipped mock fails like the core does: a reason, nothing installed', (
      tester,
    ) async {
      final client = await _plainEnv(tester, outcome: MockInstallOutcome.failure);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-start'));
      await _settle(tester);
      expect(find.textContaining('Some files couldn’t be written or removed'), findsOneWidget);
      await tester.tap(_key('install-details-toggle'));
      await _settle(tester);
      expect(find.text('Unable to copy program files'), findsOneWidget);
      expect(client.installState, WindowsInstallState.portable);
      expect(_key('home-portable-note'), findsOneWidget);
    });

    testWidgets('the shipped mock dismisses the prompt like the core does: no message', (
      tester,
    ) async {
      final client = await _plainEnv(tester, outcome: MockInstallOutcome.cancelled);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-start'));
      await _settle(tester);
      expect(_key('install-error'), findsNothing);
      expect(_key('install-start'), findsOneWidget);
      expect(client.installState, WindowsInstallState.portable);
    });
  });

  group('cancelling', () {
    testWidgets('while Windows waits there is a Cancel; accepted, the options come back quietly', (
      tester,
    ) async {
      final client = await _env(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      expect(_key('install-cancel'), findsNothing);
      await tester.tap(_key('install-start'));
      await _settle(tester);

      expect(_key('install-cancel'), findsOneWidget);
      expect(find.text('Cancel install'), findsOneWidget);
      await tester.tap(_key('install-cancel'));
      await _settle(tester);

      expect(client.cancels, 1);
      // Withdrawn on purpose: no error, the dialog is as it was before.
      expect(_key('install-error'), findsNothing);
      expect(_key('install-start'), findsOneWidget);
      expect(_key('install-cancel'), findsNothing);
      expect(find.text('Retry'), findsNothing);

      // And it can be started again.
      await tester.tap(_key('install-start'));
      await _settle(tester);
      expect(client.calls.length, 2);
      expect(_key('install-cancel'), findsOneWidget);
    });

    testWidgets('a refused cancel says it is too late and the install goes on', (tester) async {
      final client = await _env(tester);
      client.acceptCancel = false;
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-start'));
      await _settle(tester);

      await tester.tap(_key('install-cancel'));
      await _settle(tester);
      expect(client.cancels, 1);
      expect(_key('install-cancel-late'), findsOneWidget);
      expect(
        find.text('Setup has already started, so it can no longer be cancelled.'),
        findsOneWidget,
      );
      // No second try is offered, and the dialog still cannot be closed.
      expect(_key('install-cancel'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(_key('install-dialog'), findsOneWidget);

      client.finish.complete();
      await _settle(tester);
      expect(_key('install-done'), findsOneWidget);
    });

    testWidgets('after the approval there is nothing left to cancel', (tester) async {
      final client = await _env(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-start'));
      await _settle(tester);
      expect(_key('install-cancel'), findsOneWidget);
      client.emit(InstallProgress.copying);
      await _settle(tester);
      expect(_key('install-cancel'), findsNothing);
      expect(client.cancels, 0);
      client.finish.complete();
      await _settle(tester);
    });

    testWidgets('the shipped mock cancels while it waits for the prompt', (tester) async {
      // Slow steps, so that the prompt is still being waited for when Cancel is pressed.
      final client = MockKubeDeskClient(
        options: const MockOptions(
          stepDelay: Duration(milliseconds: 500),
          animate: false,
          platform: DevicePlatform.windows,
          initialSettings: AppSettings(serverAddress: 'https://example.com'),
        ),
      );
      KubeDeskClient.instance = client;
      await tester.runAsync(() => client.start(dataDir: 'test'));
      final settings = SettingsController(client);
      SettingsController.instance = settings;
      await tester.runAsync(settings.load);
      addTearDown(() => unawaited(client.dispose()));

      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-start'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(_key('install-cancel'), findsOneWidget);
      await tester.tap(_key('install-cancel'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(_key('install-error'), findsNothing);
      expect(_key('install-start'), findsOneWidget);
      expect(client.installState, WindowsInstallState.portable);
      // The mock's own timer for the step it was waiting in runs out.
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('timeouts', () {
    testWidgets('the approval prompt timed out: nothing was changed, retry is open', (
      tester,
    ) async {
      final client = await _env(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-start'));
      await _settle(tester);
      client.finish.completeError(
        const KdError(KdErrorCode.timeout, 'Windows elevation timed out'),
      );
      await _settle(tester);

      expect(_key('install-error'), findsOneWidget);
      expect(find.text('The approval prompt timed out'), findsOneWidget);
      expect(find.textContaining('nothing was changed'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(_key('install-start'), findsOneWidget);
      expect(_key('install-stalled'), findsNothing);
      // The installer's own message is there for whoever asks.
      await tester.tap(_key('install-details-toggle'));
      await _settle(tester);
      expect(find.text('Windows elevation timed out'), findsOneWidget);

      await tester.tap(_key('install-start'));
      await _settle(tester);
      expect(client.calls.length, 2);
    });

    testWidgets('setup ran out of time but goes on: the window follows it until it ends well', (
      tester,
    ) async {
      final client = await _env(tester);
      client.stayBusyOnError = true;
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-start'));
      await _settle(tester);
      client.emit(InstallProgress.copying);
      await _settle(tester);
      client.finish.completeError(
        const KdError(KdErrorCode.timeout, 'Windows setup is still running'),
      );
      await _settle(tester);

      expect(find.text('This is taking longer than expected'), findsOneWidget);
      expect(find.textContaining('may still be working in the background'), findsOneWidget);
      expect(_key('install-stalled'), findsOneWidget);
      // No retry while it is busy, only a way out, and the window can be closed.
      expect(_key('install-start'), findsNothing);
      expect(_key('install-close'), findsOneWidget);
      expect(_spinnerIn(_step('copying')), findsOneWidget);

      client.force(WindowsInstallState.installed);
      await _settle(tester);
      expect(_key('install-done'), findsOneWidget);
      expect(_key('install-error'), findsNothing);
      expect(_key('install-relaunch'), findsOneWidget);
    });

    testWidgets('setup that ran out of time and then stopped without installing opens retry', (
      tester,
    ) async {
      final client = await _env(tester);
      client.stayBusyOnError = true;
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-start'));
      await _settle(tester);
      client.emit(InstallProgress.copying);
      await _settle(tester);
      client.finish.completeError(const KdError(KdErrorCode.timeout));
      await _settle(tester);
      expect(_key('install-stalled'), findsOneWidget);

      client.force(WindowsInstallState.portable);
      await _settle(tester);
      expect(_key('install-stalled'), findsNothing);
      expect(find.text('This is taking longer than expected'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(_key('install-start'), findsOneWidget);
    });

    testWidgets('the stalled window can be closed and the state is still followed outside', (
      tester,
    ) async {
      final client = await _env(tester);
      client.stayBusyOnError = true;
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-start'));
      await _settle(tester);
      client.emit(InstallProgress.copying);
      await _settle(tester);
      client.finish.completeError(const KdError(KdErrorCode.timeout));
      await _settle(tester);
      await tester.tap(_key('install-close'));
      await _settle(tester);
      expect(_key('install-dialog'), findsNothing);
      client.force(WindowsInstallState.installed);
      await _settle(tester);
      expect(_key('home-portable-note'), findsNothing);
    });

    testWidgets('the shipped mock times out at either stage', (tester) async {
      await _plainEnv(tester, outcome: MockInstallOutcome.elevationTimeout);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-start'));
      await _settle(tester);
      expect(find.text('The approval prompt timed out'), findsOneWidget);

      await _plainEnv(tester, outcome: MockInstallOutcome.setupTimeout);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      await tester.tap(_key('install-start'));
      await _settle(tester);
      // The mock is back at "portable" when it gives up, so retry is open.
      expect(find.text('This is taking longer than expected'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    });

    testWidgets('an uninstall that timed out is explained and can be tried again', (tester) async {
      final client = await _env(tester, installed: true);
      client.setHostBackend(HostBackend.service);
      await _pumpSettings(tester);
      await tester.tap(_key('settings-uninstall'));
      await _settle(tester);
      client.failWith = const KdError(KdErrorCode.timeout, 'Windows elevation timed out');
      await tester.tap(_key('uninstall-confirm'));
      await _settle(tester);
      expect(_key('uninstall-error'), findsOneWidget);
      expect(find.text('The approval prompt timed out'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    });
  });

  group('why it failed', () {
    final english = <String, String>{
      InstallFailureReason.unsupportedWindows: 'This version of Windows isn’t supported.',
      InstallFailureReason.invalidDirectory: 'The folder to install into can’t be used.',
      InstallFailureReason.runtimeMissing: 'A runtime component this app needs is missing',
      InstallFailureReason.registry: 'Windows didn’t accept the registration of the app.',
      InstallFailureReason.filesInUse: 'Some files couldn’t be written or removed',
      InstallFailureReason.serviceStop: 'The background service couldn’t be stopped.',
      InstallFailureReason.serviceInstall: 'The background service couldn’t be installed.',
      InstallFailureReason.serviceStart: 'The background service was installed but didn’t start.',
      InstallFailureReason.serviceRemove: 'The background service couldn’t be removed.',
      InstallFailureReason.firewall: 'The firewall rule couldn’t be set up.',
      InstallFailureReason.shortcuts: 'The shortcuts couldn’t be set up.',
      InstallFailureReason.busy: 'Another setup step is still running.',
      InstallFailureReason.appExit: 'The installed KubeDesk didn’t close in time.',
      InstallFailureReason.unknown: 'The setup program stopped for a reason it didn’t name.',
    };
    final chinese = <String, String>{
      InstallFailureReason.unsupportedWindows: '这个版本的 Windows 不受支持。',
      InstallFailureReason.invalidDirectory: '安装目录不可用。',
      InstallFailureReason.runtimeMissing: '这台电脑缺少应用需要的运行库。',
      InstallFailureReason.registry: 'Windows 没有接受应用的注册信息。',
      InstallFailureReason.filesInUse: '有些文件正在被占用',
      InstallFailureReason.serviceStop: '后台服务没能停止。',
      InstallFailureReason.serviceInstall: '后台服务没能安装。',
      InstallFailureReason.serviceStart: '后台服务已安装，但没能启动。',
      InstallFailureReason.serviceRemove: '后台服务没能移除。',
      InstallFailureReason.firewall: '防火墙规则没能设置好。',
      InstallFailureReason.shortcuts: '快捷方式没能处理好。',
      InstallFailureReason.busy: '安装程序还在忙别的步骤',
      InstallFailureReason.appExit: '已安装的 KubeDesk 没有及时退出。',
      InstallFailureReason.unknown: '安装程序因为未说明的原因停止了。',
    };

    test('every code the installer can give has a text in both languages', () {
      expect(english.keys.toSet(), InstallFailureReason.values);
      expect(chinese.keys.toSet(), InstallFailureReason.values);
    });

    for (final code in InstallFailureReason.values) {
      testWidgets('$code is explained in English, with the installer’s words under Details', (
        tester,
      ) async {
        final client = await _env(tester);
        await _pumpCard(tester);
        await _openInstallFromHome(tester);
        client.failWith = KdError.withReason('install_failed', code, 'diagnostic for $code');
        await tester.tap(_key('install-start'));
        await _settle(tester);
        expect(find.textContaining(english[code]!), findsOneWidget, reason: code);
        expect(find.text('diagnostic for $code'), findsNothing);
        expect(_key('install-details'), findsNothing);

        await tester.tap(_key('install-details-toggle'));
        await _settle(tester);
        expect(find.text('diagnostic for $code'), findsOneWidget);
        expect(find.text('Hide details'), findsOneWidget);
        await tester.tap(_key('install-details-toggle'));
        await _settle(tester);
        expect(find.text('diagnostic for $code'), findsNothing);
      });

      testWidgets('$code is explained in Chinese', (tester) async {
        final client = await _env(tester);
        await _pumpCard(tester, locale: const Locale('zh'));
        await _openInstallFromHome(tester);
        client.failWith = KdError.withReason('install_failed', code, 'diagnostic for $code');
        await tester.tap(_key('install-start'));
        await _settle(tester);
        expect(find.textContaining(chinese[code]!), findsOneWidget, reason: code);
        expect(find.text('详细信息'), findsOneWidget);
        // The original stays English and is not translated.
        await tester.tap(_key('install-details-toggle'));
        await _settle(tester);
        expect(find.text('diagnostic for $code'), findsOneWidget);
      });
    }

    testWidgets('a code this version does not know reads as an unknown reason', (tester) async {
      final client = await _env(tester);
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      client.failWith = const KdError.withReason(
        'install_failed',
        'something_new',
        'Unable to frobnicate',
      );
      await tester.tap(_key('install-start'));
      await _settle(tester);
      expect(find.text('The setup program stopped for a reason it didn’t name.'), findsOneWidget);
      await tester.tap(_key('install-details-toggle'));
      await _settle(tester);
      expect(find.text('Unable to frobnicate'), findsOneWidget);
    });

    testWidgets('the details can be copied', (tester) async {
      final client = await _env(tester);
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
        call,
      ) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map<Object?, Object?>)['text']! as String);
        }
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await _pumpCard(tester);
      await _openInstallFromHome(tester);
      client.failWith = const KdError.withReason(
        'install_failed',
        InstallFailureReason.registry,
        'RegCreateKeyEx failed (5)',
      );
      await tester.tap(_key('install-start'));
      await _settle(tester);
      await tester.tap(_key('install-details-toggle'));
      await _settle(tester);
      await tester.tap(find.byTooltip('Copy'));
      await tester.pump();
      expect(copied, ['RegCreateKeyEx failed (5)']);
      await tester.pump(const Duration(seconds: 2));
    });
  });

  group('settings lock', () {
    testWidgets('a locked app asks for the PIN before the install dialog', (tester) async {
      final client = await _env(tester);
      await client.setSettingsPin('1234');
      await _pumpCard(tester);
      await tester.tap(_key('home-install'));
      await _settle(tester);
      expect(find.text('Enter your PIN to unlock settings'), findsOneWidget);
      expect(_key('install-dialog'), findsNothing);

      await tester.tap(find.text('Cancel'));
      await _settle(tester);
      expect(_key('install-dialog'), findsNothing);
      expect(client.calls, isEmpty);
    });
  });

  group('uninstall', () {
    Future<_StagedClient> installedEnv(WidgetTester tester) async {
      final client = await _env(tester, installed: true);
      client.setHostBackend(HostBackend.service);
      await _pumpSettings(tester);
      return client;
    }

    testWidgets('asks first, and Cancel changes nothing', (tester) async {
      final client = await installedEnv(tester);
      await tester.tap(_key('settings-uninstall'));
      await _settle(tester);

      expect(find.text('Uninstall KubeDesk?'), findsOneWidget);
      expect(
        find.text(
          'The program, its Start menu and desktop shortcuts and the background service '
          'will be removed from this computer.',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'Your device identity and settings are kept. If you install again later, '
          'this computer keeps the same ID.',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'KubeDesk quits while it uninstalls, and Windows asks for administrator '
          'confirmation once.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await _settle(tester);
      expect(client.uninstalls, 0);
      expect(_key('uninstall-dialog'), findsNothing);
      expect(_key('settings-uninstall'), findsOneWidget);
    });

    testWidgets('confirming calls uninstall and the page goes back to portable', (tester) async {
      final client = await installedEnv(tester);
      await tester.tap(_key('settings-uninstall'));
      await _settle(tester);
      await tester.tap(_key('uninstall-confirm'));
      await _settle(tester);

      expect(client.uninstalls, 1);
      expect(find.text('Uninstalled'), findsOneWidget);
      expect(
        find.text('KubeDesk was removed. Your device identity and settings were kept.'),
        findsOneWidget,
      );
      await tester.tap(_key('uninstall-done'));
      await _settle(tester);
      expect(_key('uninstall-dialog'), findsNothing);
      expect(_key('settings-uninstall'), findsNothing);
    });

    testWidgets('a failure says which step failed, shows the details and Retry', (tester) async {
      final client = await installedEnv(tester);
      await tester.tap(_key('settings-uninstall'));
      await _settle(tester);
      client.failWith = const KdError.withReason(
        'uninstall_failed',
        InstallFailureReason.serviceRemove,
        'Unable to remove program files',
      );
      await tester.tap(_key('uninstall-confirm'));
      await _settle(tester);

      expect(_key('uninstall-error'), findsOneWidget);
      expect(find.text('The uninstall didn’t finish'), findsOneWidget);
      expect(find.text('The background service couldn’t be removed.'), findsOneWidget);
      await tester.tap(_key('install-details-toggle'));
      await _settle(tester);
      expect(find.text('Unable to remove program files'), findsOneWidget);
      expect(_key('settings-uninstall'), findsOneWidget);

      await tester.tap(_key('uninstall-confirm'));
      await _settle(tester);
      expect(client.uninstalls, 2);
      expect(find.text('Uninstalled'), findsOneWidget);
    });

    testWidgets('the shipped mock removes the install; its failure shows the reason', (
      tester,
    ) async {
      final client = await _plainEnv(tester, installed: true);
      await _pumpSettings(tester);
      await tester.tap(_key('settings-uninstall'));
      await _settle(tester);
      await tester.tap(_key('uninstall-confirm'));
      await _settle(tester);
      expect(client.installState, WindowsInstallState.portable);
      expect(find.text('Uninstalled'), findsOneWidget);

      final failing = await _plainEnv(
        tester,
        installed: true,
        outcome: MockInstallOutcome.failure,
      );
      await _pumpSettings(tester);
      await tester.tap(_key('settings-uninstall'));
      await _settle(tester);
      await tester.tap(_key('uninstall-confirm'));
      await _settle(tester);
      expect(find.textContaining('Some files couldn’t be written or removed'), findsOneWidget);
      expect(failing.installState, WindowsInstallState.installed);
    });

    testWidgets('a dismissed Windows prompt returns quietly to the question', (tester) async {
      final client = await installedEnv(tester);
      await tester.tap(_key('settings-uninstall'));
      await _settle(tester);
      client.failWith = const KdError(KdErrorCode.cancelled);
      await tester.tap(_key('uninstall-confirm'));
      await _settle(tester);

      expect(_key('uninstall-error'), findsNothing);
      expect(find.text('Uninstall KubeDesk?'), findsOneWidget);
      expect(_key('uninstall-confirm'), findsOneWidget);
    });

    testWidgets('running sessions are explained', (tester) async {
      final client = await installedEnv(tester);
      await tester.tap(_key('settings-uninstall'));
      await _settle(tester);
      client.failWith = const KdError('busy', 'End active sessions before changing setup');
      await tester.tap(_key('uninstall-confirm'));
      await _settle(tester);
      expect(find.text('A remote session is still running'), findsOneWidget);
    });
  });

  group('layout', () {
    // The test font is one em wide for every letter, so English, which is
    // narrower in a real font, gets a little more room than Chinese here.
    for (final (name, brightness, locale, width) in [
      ('light en', Brightness.light, const Locale('en'), 580.0),
      ('dark zh', Brightness.dark, const Locale('zh'), 480.0),
    ]) {
      testWidgets('the dialogs fit a narrow window: $name', (tester) async {
        final client = await _env(tester);

        // Install: options, progress, done.
        await _pumpCard(
          tester,
          size: Size(width, 640),
          brightness: brightness,
          locale: locale,
        );
        await _openInstallFromHome(tester);
        expect(tester.takeException(), isNull, reason: 'options');
        await tester.tap(_key('install-start'));
        await _settle(tester);
        client.emit(InstallProgress.copying);
        await _settle(tester);
        expect(tester.takeException(), isNull, reason: 'progress');
        client.finish.complete();
        await _settle(tester);
        expect(tester.takeException(), isNull, reason: 'done');
        await tester.tap(_key('install-later'));
        await _settle(tester);

        // Uninstall.
        await _pumpSettings(
          tester,
          size: Size(width, 7000),
          brightness: brightness,
          locale: locale,
        );
        await tester.tap(_key('settings-uninstall'));
        await _settle(tester);
        expect(tester.takeException(), isNull, reason: 'uninstall');
        await tester.tap(_key('uninstall-confirm'));
        await _settle(tester);
        expect(tester.takeException(), isNull, reason: 'uninstall done');
      });
    }

    for (final (name, brightness, locale, width) in [
      ('light en', Brightness.light, const Locale('en'), 580.0),
      ('dark zh', Brightness.dark, const Locale('zh'), 480.0),
    ]) {
      testWidgets('cancel, timeouts and failure details fit: $name', (tester) async {
        final client = await _env(tester);
        client.stayBusyOnError = true;
        await _pumpCard(tester, size: Size(width, 640), brightness: brightness, locale: locale);
        await _openInstallFromHome(tester);

        // Waiting for the prompt, with Cancel, and the refused cancel.
        client.acceptCancel = false;
        await tester.tap(_key('install-start'));
        await _settle(tester);
        await tester.tap(_key('install-cancel'));
        await _settle(tester);
        expect(_key('install-cancel-late'), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'cancel refused');

        // Setup ran out of time but goes on.
        client.emit(InstallProgress.copying);
        await _settle(tester);
        client.finish.completeError(
          const KdError(KdErrorCode.timeout, 'Windows setup is still running'),
        );
        await _settle(tester);
        expect(_key('install-stalled'), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'stalled');

        // It stopped: retry, then a failure with every detail open.
        client.force(WindowsInstallState.portable);
        await _settle(tester);
        expect(tester.takeException(), isNull, reason: 'timeout banner');
        client.failWith = const KdError.withReason(
          'install_failed',
          InstallFailureReason.filesInUse,
          'CopyFiles failed: sharing violation on C:/Program Files/KubeDesk/kubedesk.exe (32)',
        );
        await tester.tap(_key('install-start'));
        await _settle(tester);
        await tester.tap(_key('install-details-toggle'));
        await _settle(tester);
        expect(find.textContaining('sharing violation'), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'failure with details');
      });
    }

    testWidgets('the home note, the settings tiles and the failure fit 480 wide in Chinese', (
      tester,
    ) async {
      final client = await _env(tester);
      await _pumpCard(
        tester,
        size: const Size(480, 640),
        brightness: Brightness.dark,
        locale: const Locale('zh'),
      );
      expect(find.textContaining('免安装运行：'), findsOneWidget);
      expect(find.text('安装到这台电脑'), findsOneWidget);
      await _openInstallFromHome(tester);
      expect(find.text('安装 KubeDesk'), findsOneWidget);
      client.failWith = const KdError.withReason(
        'install_failed',
        InstallFailureReason.filesInUse,
        'Unable to copy program files',
      );
      await tester.tap(_key('install-start'));
      await _settle(tester);
      expect(find.text('安装没有完成'), findsOneWidget);
      expect(find.textContaining('有些文件正在被占用'), findsOneWidget);
      expect(find.text('Unable to copy program files'), findsNothing);
      await tester.tap(_key('install-details-toggle'));
      await _settle(tester);
      expect(find.text('Unable to copy program files'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
