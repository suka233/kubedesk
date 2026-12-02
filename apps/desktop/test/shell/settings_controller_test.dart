import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';

/// Records what the controller shows while the client saves, and can fail the save.
class _SavingClient extends MockKubeDeskClient {
  _SavingClient() : super(options: const MockOptions.test());

  SettingsController? controller;
  final shownWhileSaving = <ThemeSetting>[];
  KdError? failWith;

  @override
  Future<void> saveSettings(AppSettings settings) async {
    shownWhileSaving.add(controller!.value.theme);
    final error = failWith;
    if (error != null) throw error;
    return super.saveSettings(settings);
  }
}

void main() {
  late _SavingClient client;
  late SettingsController controller;
  late int notifications;

  setUp(() async {
    client = _SavingClient();
    await client.start(dataDir: 'test');
    controller = SettingsController(client);
    client.controller = controller;
    await controller.load();
    notifications = 0;
    controller.addListener(() => notifications++);
  });

  tearDown(() => client.dispose());

  test('the value changes after the save went through', () async {
    await controller.update((s) => s.copyWith(theme: ThemeSetting.dark));
    // While it was saving the screen still showed the old value.
    expect(client.shownWhileSaving, [ThemeSetting.system]);
    expect(controller.value.theme, ThemeSetting.dark);
    expect(notifications, 1);
    expect((await client.loadSettings()).theme, ThemeSetting.dark);
  });

  test('a save that fails leaves the value as it was and tells nobody', () async {
    client.failWith = const KdError(KdErrorCode.settingsLocked);
    await expectLater(
      controller.update((s) => s.copyWith(theme: ThemeSetting.dark)),
      throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.settingsLocked)),
    );
    expect(controller.value.theme, ThemeSetting.system);
    expect(notifications, 0);
    expect((await client.loadSettings()).theme, ThemeSetting.system);
  });

  test('after a failure the next change starts from the value that is shown', () async {
    client.failWith = const KdError(KdErrorCode.network);
    await expectLater(
      controller.update((s) => s.copyWith(theme: ThemeSetting.dark, otpLength: 8)),
      throwsA(isA<KdError>()),
    );
    client.failWith = null;
    await controller.update((s) => s.copyWith(otpLength: 10));
    expect(controller.value.theme, ThemeSetting.system);
    expect(controller.value.otpLength, 10);
  });
}
