import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/onboarding/mac_permission_guide.dart';
import 'package:kubedesk_desktop/features/onboarding/permission_guide_resume.dart';

import '_harness.dart';

const _channel = MethodChannel('kubedesk/permission-guide');
const _screen = PermissionGuideResume(
  PermissionGuidePage.onboarding,
  SystemPermission.screenRecording,
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;

  Future<Object?> fromPlatform(String method, [Object? arguments]) async {
    Object? reply;
    await messenger.handlePlatformMessage(
      _channel.name,
      _channel.codec.encodeMethodCall(MethodCall(method, arguments)),
      (message) => reply = _channel.codec.decodeEnvelope(message!),
    );
    return reply;
  }

  tearDown(() => messenger.setMockMethodCallHandler(_channel, null));

  test('routes the guide phases and sends the app icon bounds in logical pixels', () async {
    final guide = MacPermissionGuide(channel: _channel);
    addTearDown(guide.dispose);
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return call.method == 'start' ? 7 : null;
    });
    expect(await guide.start(_screen), 7);

    final phases = [
      PermissionGuidePhase.waitingForSettings,
      PermissionGuidePhase.dragIntoList,
      PermissionGuidePhase.enableToggle,
      PermissionGuidePhase.granted,
      PermissionGuidePhase.needsRestart,
      PermissionGuidePhase.settingsClosed,
      PermissionGuidePhase.installRequired,
      PermissionGuidePhase.ended,
    ];
    final seen = <PermissionGuidePhase>[];
    guide.updates.addListener(() => seen.add(guide.updates.value!.phase));
    for (final phase in phases) {
      final viewId = phase.showsDragSource ? 23 : null;
      await fromPlatform('phaseChanged', {
        ..._screen.wire,
        'guideId': 7,
        'phase': phase.name,
        'viewId': viewId,
        'location': 'other',
        'canInstall': false,
      });
      expect(guide.updates.value!.guideId, 7);
      expect(guide.updates.value!.viewId, viewId);
    }
    expect(seen, phases);

    await guide.setDragRect(23, const Rect.fromLTWH(101.5, 18, 64, 64));
    await guide.setDragRect(23, null);
    await guide.end(7);
    expect(calls.map((call) => call.method), ['start', 'setDragRect', 'setDragRect', 'end']);
    expect(calls[0].arguments, {'page': 'onboarding', 'permission': 'screenRecording'});
    expect(calls[1].arguments, {
      'viewId': 23,
      'rect': {'x': 101.5, 'y': 18.0, 'width': 64.0, 'height': 64.0},
    });
    expect(calls[2].arguments, {'viewId': 23, 'rect': null});
    expect(calls[3].arguments, {'guideId': 7});
  });

  test(
    'sends the spoken name of the icon along with its place, and never without a place',
    () async {
      final guide = MacPermissionGuide(channel: _channel);
      addTearDown(guide.dispose);
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_channel, (call) async {
        calls.add(call);
        return null;
      });
      await guide.setDragRect(
        5,
        const Rect.fromLTWH(24, 80, 52, 52),
        label: 'Drag the app',
        help: 'Into the list.',
      );
      await guide.setDragRect(5, null, label: 'Drag the app', help: 'Into the list.');
      expect(calls[0].arguments, {
        'viewId': 5,
        'rect': {'x': 24.0, 'y': 80.0, 'width': 52.0, 'height': 52.0},
        'label': 'Drag the app',
        'help': 'Into the list.',
      });
      expect(calls[1].arguments, {'viewId': 5, 'rect': null});
    },
  );

  test('reports a pending desktop restart, mounted volume, and separate agent status', () async {
    final guide = MacPermissionGuide(channel: _channel);
    addTearDown(guide.dispose);
    messenger.setMockMethodCallHandler(_channel, (call) async {
      expect(call.method, 'getStatus');
      final agent = call.arguments['target'] == 'agent';
      return {
        'screenRecording': !agent,
        'accessibility': agent,
        'screenRecordingNeedsRestart': !agent,
        'accessibilityNeedsRestart': false,
        'installedInApplications': agent,
        'location': agent ? 'applications' : 'mountedVolume',
        'canInstall': !agent,
      };
    });

    final desktop = await guide.getStatus(PermissionGuidePage.onboarding);
    expect(desktop.permissions.screenRecording, isTrue);
    expect(desktop.permissions.accessibility, isFalse);
    expect(desktop.needsRestart(SystemPermission.screenRecording), isTrue);
    expect(desktop.installedInApplications, isFalse);
    expect(desktop.location, PermissionGuideLocation.mountedVolume);
    expect(desktop.canInstall, isTrue);

    final agent = await guide.getStatus(PermissionGuidePage.agentDialog);
    expect(agent.permissions.screenRecording, isFalse);
    expect(agent.permissions.accessibility, isTrue);
    expect(agent.needsRestart(SystemPermission.accessibility), isFalse);
    expect(agent.installedInApplications, isTrue);
  });

  test('requests and queries the helper through the maintenance client', () async {
    final helper = _AgentMaintenance();
    final guide = MacPermissionGuide(channel: _channel, maintenance: () => helper);
    addTearDown(guide.dispose);
    expect(await fromPlatform('getAgentStatus'), {'screenRecording': false, 'accessibility': true});
    await fromPlatform('requestAgentPermission', {'permission': 'screenRecording'});
    expect(helper.requested, SystemPermission.screenRecording);
  });

  test('restarts and restores the permission page once in the replacement process', () async {
    Map<Object?, Object?>? pending;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      switch (call.method) {
        case 'restartAndResume':
          pending = call.arguments as Map<Object?, Object?>;
          return null;
        case 'takeResume':
          final resume = pending;
          pending = null;
          return resume;
        default:
          fail('Unexpected call ${call.method}');
      }
    });

    final original = MacPermissionGuide(channel: _channel);
    await original.restartAndResume(_screen);
    expect(original.restoredPage.value, isNull);
    original.dispose();

    final replacement = MacPermissionGuide(channel: _channel);
    addTearDown(replacement.dispose);
    await replacement.restoreLaunch();
    expect(replacement.restoredPage.value?.page, PermissionGuidePage.onboarding);
    expect(replacement.restoredPage.value?.permission, SystemPermission.screenRecording);
    replacement.restoredPage.value = null;
    await replacement.restoreLaunch();
    expect(replacement.restoredPage.value, isNull);
  });

  testWidgets('restores the first-run permission step after the server has been saved', (
    tester,
  ) async {
    await TestEnv.create(initial: const AppSettings(serverAddress: 'example.com'));
    setTestSize(tester, const Size(940, 1280));
    final restored = MacPermissionGuide.instance.restoredPage;
    restored.value = _screen;
    addTearDown(() => restored.value = null);

    await tester.pumpWidget(harness(const HomePage()));
    await tester.pumpAndSettle();

    expect(find.text('Screen recording'), findsOneWidget);
    expect(find.text('Accessibility'), findsOneWidget);
    expect(find.text('Check server'), findsNothing);
  });

  testWidgets('restores a permission dialog in the main view', (tester) async {
    await TestEnv.create();
    setTestSize(tester, const Size(940, 1280));
    final restored = MacPermissionGuide.instance.restoredPage;
    restored.value = const PermissionGuideResume(
      PermissionGuidePage.desktopDialog,
      SystemPermission.screenRecording,
    );
    addTearDown(() => restored.value = null);

    await tester.pumpWidget(harness(const PermissionGuideResumeRoute(child: SizedBox())));
    await tester.pumpAndSettle();

    expect(restored.value, isNull);
    expect(find.text('Screen recording'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
  });
}

class _AgentMaintenance implements DesktopMaintenance {
  SystemPermission? requested;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<SystemPermissionStatus> helperPermissions() async =>
      const SystemPermissionStatus(applicable: true, accessibility: true);

  @override
  Future<void> openHelperSettings(SystemPermission permission) async => requested = permission;
}
