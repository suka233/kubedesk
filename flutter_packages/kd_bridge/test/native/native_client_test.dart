import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart';
import 'package:kd_bridge/src/native/generated/api.dart' as rust;
import 'package:kd_bridge/src/native/native_store.dart';

import '_settings_api.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late FakeSettingsApi api;
  late Directory directory;
  late NativeKubeDeskClient client;

  setUp(() async {
    api = FakeSettingsApi()..install();
    directory = await Directory.systemTemp.createTemp('native-client-');
    client = NativeKubeDeskClient();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('kubedesk/texture'),
      (call) async => {
        'applicable': false,
        'screenRecording': true,
        'accessibility': true,
      },
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('kubedesk/maintenance'),
      (call) async => throw PlatformException(code: 'unavailable'),
    );
  });

  test(
    'Linux reports live unattended and system service state',
    () async {
      api.service = true;
      api.backgroundStatus = {
        'available': true,
        'enabled': true,
        'hasPassword': true,
        'deviceId': 'service-device',
        'sessions': 2,
        'permissionsGranted': false,
        'drmCapture': false,
        'readOnly': true,
        'error': 'No active local session on seat0',
      };
      await client.start(dataDir: directory.path);
      final unattended = await client.unattendedStatus();
      expect(unattended.backgroundAvailable, isTrue);
      expect(unattended.backgroundEnabled, isTrue);
      expect(unattended.hasFixedPassword, isTrue);
      expect(unattended.permissionsGranted, isFalse);
      expect(unattended.drmCapture, isFalse);
      expect(unattended.readOnly, isTrue);
      final maintenance = client.desktopMaintenance!;
      expect(maintenance.hostServiceSupported, isTrue);
      final attached = await maintenance.hostServiceStatus();
      expect(attached.deviceId, 'service-device');
      expect(attached.sessions, 2);
      expect(attached.error, 'No active local session on seat0');
      api.backgroundStatus = {'available': false, 'enabled': false};
      expect((await client.unattendedStatus()).backgroundEnabled, isFalse);
      expect((await client.unattendedStatus()).drmCapture, isNull);
      expect(
        (await maintenance.hostServiceStatus()).registration,
        'notRegistered',
      );
    },
    skip: !Platform.isLinux,
  );

  test('Linux forwards the DRM setting to the service panel', () async {
    api.service = true;
    await client.start(dataDir: directory.path);
    await client.connectTargets.setDrmCapture(true);
    await client.connectTargets.setDrmCapture(false);
    expect(
      api.hostCalls.where((call) => call['kind'] == 'set_drm_capture').map((call) => call['text']),
      ['true', 'false'],
    );
  }, skip: !Platform.isLinux);

  tearDown(() async {
    await client.dispose();
    await api.dispose();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('kubedesk/texture'),
      null,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('kubedesk/maintenance'),
      null,
    );
    await directory.delete(recursive: true);
  });

  test('maps service startup and another session while preserving controller status', () async {
    await client.start(dataDir: directory.path);
    for (final (reason, availability) in [
      ('starting', HostServiceConnection.starting),
      ('other_session', HostServiceConnection.otherSession),
    ]) {
      final state = client.hostServiceConnectionChanges.first;
      api.emit('service_mode', jsonEncode({'enabled': false, 'reason': reason, 'app_name': 'App'}));
      expect(await state, availability);
    }
    final online = client.serverStatus.first;
    api.emit(
      'client',
      '',
      client: const rust.ClientInfo(
        deviceId: 'controller-id',
        fingerprint: 'controller-key',
        status: 'online',
        oneTimePassword: '',
        hasFixedPassword: false,
      ),
    );
    expect(await online, const ServerStatus.online('controller-id'));
    expect(client.applicationDevice?.id, 'controller-id');
    expect(client.localDevice.id, isNull);

    final attached = client.hostServiceConnectionChanges.first;
    api.emit('service_mode', '{"enabled":true,"app_fingerprint":"controller-key"}');
    expect(await attached, HostServiceConnection.attached);
    final stopped = client.hostServiceConnectionChanges.first;
    api.emit('service_mode', '{"enabled":false}');
    expect(await stopped, HostServiceConnection.notRunning);
  });

  test(
    'publishes public Windows host status separately and clears cached panel credentials',
    () async {
      await client.start(dataDir: directory.path);
      final attached = client.hostServiceConnectionChanges.first;
      api.emit('service_mode', '{"enabled":true,"app_fingerprint":"controller-key"}');
      expect(await attached, HostServiceConnection.attached);
      expect(client.hostServiceConnection.access, HostServiceAccess.full);

      final initial = client.serverStatus.first;
      api.emit(
        'client',
        '',
        client: const rust.ClientInfo(
          deviceId: 'service-id',
          fingerprint: 'service-key',
          status: 'online',
          oneTimePassword: 'private-password',
          hasFixedPassword: true,
        ),
      );
      await initial;
      expect(client.oneTimePassword, 'private-password');

      final downgraded = client.hostServiceConnectionChanges.first;
      api.emit('service_mode', '{"enabled":false,"reason":"read_only","app_name":"App"}');
      expect(await downgraded, HostServiceConnection.readOnly);
      expect(client.hostServiceConnection.access, HostServiceAccess.readOnly);
      expect(client.oneTimePassword, isEmpty);
      expect(client.hasFixedPassword, isFalse);

      final controller = client.serverStatus.first;
      api.emit(
        'client',
        '',
        client: const rust.ClientInfo(
          deviceId: 'controller-id',
          fingerprint: 'controller-key',
          status: 'online',
          oneTimePassword: '',
          hasFixedPassword: false,
        ),
      );
      expect(await controller, const ServerStatus.online('controller-id'));
      final host = <String, Object?>{
        'device_id': 'service-id',
        'device_name': 'Example PC',
        'server_status': 'online',
        'panel_access': 'different_console_user',
        'current_session_id': 3,
        'sessions': [
          {'id': 1, 'kind': 'console', 'username': 'Example Owner', 'selectable': true},
          {'id': 3, 'kind': 'rdp', 'username': 'Example User', 'selectable': true},
        ],
      };
      Future<WindowsHostStatus?> emitStatus() {
        final change = client.hostServiceStatusChanges.first;
        api.emit('windows_host_status', jsonEncode({'read_only': true, 'host': host}));
        return change;
      }

      final public = (await emitStatus())!;
      expect(public.deviceId, 'service-id');
      expect(public.deviceName, 'Example PC');
      expect(public.online, isTrue);
      expect(public.readOnlyReason, HostServiceReadOnlyReason.differentConsoleUser);
      expect(public.currentWindowsSessionId, 3);
      expect(public.currentWindowsSessionSelectable, isTrue);
      expect(public.windowsSessions?.last.kind, WindowsSessionKind.rdp);
      expect(public.windowsSessions?.last.username, 'Example User');
      expect(client.applicationDevice?.id, 'controller-id');
      expect(client.localDevice.id, isNull);

      host['server_status'] = 'connecting';
      host['panel_access'] = 'vacant_console_needs_administrator';
      host['sessions'] = [
        {'id': 3, 'kind': 'rdp', 'username': 'Example User', 'selectable': false},
      ];
      final updated = (await emitStatus())!;
      expect(updated.serverStatus, ServerStatusKind.connecting);
      expect(updated.online, isFalse);
      expect(updated.readOnlyReason, HostServiceReadOnlyReason.vacantConsoleNeedsAdministrator);
      expect(updated.currentWindowsSessionSelectable, isFalse);
      expect(client.currentServerStatus, const ServerStatus.online('controller-id'));

      host.remove('panel_access');
      expect((await emitStatus())?.readOnlyReason, HostServiceReadOnlyReason.fullPanelUnavailable);
      host['panel_access'] = 'unknown_reason';
      expect((await emitStatus())?.readOnlyReason, HostServiceReadOnlyReason.fullPanelUnavailable);

      final reattached = client.hostServiceConnectionChanges.first;
      api.emit('service_mode', '{"enabled":true,"app_fingerprint":"controller-key"}');
      expect(await reattached, HostServiceConnection.attached);
      expect(client.oneTimePassword, isEmpty);
      expect(client.hasFixedPassword, isFalse);

      final unavailable = client.hostServiceStatusChanges.first;
      api.emit('service_mode', '{"enabled":false,"reason":"other_session"}');
      expect(await unavailable, isNull);
      expect(client.hostServiceConnection.access, HostServiceAccess.unavailable);
    },
  );

  for (final eventBeforeReply in [false, true]) {
    test('native startup with registration event before reply: $eventBeforeReply', () async {
      const registered = rust.ClientInfo(
        deviceId: 'registered-device',
        fingerprint: 'device-fingerprint',
        status: 'online',
        oneTimePassword: 'device-once',
        hasFixedPassword: false,
      );
      api.localStart = const rust.ClientInfo(
        deviceId: 'cached-device',
        fingerprint: 'device-fingerprint',
        status: 'connecting',
        oneTimePassword: '',
        hasFixedPassword: false,
      );
      if (eventBeforeReply) api.clientBeforeStartReply = registered;
      final restore = Completer<String>();
      api.accountRestore = restore.future;
      try {
        await client.start(dataDir: directory.path).timeout(const Duration(seconds: 1));
        if (!eventBeforeReply) {
          expect(client.currentServerStatus.kind, ServerStatusKind.connecting);
          expect(client.localDevice.id, 'cached-device');
          api.emit('client', '', client: registered);
          await Future<void>.delayed(Duration.zero);
        }
        expect(client.currentServerStatus.kind, ServerStatusKind.online);
        expect(client.localDevice.id, 'registered-device');
        expect(client.oneTimePassword, 'device-once');
      } finally {
        restore.complete('null');
      }
    });
  }

  test('maps retryAt and sends a reconnect request before the server responds', () async {
    final retryAt = DateTime.utc(2026, 11, 26, 20);
    api.localStart = rust.ClientInfo(
      fingerprint: 'device-fingerprint',
      status: 'connecting',
      oneTimePassword: '',
      hasFixedPassword: false,
      retryAtMs: retryAt.millisecondsSinceEpoch,
    );
    await client.start(dataDir: directory.path);
    expect(client.currentServerStatus, ServerStatus.connecting(retryAt: retryAt));

    await client.reconnectServer();
    expect(api.reconnectRequests, 1);
    expect(client.currentServerStatus.retryAt, retryAt);
    final attempting = client.serverStatus.first;
    api.emit(
      'client',
      '',
      client: const rust.ClientInfo(
        fingerprint: 'device-fingerprint',
        status: 'connecting',
        oneTimePassword: '',
        hasFixedPassword: false,
      ),
    );
    expect(await attempting, const ServerStatus.connecting());
  });

  test(
    'maps changing registration refusal reasons while connecting and clears on recovery',
    () async {
      await client.start(dataDir: directory.path);
      for (final reason in [KdErrorCode.blocked, KdErrorCode.rateLimited]) {
        final status = client.serverStatus.first;
        api.emit(
          'client',
          '',
          client: rust.ClientInfo(
            fingerprint: 'device-fingerprint',
            status: 'connecting',
            oneTimePassword: '',
            hasFixedPassword: false,
            retryReason: reason,
          ),
        );
        expect(await status, ServerStatus.connecting(retryReason: reason));
        expect(client.currentServerStatus.retryReason, reason);
        expect(client.currentServerStatus.errorCode, isNull);
      }
      expect(
        const ServerStatus.connecting(retryReason: KdErrorCode.blocked),
        isNot(const ServerStatus.connecting(retryReason: KdErrorCode.rateLimited)),
      );
      final online = client.serverStatus.first;
      api.emit(
        'client',
        '',
        client: const rust.ClientInfo(
          deviceId: 'device-one',
          fingerprint: 'device-fingerprint',
          status: 'online',
          oneTimePassword: '',
          hasFixedPassword: false,
        ),
      );
      expect(await online, const ServerStatus.online('device-one'));
      expect(client.currentServerStatus.retryReason, isNull);
    },
  );

  test('registration recovery restores the account after an overlapping startup failure', () async {
    api.localStart = const rust.ClientInfo(
      fingerprint: 'device-fingerprint',
      status: 'connecting',
      oneTimePassword: '',
      hasFixedPassword: false,
    );
    final initial = Completer<String>();
    final calls = <Object?>[];
    api.onAccountCall = (request) async {
      calls.add(request['kind']);
      return request['kind'] == 'configure'
          ? initial.future
          : jsonEncode({
              'id': 'saved-account',
              'username': 'example',
              'display_name': 'Example',
            });
    };
    await client.start(dataDir: directory.path);
    expect(client.restoring, isTrue);
    final restored = client.userChanges.firstWhere((user) => user != null);
    final online = client.serverStatus.firstWhere((status) => status.isOnline);
    api.emit(
      'client',
      '',
      client: const rust.ClientInfo(
        deviceId: 'registered-device',
        fingerprint: 'device-fingerprint',
        status: 'online',
        oneTimePassword: '',
        hasFixedPassword: false,
      ),
    );
    await online;
    initial.completeError(const rust.BridgeError(code: 'network', message: 'Unreachable'));
    expect((await restored)?.id, 'saved-account');
    expect(client.restoring, isFalse);
    expect(calls, ['configure', 'restore']);
  });

  test('withdrawal completes the matching request and prevents a late native approval', () async {
    await client.start(dataDir: directory.path);
    final pending = client.incomingRequests.first;
    api.emit(
      'incoming',
      '',
      incoming: rust.IncomingInfo(
        onlineParticipants: const [],
        requestId: 42,
        controllerId: 'example-controller',
        controllerName: 'Example',
        fingerprint: 'example',
        sas: '123456',
        firstContact: true,
        permissions: ['view'],
        expiresAtMs: DateTime.now().add(const Duration(seconds: 30)).millisecondsSinceEpoch,
      ),
    );
    final request = await pending;
    expect(request.firstContact, isTrue);
    api.emit('incoming_closed', '42');
    await request.closed;
    await expectLater(
      request.approve({Permission.view}),
      throwsA(isA<KdError>().having((error) => error.code, 'code', KdErrorCode.timeout)),
    );
    expect(api.hostCalls.where((call) => call['kind'] == 'approve'), isEmpty);
  });

  test('native connect preserves the pending approval error code', () async {
    await client.start(dataDir: directory.path);
    api.connectError = const rust.BridgeError(
      code: 'pending_approval',
      message: 'This device is pending approval.',
    );
    await expectLater(
      client.connect(const ConnectRequest(peerId: 'example-device')),
      throwsA(
        isA<KdError>()
            .having((error) => error.code, 'code', KdErrorCode.pendingApproval)
            .having((error) => error.message, 'message', 'This device is pending approval.'),
      ),
    );
  });

  test('native connect distinguishes the configured server from an offline peer', () async {
    await client.start(dataDir: directory.path);
    for (final code in [KdErrorCode.serverUnavailable, KdErrorCode.offline]) {
      api.connectError = rust.BridgeError(code: code, message: 'Unreachable');
      await expectLater(
        client.connect(const ConnectRequest(peerId: 'example-device')),
        throwsA(isA<KdError>().having((error) => error.code, 'code', code)),
      );
    }
  });

  test('native connect preserves desktop refusal codes and messages', () async {
    await client.start(dataDir: directory.path);
    for (final (code, message) in [
      (KdErrorCode.linuxWaylandSignIn, 'Wayland sign-in is unavailable.'),
      (KdErrorCode.linuxTextConsole, 'The host is on a text console.'),
      (KdErrorCode.linuxNoGraphicalSession, 'The host has no graphical session.'),
      (KdErrorCode.linuxDesktopHelperPending, 'The host desktop is getting ready.'),
      (KdErrorCode.linuxDesktopConfirmationUnavailable, 'The host cannot confirm requests.'),
    ]) {
      api.connectError = rust.BridgeError(code: code, message: message);
      await expectLater(
        client.connect(const ConnectRequest(peerId: 'example-device')),
        throwsA(
          isA<KdError>()
              .having((error) => error.code, 'code', code)
              .having((error) => error.message, 'message', message),
        ),
      );
    }
  });

  test(
    'desktop maintenance counts connections, viewers and incoming sessions',
    () async {
      api.connectReply = const rust.SessionInfo(
        sessionId: 'viewer',
        peerId: 'example-device',
        peerName: 'Example',
        sas: '123456',
        textureId: 1,
        displays: [],
        inputAllowed: false,
        passwordSaved: false,
        cursorFollow: false,
        macShortcutMapping: true,
        remoteInputMethod: false,
        permissions: ['view'],
        path: 'direct',
        workspaceCapabilities: [],
        supportsMultipleDisplays: false,
      );
      await client.start(dataDir: directory.path);
      final maintenance = client.desktopMaintenance!;
      final counts = <int>[];
      final subscription = maintenance.activeSessionCountChanges.listen(counts.add);
      addTearDown(subscription.cancel);
      expect(maintenance.activeSessionCount, 0);

      final attempt = client.beginConnect(const ConnectRequest(peerId: 'example-device'));
      expect(maintenance.activeSessionCount, 1);
      final viewer = await attempt.result;
      expect(maintenance.activeSessionCount, 1);
      api.emit(
        'host_started',
        jsonEncode({
          'peer_name': 'Example controller',
          'session_permissions': ['view'],
          'max_permissions': ['view', 'input'],
        }),
        sessionId: 'incoming',
      );
      await Future<void>.delayed(Duration.zero);
      expect(maintenance.activeSessionCount, 2);

      api.emit('closed', '', sessionId: viewer.sessionId);
      await Future<void>.delayed(Duration.zero);
      expect(maintenance.activeSessionCount, 1);
      api.emit('host_ended', '', sessionId: 'incoming');
      await Future<void>.delayed(Duration.zero);
      expect(maintenance.activeSessionCount, 0);
      api.emit('host_reset', '');
      await Future<void>.delayed(Duration.zero);
      expect(counts, [1, 2, 1, 2, 1, 0]);
    },
    skip: Platform.isAndroid || Platform.isIOS,
  );

  test('LAN and guest attempts report approval and cancel the same native operation', () async {
    await client.start(dataDir: directory.path);
    for (final kind in ['lan', 'guest']) {
      final connect = Completer<rust.SessionInfo>();
      late String operation;
      late Map<String, dynamic> payload;
      api.onConnectAssistance = (id, data) {
        operation = id;
        payload = data;
        return connect.future;
      };
      final stages = <SessionStateKind>[];
      final sas = <String>[];
      final request = ConnectRequest(peerId: 'example-device', onStage: stages.add, onSas: sas.add);
      final attempt = kind == 'lan'
          ? client.beginConnectLan(
              const LanDevice(
                id: 'example-device',
                name: 'Example',
                fingerprint: '',
                addresses: [],
              ),
              request,
            )
          : client.beginConnectGuest('kubedesk://guest?id=example-device', request);
      final failed = expectLater(
        attempt.result,
        throwsA(isA<KdError>().having((error) => error.code, 'code', 'cancelled')),
      );
      await Future<void>.delayed(Duration.zero);
      expect(payload['kind'], kind == 'lan' ? 'connect_lan' : 'connect_guest');
      api.emit('authenticating', '123 456', operationId: operation);
      api.emit('waitingApproval', '', operationId: operation);
      await Future<void>.delayed(Duration.zero);
      expect(stages, [
        SessionStateKind.connecting,
        SessionStateKind.authenticating,
        SessionStateKind.waitingApproval,
      ]);
      expect(sas, ['123 456']);
      await attempt.cancel();
      expect(api.cancelledConnects.last, operation);
      connect.completeError(const rust.BridgeError(code: 'cancelled', message: 'Cancelled'));
      await failed;
    }
    expect(api.cancelledConnects.toSet(), hasLength(2));
  });

  test('native display events reach the connected viewer, even before it registers', () async {
    api.connectReply = const rust.SessionInfo(
      sessionId: 'viewer',
      peerId: 'example-device',
      peerName: 'Example',
      sas: '123456',
      textureId: 41,
      displays: [
        rust.DisplayInfo(id: 9, name: 'Primary', width: 320, height: 180, scale: 1, primary: true),
        rust.DisplayInfo(id: 10, name: 'Second', width: 160, height: 90, scale: 1, primary: false),
      ],
      inputAllowed: false,
      passwordSaved: false,
      cursorFollow: false,
      macShortcutMapping: true,
      remoteInputMethod: false,
      permissions: ['view'],
      path: 'direct',
      workspaceCapabilities: [],
      supportsMultipleDisplays: true,
      videoCodecs: rust.VideoCodecInfo(
        available: ['hevc', 'vp9'],
        preferred: 'hevc',
        supportsSwitch: true,
      ),
    );
    await client.start(dataDir: directory.path);
    final gate = Completer<void>();
    api.connectGate = gate.future;
    final connecting = client.connect(
      const ConnectRequest(
        peerId: 'example-device',
        preferredVideoCodec: VideoCodec.hevc,
        deferDisplaySelection: true,
        tunnelOnly: true,
      ).copyWith(viewOnly: false),
    );
    api.emit('first_frame', '{"display_id":9,"texture_id":41}', sessionId: 'viewer');
    await Future<void>.delayed(Duration.zero);
    gate.complete();
    final session = await connecting;
    expect((session as SessionFramePresentation).hasPresentedFrame(), isTrue);
    expect(api.connectPreferredVideoCodec, 'hevc');
    expect(api.connectDeferredDisplay, isTrue);
    expect(api.connectTunnelOnly, isTrue);
    expect(session.availableVideoCodecs, [VideoCodec.hevc, VideoCodec.vp9]);
    expect(session.preferredVideoCodec, VideoCodec.hevc);
    expect(session.supportsVideoCodecSwitch, isTrue);
    final displays = session.displayAccess!;
    final maps = <Map<int, int>>[];
    final failures = <DisplayStreamFailure>[];
    addTearDown(displays.displayTextureChanges.listen(maps.add).cancel);
    addTearDown(displays.displayFailures.listen(failures.add).cancel);
    expect(displays.subscribedDisplayIds, isEmpty);
    expect(displays.textureIdForDisplay(9), isNull);
    expect(displays.textureIdForDisplay(10), isNull);

    api.emit('display_textures', '{"ids":[9,10],"textures":{"9":42,"10":43}}', sessionId: 'viewer');
    api.emit('display_failed', '{"id":10,"code":"capture_failed"}', sessionId: 'viewer');
    await Future<void>.delayed(Duration.zero);
    expect(displays.subscribedDisplayIds, [9, 10]);
    expect(displays.textureIdForDisplay(9), 42);
    expect(displays.textureIdForDisplay(10), 43);
    expect(maps, [
      {9: 42, 10: 43},
    ]);
    expect(failures.map((failure) => (failure.displayId, failure.code)), [(10, 'capture_failed')]);

    final stage = session as AppViewStagePresentation;
    final stageChanges = <int?>[];
    addTearDown(
      stage.appStageFrameChanges.listen((_) {
        stageChanges.add(stage.appStageFrame(10)?.generation);
      }).cancel,
    );
    api.emit(
      'app_stage_frame',
      '{"display_id":10,"texture_id":43,"layout_generation":3,'
          '"width":160,"height":90,"crops":{"41":[5,10,80,40],"42":[90,3,30,20]}}',
      sessionId: 'viewer',
    );
    await Future<void>.delayed(Duration.zero);
    expect(stageChanges, [3]);
    expect(stage.appStageFrame(10)?.textureId, 43);
    expect(stage.appStageFrame(10)?.size, const Size(160, 90));
    expect(stage.appStageFrame(10)?.crops, {
      41: const Rect.fromLTWH(5, 10, 80, 40),
      42: const Rect.fromLTWH(90, 3, 30, 20),
    });

    final recoveries = expectLater(displays.displayRecoveries, emitsInOrder([10, emitsDone]));
    api.emit('display_recovered', '{"id":10}', sessionId: 'viewer');
    api.emit('display_textures', '{"ids":[9],"textures":{"9":42}}', sessionId: 'viewer');
    await Future<void>.delayed(Duration.zero);
    expect(displays.subscribedDisplayIds, [9]);
    expect(maps.last, {9: 42});
    expect(displays.textureIdForDisplay(10), isNull);
    expect(stageChanges, [3, null]);

    final presentation = session as SessionFramePresentation;
    api.emit('first_frame', '{"display_id":9,"texture_id":42}', sessionId: 'viewer');
    api.emit('display_textures', '{"ids":[],"textures":{"9":42}}', sessionId: 'viewer');
    await Future<void>.delayed(Duration.zero);
    expect(displays.subscribedDisplayIds, isEmpty);
    expect(displays.textureIdForDisplay(9), 42);
    expect(presentation.hasPresentedFrame(displayId: 9), isTrue);
    api.emit('display_textures', '{"ids":[9],"textures":{"9":42}}', sessionId: 'viewer');
    await Future<void>.delayed(Duration.zero);
    expect(displays.subscribedDisplayIds, [9]);
    expect(presentation.hasPresentedFrame(displayId: 9), isTrue);

    api.emit('closed', 'normal', sessionId: 'viewer');
    await recoveries;
  });

  test('tunnel, clipboard and elevation changes reach the connected session', () async {
    api
      ..connectReply = const rust.SessionInfo(
        sessionId: 'viewer',
        peerId: 'example-device',
        peerName: 'Example',
        peerPlatform: 'windows',
        sas: '123456',
        textureId: 41,
        displays: [],
        inputAllowed: true,
        passwordSaved: false,
        cursorFollow: false,
        macShortcutMapping: true,
        remoteInputMethod: false,
        permissions: ['input', 'tunnel'],
        path: 'direct',
        workspaceCapabilities: [],
        supportsMultipleDisplays: true,
      )
      ..onFeatureCall = (request) async => switch (request['kind']) {
        'forward_open' => '{"id":"forward-0","address":"127.0.0.1:53000"}',
        'elevation_state' => '{"phase":"available","portable":true}',
        _ => throw const rust.BridgeError(code: 'unsupported', message: ''),
      };
    await client.start(dataDir: directory.path);
    final session = await client.connect(const ConnectRequest(peerId: 'example-device'));
    final forward = await session.openPortForward(remoteHost: '127.0.0.1', remotePort: 3389);
    expect(forward.connections, 0);

    api.emit('forward', '{"handle":"forward-0","connections":1}', sessionId: 'viewer');
    api.emit('clipboard_state', '{"enabled":false,"revision":2}', sessionId: 'viewer');
    api.emit('session_elevation', '{"phase":"waiting_approval"}', sessionId: 'viewer');
    await Future<void>.delayed(Duration.zero);
    expect(forward.connections, 1);
    expect(session.clipboard.enabled, isFalse);
    expect(
      (session as SessionElevationAccess).elevationState.phase,
      ElevationPhase.waitingApproval,
    );
    api.emit('closed', 'normal', sessionId: 'viewer');
  });

  test('second-screen companion state reaches the viewer, even before it registers', () async {
    api.connectReply = const rust.SessionInfo(
      sessionId: 'viewer',
      peerId: 'example-device',
      peerName: 'Example',
      sas: '123456',
      textureId: 41,
      displays: [
        rust.DisplayInfo(id: 9, name: 'Primary', width: 320, height: 180, scale: 1, primary: true),
      ],
      inputAllowed: true,
      passwordSaved: false,
      cursorFollow: false,
      macShortcutMapping: true,
      remoteInputMethod: false,
      permissions: ['view', 'input'],
      path: 'direct',
      workspaceCapabilities: [],
      supportsMultipleDisplays: true,
      videoCodecs: rust.VideoCodecInfo(available: ['vp9'], preferred: 'vp9', supportsSwitch: false),
    );
    await client.start(dataDir: directory.path);
    final gate = Completer<void>();
    api.connectGate = gate.future;
    final connecting = client.connect(const ConnectRequest(peerId: 'example-device'));
    api.emit('second_screen_companion', '{"available":true,"enabled":false}', sessionId: 'viewer');
    await Future<void>.delayed(Duration.zero);
    gate.complete();
    final session = await connecting;
    expect(session.peerCanBeSecondScreen, isTrue);

    api.emit('second_screen_companion', '{"available":false,"enabled":false}', sessionId: 'viewer');
    await Future<void>.delayed(Duration.zero);
    expect(session.peerCanBeSecondScreen, isFalse);
    api.emit('closed', 'normal', sessionId: 'viewer');
  });

  test('collaboration notices retain the remaining wire action numbers', () async {
    await client.start(dataDir: directory.path);
    const expected = {
      1: CollaborationSharedAction.matchWindow,
      2: CollaborationSharedAction.virtualDisplay,
      4: CollaborationSharedAction.switchDirection,
      5: CollaborationSharedAction.lockScreen,
      6: CollaborationSharedAction.logout,
      7: CollaborationSharedAction.restart,
    };
    final actions = client.hostCollaboration!.notices
        .map((event) => event.notice.action)
        .take(expected.length)
        .toList();
    for (final action in expected.keys) {
      api.emit(
        'host_collaboration_notice',
        jsonEncode({
          'desktop_id': '0',
          'event': {
            'kind': 6,
            'shared_action': action,
            'participant': {
              'id': 1,
              'display_name': 'Controller',
              'platform': 3,
              'color': 0,
              'kind': 0,
              'can_input': true,
              'speaking': false,
            },
          },
        }),
      );
    }
    expect(await actions, expected.values.toList());
  });

  test('the account restores in the background and counts as restoring meanwhile', () async {
    final restore = Completer<String>();
    api.accountRestore = restore.future;
    final seen = <bool>[];
    final subscription = client.userChanges.listen((_) => seen.add(client.restoring));
    addTearDown(subscription.cancel);

    await client.start(dataDir: directory.path).timeout(const Duration(seconds: 1));
    expect(client.restoring, isTrue);
    expect(client.currentUser, isNull);

    restore.complete('null');
    await Future<void>.delayed(Duration.zero);
    expect(client.restoring, isFalse);
    expect(seen.last, isFalse);
  });

  test('system permissions only publish when a grant or applicability changes', () async {
    var applicable = false;
    var screenRecording = false;
    var accessibility = false;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('kubedesk/texture'),
      (call) async => {
        'applicable': applicable,
        'screenRecording': screenRecording,
        'accessibility': accessibility,
      },
    );
    final published = <(bool, bool, bool)>[];
    final subscription = client.systemPermissions.listen((status) {
      published.add((status.applicable, status.screenRecording, status.accessibility));
    });
    addTearDown(subscription.cancel);
    await client.start(dataDir: directory.path);

    await client.checkSystemPermissions();
    applicable = true;
    await client.checkSystemPermissions();
    screenRecording = true;
    await client.checkSystemPermissions();
    accessibility = true;
    expect((await client.checkSystemPermissions()).allGranted, isTrue);
    expect((await client.checkSystemPermissions()).allGranted, isTrue);
    screenRecording = false;
    expect((await client.checkSystemPermissions()).allGranted, isFalse);
    await Future<void>.delayed(Duration.zero);

    expect(published, [
      (false, false, false),
      (true, false, false),
      (true, true, false),
      (true, true, true),
      (true, false, true),
    ]);
  });

  test('control switch forwards decisions and adopts the prepared viewer', () async {
    await client.start(dataDir: directory.path);
    await client.saveSettings((await client.loadSettings()).copyWith(macShortcutMapping: false));
    final mappingCommand = Completer<rust.SessionCommand>();
    final acknowledged = Completer<void>();
    addTearDown(() {
      if (!acknowledged.isCompleted) acknowledged.complete();
    });
    api.onSessionCommand = (command) {
      mappingCommand.complete(command);
      return acknowledged.future;
    };
    api.switchUnavailable = 'peer_unsupported';
    final access = (client as KubeDeskClient).controlSwitch!;
    expect(
      (await access.controlSwitchAvailability('original')).reason,
      ControlSwitchReason.peerUnsupported,
    );
    api.switchUnavailable = null;
    expect((await access.controlSwitchAvailability('original')).available, isTrue);
    await access.requestControlSwitch('original');
    expect(api.hostCalls.last, {'kind': 'control_switch_request', 'session_id': 'original'});

    final events = <ControlSwitchEvent>[];
    final subscription = access.controlSwitchEvents.listen(events.add);
    addTearDown(subscription.cancel);
    api.emit(
      'control_switch',
      jsonEncode({
        'request_id': 5,
        'state': 'incoming',
        'peer_id': 'example-device',
        'peer_name': 'Example',
        'expires_at_ms': 123456,
      }),
      sessionId: 'original',
    );
    await access.answerControlSwitch('original', 5, allow: true);
    expect(api.hostCalls.last, {
      'kind': 'control_switch_answer',
      'session_id': 'original',
      'id': '5',
      'allow': true,
    });
    api.emit(
      'control_switch',
      jsonEncode({'request_id': 5, 'state': 'completed', 'new_session_id': 'reverse'}),
      sessionId: 'original',
      session: const rust.SessionInfo(
        sessionId: 'reverse',
        peerId: 'example-device',
        peerName: 'Example',
        sas: '123456',
        textureId: 19,
        displays: [],
        inputAllowed: true,
        passwordSaved: false,
        cursorFollow: false,
        macShortcutMapping: true,
        remoteInputMethod: false,
        permissions: ['view', 'input', 'clipboardRead', 'clipboardWrite'],
        path: 'direct',
        workspaceCapabilities: [],
      ),
    );
    final command = await mappingCommand.future;
    expect(command.kind, 'mac_shortcut_mapping');
    expect(command.down, isFalse);
    expect(events.map((event) => event.phase), [ControlSwitchPhase.incoming]);
    acknowledged.complete();
    await Future<void>.delayed(Duration.zero);
    expect(events.map((event) => event.phase), [
      ControlSwitchPhase.incoming,
      ControlSwitchPhase.completed,
    ]);
    expect(events.first.expiresAt?.millisecondsSinceEpoch, 123456);
    expect(events.last.newSession?.sessionId, 'reverse');
    expect(events.last.newSession?.textureId, 19);
    expect(events.last.newSession?.macShortcutMapping, isFalse);
  });

  test('macOS unattended status reads current grants without publishing them', () async {
    await client.start(dataDir: directory.path);
    final published = <SystemPermissionStatus>[];
    final subscription = client.systemPermissions.listen(published.add);
    addTearDown(subscription.cancel);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('kubedesk/texture'),
      (call) async => {'applicable': true, 'screenRecording': true, 'accessibility': false},
    );

    final readiness = await client.unattendedStatus();
    expect(readiness.backgroundEnabled, isFalse);
    expect(readiness.permissionsGranted, isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(published, isEmpty);
    await client.checkSystemPermissions();
    await Future<void>.delayed(Duration.zero);
    expect(published.single.accessibility, isFalse);
  }, skip: !Platform.isMacOS);

  for (final service in [false, true]) {
    test('password changes do not depend on writing the UI cache (service: $service)', () async {
      api.service = service;
      await client.start(dataDir: directory.path);
      await Directory('${directory.path}/.desktop.json.tmp').create();

      api.settingsLocked = true;
      await expectLater(
        client.setFixedPassword('example-first'),
        throwsA(isA<KdError>().having((error) => error.code, 'code', 'settings_locked')),
      );
      api.settingsLocked = false;

      for (final password in ['example-first', 'example-replacement', null]) {
        await client.setFixedPassword(password);
        expect(client.hasFixedPassword, password != null);
      }
      expect(
        api.hostCalls.where((call) => call['kind'] == 'fixed').map((call) => call['password']),
        ['example-first', 'example-replacement', null],
      );
    });
  }

  test(
    'service events keep authoritative host metadata and forward existing controls',
    () async {
      final backends = <HostBackend>[];
      final backendSubscription = client.hostBackendChanges.listen(
        backends.add,
      );
      addTearDown(backendSubscription.cancel);
      api.service = true;
      await client.start(dataDir: directory.path);
      void emit(
        String kind, {
        String text = '',
        String sessionId = '',
        String peerId = '',
        List<String> permissions = const [],
        rust.IncomingInfo? incoming,
        rust.ClientInfo? info,
      }) {
        api.events.add(
          rust.NativeEvent(
            kind: kind,
            sessionId: sessionId,
            operationId: '',
            text: text,
            permissions: permissions,
            peerId: peerId,
            incoming: incoming,
            client: info,
          ),
        );
      }

      emit(
        'service_mode',
        text: jsonEncode({
          'enabled': true,
          'app_device_id': 'app-device',
          'app_fingerprint': 'app-fingerprint',
        }),
      );
      emit(
        'host_started',
        sessionId: 'host-one',
        peerId: 'controller-one',
        permissions: ['view'],
        text: jsonEncode({
          'peer_name': 'Example controller',
          'started_at_ms': 123456,
          'path': 'relayWs',
          'bytes_sent': 100,
          'bytes_received': 40,
          'controller_platform': 'windows',
          'approval': 'automatic',
          'session_permissions': ['view'],
          'max_permissions': ['view', 'input'],
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(client.hostPanel, same(client));
      expect(client.hostBackend, HostBackend.service);
      expect(client.serviceMode, isTrue);
      expect(client.localDevice.id, 'service-device');
      expect(client.localDevice.fingerprint, 'service-fingerprint');
      expect(client.applicationDevice!.id, 'app-device');
      expect(client.oneTimePassword, 'service-once');
      expect(client.hasFixedPassword, isTrue);
      expect(
        client.currentHostSessions.single.startedAt.millisecondsSinceEpoch,
        123456,
      );
      expect(client.currentHostSessions.single.maxPermissions, {
        SessionPermission.view,
        SessionPermission.input,
      });
      expect(client.currentHostPaths, {'host-one': 'relayWs'});
      expect(client.currentHostSessions.single.path, LinkPath.relayWs);
      expect(client.currentHostSessions.single.directRoute, isNull);
      expect(client.currentHostSessions.single.bytesSent, 100);
      expect(
        client.currentHostSessions.single.controllerPlatform,
        DevicePlatform.windows,
      );
      expect(
        client.currentHostSessions.single.approval,
        SessionApproval.automatic,
      );
      emit(
        'host_traffic',
        sessionId: 'host-one',
        text: jsonEncode({
          'path': 'direct',
          'direct_route': 'overlay',
          'bytes_sent': 900,
          'bytes_received': 200,
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(client.currentHostPaths, {'host-one': 'direct'});
      expect(client.currentHostSessions.single.path, LinkPath.direct);
      expect(client.currentHostSessions.single.directRoute, DirectRoute.overlay);
      expect(client.currentHostSessions.single.bytesReceived, 200);
      emit(
        'host_permissions',
        sessionId: 'host-one',
        permissions: [],
        text: jsonEncode({'session_permissions': []}),
      );
      await Future<void>.delayed(Duration.zero);
      expect(client.currentHostSessions.single.sessionPermissions, isEmpty);
      expect(client.currentHostSessions.single.directRoute, DirectRoute.overlay);
      expect(client.currentHostSessions.single.bytesSent, 900);
      expect(client.currentHostSessions.single.maxPermissions, {
        SessionPermission.view,
        SessionPermission.input,
      });
      await client.setHostPermissions('host-one', {SessionPermission.view});
      await client.disconnectHostSession('host-one');
      expect(await client.refreshOneTimePassword(), 'service-rotated');
      await client.setFixedPassword(null);
      final incoming = client.incomingRequests.first;
      emit(
        'incoming',
        incoming: const rust.IncomingInfo(
          onlineParticipants: [],
          requestId: 42,
          controllerId: 'controller-two',
          controllerName: 'New controller',
          fingerprint: 'example-fingerprint',
          sas: '123456',
          firstContact: false,
          permissions: ['view'],
          expiresAtMs: 9999999999999,
        ),
      );
      final request = await incoming;
      expect(request.firstContact, isFalse);
      await request.approve({Permission.view});
      expect(
        api.hostCalls,
        containsAll([
          {
            'kind': 'host_permissions',
            'session_id': 'host-one',
            'permissions': ['view'],
          },
          {'kind': 'disconnect', 'id': 'host-one'},
          {'kind': 'refresh'},
          {'kind': 'fixed', 'password': null},
          {
            'kind': 'approve',
            'id': 42,
            'allow': true,
            'permissions': ['view'],
          },
        ]),
      );
      final chat = client.hostChat('host-one');
      final received = chat.changes.first;
      emit('host_chat', sessionId: 'host-one', text: 'Controller reply');
      expect((await received).single.fromMe, isFalse);
      await chat.send('Host reply');
      expect(chat.messages.last.fromMe, isTrue);
      expect(
        api.hostCalls,
        contains(
          equals({
            'kind': 'host_chat',
            'session_id': 'host-one',
            'text': 'Host reply',
          }),
        ),
      );
      final activity = client.hostActivity.first;
      emit(
        'host_activity',
        sessionId: 'host-one',
        text: jsonEncode({'kind': 'fileTransfer', 'at_ms': 999}),
      );
      expect((await activity).kind, HostActivityKind.fileTransfer);
      final closed = Completer<void>();
      final chatSubscription = chat.changes.listen(
        (_) {},
        onDone: closed.complete,
      );
      emit('host_ended', sessionId: 'host-one');
      await closed.future;
      await chatSubscription.cancel();
      await expectLater(
        chat.send('Ended'),
        throwsA(isA<KdError>().having((error) => error.code, 'code', 'closed')),
      );
      expect(() => client.hostChat('host-one'), throwsA(isA<KdError>()));
      emit('host_reset');
      emit('service_mode', text: jsonEncode({'enabled': false}));
      emit(
        'client',
        info: const rust.ClientInfo(
          deviceId: 'device-one',
          fingerprint: 'device-fingerprint',
          status: 'offline',
          oneTimePassword: 'app-once',
          hasFixedPassword: false,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(backends, [HostBackend.service, HostBackend.app]);
      expect(client.hostBackend, HostBackend.app);
      expect(client.serviceMode, isFalse);
      expect(client.applicationDevice, isNull);
      expect(client.currentHostSessions, isEmpty);
      expect(client.currentHostPaths, isEmpty);
      expect(client.localDevice.id, 'device-one');
      expect(client.oneTimePassword, 'app-once');
    },
  );

  test(
    'first launch uses the embedded address and pin without saving preferences',
    () async {
      await client.start(dataDir: directory.path);

      expect((await client.loadSettings()).serverAddress, api.embeddedServer);
      expect(api.starts.single.server, api.embeddedServer);
      expect(api.starts.single.key, base64Decode(api.embeddedKey));
      expect(client.currentServerStatus.kind, ServerStatusKind.online);
      expect(await File('${directory.path}/desktop.json').exists(), isFalse);
    },
  );

  test(
    'an unconfigured build keeps the server address empty and starts offline',
    () async {
      api.embeddedServer = '';
      api.embeddedKey = '';
      await client.start(dataDir: directory.path);

      expect((await client.loadSettings()).serverAddress, isEmpty);
      expect(api.starts.single.server, isEmpty);
      expect(api.starts.single.key, isNull);
      expect(client.currentServerStatus.kind, ServerStatusKind.offline);
    },
  );

  test(
    'saved preferences without a server use the default without rewriting the file',
    () async {
      final store = NativeStore(directory);
      store.settings = const AppSettings(
        theme: ThemeSetting.dark,
        otpLength: 16,
      );
      await store.save();
      final file = File('${directory.path}/desktop.json');
      final original = await file.readAsString();

      await client.start(dataDir: directory.path);
      final settings = await client.loadSettings();

      expect(settings.serverAddress, api.embeddedServer);
      expect(settings.theme, ThemeSetting.dark);
      expect(settings.otpLength, 16);
      expect(api.starts.single.key, base64Decode(api.embeddedKey));
      expect(await file.readAsString(), original);
    },
  );

  test(
    'saved server, pin and preferences take precedence over the embedded server',
    () async {
      const savedServer = 'https://example.com:8443';
      final savedKey = base64Encode(List.filled(32, 2));
      final store = NativeStore(directory);
      store.settings = const AppSettings(
        serverAddress: savedServer,
        theme: ThemeSetting.dark,
        language: LanguageSetting.en,
        otpLength: 16,
      );
      store.pins[savedServer] = savedKey;
      await store.save();
      final file = File('${directory.path}/desktop.json');
      final original = await file.readAsString();

      await client.start(dataDir: directory.path);
      final settings = await client.loadSettings();

      expect(settings.serverAddress, savedServer);
      expect(settings.theme, ThemeSetting.dark);
      expect(settings.language, LanguageSetting.en);
      expect(settings.otpLength, 16);
      expect(api.starts.single.server, savedServer);
      expect(api.starts.single.key, base64Decode(savedKey));
      expect(await file.readAsString(), original);
    },
  );

  test(
    'a saved default address uses its embedded pin after normalization',
    () async {
      final store = NativeStore(directory);
      store.settings = const AppSettings(serverAddress: 'https://EXAMPLE.com/');
      await store.save();

      await client.start(dataDir: directory.path);

      expect(
        (await client.loadSettings()).serverAddress,
        store.settings.serverAddress,
      );
      expect(api.starts.single.server, api.embeddedServer);
      expect(api.starts.single.key, base64Decode(api.embeddedKey));
    },
  );

  group('default server', () {
    test('a first launch uses it', () async {
      await client.start(dataDir: directory.path);
      expect(client.usesDefaultServer, isTrue);
      expect(client.usingDefaultServer, isTrue);
    });

    test('a saved address that only differs in spelling still counts', () async {
      final store = NativeStore(directory);
      store.settings = const AppSettings(serverAddress: 'https://EXAMPLE.com/');
      await store.save();
      await client.start(dataDir: directory.path);
      expect(client.usesDefaultServer, isTrue);
    });

    test('an own server does not', () async {
      final store = NativeStore(directory);
      store.settings = const AppSettings(serverAddress: 'https://example.com:8443');
      store.pins['https://example.com:8443'] = base64Encode(List.filled(32, 2));
      await store.save();
      await client.start(dataDir: directory.path);
      expect(client.usesDefaultServer, isFalse);
      expect(client.usingDefaultServer, isFalse);
    });

    test('a build without one never does', () async {
      api.embeddedServer = '';
      api.embeddedKey = '';
      await client.start(dataDir: directory.path);
      expect(client.usesDefaultServer, isFalse);

      final store = NativeStore(directory);
      store.settings = const AppSettings(serverAddress: 'https://example.com');
      await store.save();
      await client.loadSettings();
      expect(client.usesDefaultServer, isFalse);
    });
  });

  test(
    'a custom server without a saved pin still requires verification',
    () async {
      final store = NativeStore(directory);
      store.settings = const AppSettings(
        serverAddress: 'https://example.com:8443',
      );
      await store.save();

      await client.start(dataDir: directory.path);

      expect(
        (await client.loadSettings()).serverAddress,
        store.settings.serverAddress,
      );
      expect(api.starts.single.server, isEmpty);
      expect(api.starts.single.key, isNull);
      expect(client.currentServerStatus.kind, ServerStatusKind.error);
      expect(client.currentServerStatus.errorCode, 'server_key_mismatch');
    },
  );

  test(
    'a controller configuration error cannot replace a connected service status',
    () async {
      api.service = true;
      final store = NativeStore(directory);
      store.settings = const AppSettings(
        serverAddress: 'https://example.com:8443',
      );
      await store.save();
      await client.start(dataDir: directory.path);
      await Future<void>.delayed(Duration.zero);
      expect(client.serviceMode, isTrue);
      expect(client.localDevice.id, 'service-device');
      expect(client.currentServerStatus.kind, ServerStatusKind.online);
      expect(api.starts.single.server, isEmpty);
      await expectLater(
        client.createConnectQr,
        throwsA(
          isA<KdError>().having((error) => error.code, 'code', 'unsupported'),
        ),
      );
    },
  );

  test(
    'an embedded address without an embedded pin still requires verification',
    () async {
      api.embeddedKey = '';

      await client.start(dataDir: directory.path);

      expect((await client.loadSettings()).serverAddress, api.embeddedServer);
      expect(api.starts.single.server, isEmpty);
      expect(client.currentServerStatus.errorCode, 'server_key_mismatch');
    },
  );

  test('an embedded pin cannot replace a conflicting saved pin', () async {
    final store = NativeStore(directory);
    store.settings = AppSettings(serverAddress: api.embeddedServer);
    store.pins[api.embeddedServer] = base64Encode(List.filled(32, 2));
    await store.save();
    final file = File('${directory.path}/desktop.json');
    final original = await file.readAsString();

    await expectLater(
      client.start(dataDir: directory.path),
      throwsA(
        isA<KdError>().having(
          (error) => error.code,
          'code',
          'server_key_mismatch',
        ),
      ),
    );

    expect(api.starts, isEmpty);
    expect(await file.readAsString(), original);
  });

  test(
    'discovery trusts the embedded key and rejects a different key',
    () async {
      await client.start(dataDir: directory.path);
      final probe = await client.probeServer(api.embeddedServer);
      expect(probe.isFirstUse, isFalse);
      expect(probe.isSelfSigned, isFalse);
      expect(probe.fingerprint, 'server-fingerprint');

      api.presentedSelfSignedTls = true;
      final boundProbe = await client.probeServer(api.embeddedServer);
      expect(boundProbe.isSelfSigned, isTrue);
      expect(boundProbe.isFirstUse, isFalse);
      api.presentedKey = base64Encode(List.filled(32, 2));
      await expectLater(
        client.probeServer(api.embeddedServer),
        throwsA(
          isA<KdError>().having(
            (error) => error.code,
            'code',
            'server_key_mismatch',
          ),
        ),
      );
    },
  );

  test('native saves and probes through the selected proxy after unlocking settings', () async {
    await client.start(dataDir: directory.path);
    final settings = await client.loadSettings();
    const proxy = ProxySettings(
      kind: ProxyKind.socks5,
      host: '::1',
      port: 1080,
      username: 'user@example.com',
      password: 'a:b',
    );
    final next = settings.copyWith(proxy: proxy);
    Matcher code(String code) => isA<KdError>().having((error) => error.code, 'code', code);
    api.settingsLocked = true;
    await expectLater(client.saveSettings(next), throwsA(code(KdErrorCode.settingsLocked)));
    api.settingsLocked = false;
    await expectLater(
      client.saveSettings(next.copyWith(proxy: proxy.copyWith(port: 0))),
      throwsA(code(KdErrorCode.invalidArgument)),
    );
    expect(api.starts.length, 1);
    expect(await File('${directory.path}/desktop.json').exists(), isFalse);

    api.startError = const rust.BridgeError(code: 'network', message: 'Proxy credentials rejected');
    await expectLater(client.saveSettings(next), throwsA(code(KdErrorCode.network)));
    expect(api.starts.length, 2);
    const url = 'socks5://user%40example.com:a%3Ab@[::1]:1080';
    expect(api.starts.last.proxy, url);
    expect(client.currentServerStatus.errorCode, KdErrorCode.network);
    final restored = NativeStore(directory);
    await restored.load();
    expect(restored.settings.proxy, proxy);
    await client.probeServer(api.embeddedServer);
    expect(api.probes.single.proxy, url);
  });

  test('native reports managed approval and rejects a change without applying it', () async {
    await client.start(dataDir: directory.path);
    final settings = await client.loadSettings();
    final next = settings.copyWith(approvalMode: ApprovalMode.alwaysConfirm);
    void publish(HostSecuritySettings security) {
      api.emit(
        'host_security',
        jsonEncode({
          'hostSecurity': security.toJson(),
          'hasSettingsPin': false,
          'settingsLocked': false,
        }),
      );
    }

    publish(const HostSecuritySettings(managed: {'approvalMode'}));
    await Future<void>.delayed(Duration.zero);
    expect(client.hostSecurity.managed, contains('approvalMode'));
    await expectLater(
      client.saveSettings(next),
      throwsA(isA<KdError>().having((error) => error.code, 'code', KdErrorCode.managed)),
    );
    expect(api.hostCalls.where((call) => call['kind'] == 'set_approval_mode'), isEmpty);
    await client.saveSettings(settings.copyWith(theme: ThemeSetting.dark));
    expect((await client.loadSettings()).approvalMode, settings.approvalMode);
    publish(const HostSecuritySettings());
    await Future<void>.delayed(Duration.zero);
    await client.saveSettings(next);
    expect(api.hostCalls.last['kind'], 'set_approval_mode');
  });

  test('native host security publishes the managed fraud warning value and restores it', () async {
    await client.start(dataDir: directory.path);

    Future<HostSecuritySettings> publish(Map<String, Object?> settings) {
      final change = client.hostSecurityChanges.first;
      api.emit(
        'host_security',
        jsonEncode({
          'hostSecurity': settings,
          'hasSettingsPin': false,
          'settingsLocked': false,
        }),
      );
      return change;
    }

    expect(client.hostSecurity.fraudWarnings, isTrue);
    final disabled = await publish({
      'fraudWarnings': false,
      'managed': ['fraudWarnings'],
    });
    expect(disabled.fraudWarnings, isFalse);
    expect(disabled.managed, contains('fraudWarnings'));
    expect(client.hostSecurity, disabled);
    final restored = await publish({});
    expect(restored.fraudWarnings, isTrue);
    expect(restored.managed, isNot(contains('fraudWarnings')));
  });

  test(
    'inbound refusals reach the host panel without becoming sessions or server errors',
    () async {
      await client.start(dataDir: directory.path);
      final status = client.currentServerStatus;
      final rejections = <HostRejection>[];
      final subscription = client.hostRejections.listen(rejections.add);
      addTearDown(subscription.cancel);
      final at = DateTime.utc(2026, 1, 1);
      api.emit('host_error', 'diagnostic');
      api.emit(
        'host_rejection',
        jsonEncode({
          'code': 'ip_not_allowed',
          'source_address': '192.0.2.25',
          'at_ms': at.millisecondsSinceEpoch,
        }),
      );
      api.emit(
        'host_rejection',
        jsonEncode({
          'code': 'ip_not_allowed',
          'source_address': null,
          'at_ms': at.millisecondsSinceEpoch,
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(rejections.map((event) => event.code), List.filled(2, HostRejectionCode.ipNotAllowed));
      expect(rejections.first.sourceAddress, '192.0.2.25');
      expect(rejections.last.sourceAddress, isNull);
      expect(rejections.first.at, at);
      expect(client.currentHostSessions, isEmpty);
      expect(client.currentServerStatus, status);
    },
  );

  test('host session ends normalize current codes and older service diagnostics', () async {
    await client.start(dataDir: directory.path);
    final ends = <HostSessionEnd>[];
    final subscription = client.hostSessionEnds.listen(ends.add);
    addTearDown(subscription.cancel);
    const reasons = {
      'Closed(Normal)': HostSessionEndReason.normal,
      'Closed(ProtocolError)': HostSessionEndReason.protocolError,
      'Closed(AuthFailed)': HostSessionEndReason.authFailed,
      'Closed(PermissionDenied)': HostSessionEndReason.permissionDenied,
      'Closed(IdleTimeout)': HostSessionEndReason.idleTimeout,
      'Closed(InternalError)': HostSessionEndReason.internalError,
      'Closed(DisconnectedByHost)': HostSessionEndReason.disconnectedByHost,
      'Closed(HostShutdown)': HostSessionEndReason.hostShutdown,
      'Closed(EndedByPolicy)': HostSessionEndReason.endedByPolicy,
      'Disconnected("transport detail")': HostSessionEndReason.network,
      'Closed(Unspecified)': HostSessionEndReason.unknown,
      '': HostSessionEndReason.unknown,
    };
    for (final entry in reasons.entries) {
      api.emit('host_ended', entry.key, sessionId: 'old');
      api.emit('host_ended', entry.value, sessionId: 'new');
    }
    await Future<void>.delayed(Duration.zero);
    expect(ends.map((end) => (end.sessionId, end.reason)), [
      for (final reason in reasons.values) ...[('old', reason), ('new', reason)],
    ]);
    expect(ends.map((end) => end.disconnectedBy), everyElement(isNull));
  });

  test('a host session ended by another controller names it', () async {
    await client.start(dataDir: directory.path);
    final ends = <HostSessionEnd>[];
    final subscription = client.hostSessionEnds.listen(ends.add);
    addTearDown(subscription.cancel);
    api.emit(
      'host_ended',
      '{"reason":"disconnected_by_participant","disconnected_by":"Phone"}',
      sessionId: 'a',
    );
    await Future<void>.delayed(Duration.zero);
    expect(ends.single.reason, HostSessionEndReason.disconnectedByParticipant);
    expect(ends.single.disconnectedBy, 'Phone');
  });
}
