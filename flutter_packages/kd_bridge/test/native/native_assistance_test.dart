import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/src/native/generated/api.dart' as rust;
import 'package:kd_bridge/src/native/native_assistance.dart';
import 'package:kd_bridge/src/native/native_collaboration.dart';
import 'package:kd_bridge/src/native/native_session.dart';
import 'package:kd_bridge/src/native/native_store.dart';

rust.NativeEvent event(
  String kind, {
  String text = '',
  List<String> permissions = const [],
  rust.SessionInfo? session,
  String sessionId = 'session-one',
}) => rust.NativeEvent(
  kind: kind,
  sessionId: sessionId,
  operationId: '',
  text: text,
  permissions: permissions,
  peerId: '',
  session: session,
);

rust.SessionInfo info({
  String id = 'session-one',
  String sas = 'first-sas',
  bool macShortcutMapping = true,
  bool remoteInputMethod = false,
}) => rust.SessionInfo(
  sessionId: id,
  peerId: 'device-one',
  peerName: 'Example device',
  sas: sas,
  textureId: 7,
  displays: const [
    rust.DisplayInfo(id: 1, name: 'Display', width: 320, height: 180, scale: 1, primary: true),
  ],
  inputAllowed: true,
  passwordSaved: false,
  cursorFollow: false,
  macShortcutMapping: macShortcutMapping,
  remoteInputMethod: remoteInputMethod,
  permissions: const ['view', 'input', 'audio', 'privacy', 'chat'],
  path: 'direct',
  workspaceCapabilities: const [],
);

Map<String, Object?> state({
  bool audio = false,
  bool privacy = false,
  bool blockInput = false,
  bool waiting = false,
  String? recording,
  bool required = false,
}) => {
  'audio_enabled': audio,
  'volume': 0.25,
  'privacy_enabled': privacy,
  'privacy_blocks_input': blockInput,
  'recording_path': recording,
  'recording_required': required,
  'waiting_restart': waiting,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('confirmed restart forwards the displayed count to native reconnect', () async {
    final calls = <Map<String, dynamic>>[];
    final session = NativeRemoteSession(
      info(),
      viewOnly: false,
      keyboardMode: KeyboardMode.mapped,
      assistanceCall: ({required sessionId, required payload}) async {
        calls.add(jsonDecode(payload) as Map<String, dynamic>);
      },
    );
    addTearDown(session.disposeStreams);
    await session.collaboration!.confirmPowerAction(
      const CollaborationPowerConfirmation(RemotePowerAction.restart, 2),
      reconnect: true,
    );
    expect(calls.single, {
      'kind': 'restart',
      'reconnect': true,
      'expected_other_participants': 2,
    });
  });

  test(
    'native collaboration separates real motion from the roster and clears stale samples',
    () async {
      final session = NativeRemoteSession(
        info(),
        viewOnly: false,
        keyboardMode: KeyboardMode.mapped,
      );
      addTearDown(session.disposeStreams);
      final collaboration = session.collaboration!;
      final snapshots = <CollaborationState>[];
      final motion = <CollaborationPoint?>[];
      final roster = collaboration.changes.listen(snapshots.add);
      final cursor = collaboration.holderPositions.listen(motion.add);
      addTearDown(roster.cancel);
      addTearDown(cursor.cancel);
      void state(int holder, int display) {
        session.handleEvent(
          event(
            'collaboration_state',
            text: jsonEncode({
              'self_id': 1,
              'holder_id': holder,
              'holder_display_id': display,
              'mode': 1,
              'requesting_ids': [],
              'participants': [
                {
                  'id': 1,
                  'display_name': 'Viewer',
                  'platform': 1,
                  'color': 0,
                  'kind': 0,
                  'can_input': true,
                  'speaking': false,
                  'in_voice': true,
                  'voice_muted': true,
                  'voice_muted_by_host': true,
                },
              ],
            }),
          ),
        );
      }

      void realCursor(int holder, int display, double x) {
        session.handleEvent(
          event(
            'collaboration_holder_position',
            text: jsonEncode({
              'participant_id': holder,
              'point': {'display_id': display, 'x': x, 'y': 0.5},
            }),
          ),
        );
      }

      state(2, 3);
      realCursor(2, 3, 0.2);
      realCursor(2, 3, 0.4);
      await Future<void>.delayed(Duration.zero);
      expect(snapshots.single.followTargetDisplayId, 3);
      expect(snapshots.single.participants.single.voiceMutedByHost, isTrue);
      expect(motion.map((point) => point?.x), [0.2, 0.4]);
      expect(collaboration.holderPosition?.x, 0.4);
      state(2, 4);
      realCursor(2, 3, 0.7);
      realCursor(2, 4, 0.5);
      await Future<void>.delayed(Duration.zero);
      expect(snapshots.last.followTargetDisplayId, 4);
      expect(motion.map((point) => point?.x), [0.2, 0.4, null, 0.5]);
    },
  );

  test('native collaboration tells what others use and ends their sessions', () async {
    final calls = <Map<String, dynamic>>[];
    final collaboration = NativeSessionCollaboration((request) async {
      calls.add(request);
      return '';
    }, (_) async {});
    Map<String, Object?> person(int id, [Map<String, Object?> use = const {}]) => {
      'id': id,
      'display_name': 'Person $id',
      'platform': 1,
      'color': 0,
      'kind': 0,
      'can_input': true,
      'speaking': false,
      ...use,
    };
    void state(Map<String, Object?> other, [Map<String, Object?> grant = const {}]) =>
        collaboration.receive(
          'collaboration_state',
          jsonEncode({
            'self_id': 1,
            'mode': 0,
            'requesting_ids': [],
            'participants': [person(1), other],
            ...grant,
          }),
        );

    // A host without this ability says nothing about it.
    state(person(2));
    expect(collaboration.state.disconnectSupported, isFalse);
    expect(collaboration.state.canDisconnectOthers, isFalse);
    expect(collaboration.state.participants.last.remoteApps, isEmpty);

    state(person(2), {'can_disconnect': false});
    expect(collaboration.state.disconnectSupported, isTrue);
    expect(collaboration.state.canDisconnectOthers, isFalse);

    state(
      person(2, {
        'app_views': ['Browser', 'Mail'],
        'window_match': true,
      }),
      {'can_disconnect': true},
    );
    expect(collaboration.state.canDisconnectOthers, isTrue);
    expect(collaboration.state.participants.last.remoteApps, ['Browser', 'Mail']);
    expect(collaboration.state.participants.last.matchingWindow, isTrue);

    await collaboration.disconnectParticipant(2);
    expect(calls.single, {'kind': 'collaboration_disconnect', 'participant_id': 2});
  });

  test(
    'session assistance uses native acknowledgement, maps grants and preserves its identity',
    () async {
      final calls = <Map<String, dynamic>>[];
      final restart = Completer<void>();
      final session = NativeRemoteSession(
        info(),
        viewOnly: false,
        keyboardMode: KeyboardMode.mapped,
        assistanceCall: ({required sessionId, required payload}) async {
          expect(sessionId, 'session-one');
          final call = jsonDecode(payload) as Map<String, dynamic>;
          calls.add(call);
          if (call['kind'] == 'restart') await restart.future;
        },
      );
      addTearDown(session.disposeStreams);
      final changes = <AssistanceState>[];
      final grants = <Set<SessionPermission>>[];
      final a = session.assistanceChanges.listen(changes.add);
      final p = session.permissionChanges.listen(grants.add);
      addTearDown(a.cancel);
      addTearDown(p.cancel);
      expect(session, isA<SessionAssistance>());
      await session.setAudio(enabled: true, volume: 0.25);
      expect(session.assistanceState.audioEnabled, isFalse);
      session.handleEvent(
        event('assistance', text: jsonEncode(state(audio: true, privacy: true, blockInput: true))),
      );
      expect(session.assistanceState.privacyBlocksInput, isTrue);
      await session.setPrivacy(enabled: true, blockLocalInput: true);
      await session.startRecording('recordings/example.kdvr');
      session.handleEvent(
        event(
          'assistance',
          text: jsonEncode(
            state(audio: true, recording: 'recordings/example.kdvr', required: true),
          ),
        ),
      );
      expect(session.assistanceState.recordingPath, 'recordings/example.kdvr');
      expect(session.assistanceState.recordingRequired, isTrue);
      await session.stopRecording();
      session.handleEvent(event('session_permissions', permissions: ['view', 'clipboardRead']));
      expect(session.grantedPermissions, {SessionPermission.view, SessionPermission.clipboardRead});
      expect(() => session.grantedPermissions.add(SessionPermission.input), throwsUnsupportedError);
      expect(session.inputMethodMode, InputMethodMode.local);
      expect(session.macShortcutMapping, isTrue);
      final original = session;
      final pending = session.power(RemotePowerAction.restart, reconnect: true);
      session.handleEvent(event('assistance', text: jsonEncode(state(waiting: true))));
      session.handleEvent(event('reconnecting'));
      expect(session.assistanceState.waitingRestart, isTrue);
      expect(session.currentState.kind, SessionStateKind.connecting);
      expect(session.textureId, 7);
      session.handleEvent(event('reconnect_approval'));
      expect(session.currentState.kind, SessionStateKind.waitingApproval);
      session.handleEvent(event('assistance', text: jsonEncode(state())));
      session.handleEvent(
        event(
          'reconnected',
          session: info(
            id: 'new-core-id',
            sas: 'new-sas',
            macShortcutMapping: false,
            remoteInputMethod: true,
          ),
        ),
      );
      restart.complete();
      await pending;
      expect(identical(session, original), isTrue);
      expect(session.sessionId, 'session-one');
      expect(session.sas, 'new-sas');
      expect(session.textureId, 7);
      expect(session.currentState.kind, SessionStateKind.connected);
      expect(session.inputMethodMode, InputMethodMode.remote);
      expect(session.macShortcutMapping, isFalse);
      expect(session.assistanceState.waitingRestart, isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(changes.any((value) => value.waitingRestart), isTrue);
      expect(grants.first, {SessionPermission.view, SessionPermission.clipboardRead});
      expect(calls[0], {'kind': 'audio', 'enabled': true, 'volume': 0.25});
      expect(calls[1]['block_input'], isTrue);
      expect(calls.last, {'kind': 'restart', 'reconnect': true});
      session.handleEvent(event('closed', text: 'timeout'));
      expect(session.currentState.closeReason, 'timeout');
      expect(session.assistanceState.waitingRestart, isFalse);
      expect(session.textureId, isNull);
    },
  );

  test('session bridge exceptions preserve stable error codes', () async {
    for (final code in ['unsupported', 'permission_denied', 'timeout', 'closed', 'network']) {
      final session = NativeRemoteSession(
        info(),
        viewOnly: false,
        keyboardMode: KeyboardMode.mapped,
        assistanceCall: ({required sessionId, required payload}) async {
          throw rust.BridgeError(code: code, message: 'Native failure');
        },
      );
      await expectLater(
        session.setPrivacy(enabled: true),
        throwsA(
          isA<KdError>()
              .having((error) => error.code, 'code', code)
              .having((error) => error.message, 'message', 'Native failure'),
        ),
      );
      expect(session.assistanceState.privacyEnabled, isFalse);
      await session.disposeStreams();
    }
  });

  test(
    'agent preferences persist, confirmations answer once and pause follows core events',
    () async {
      final directory = await Directory.systemTemp.createTemp('native-agent-');
      addTearDown(() => directory.delete(recursive: true));
      final store = NativeStore(directory);
      await store.load();
      final calls = <Map<String, dynamic>>[];
      final adapter = NativeClientAssistance(
        store: store,
        call: (payload) async {
          calls.add(jsonDecode(payload) as Map<String, dynamic>);
          return 'null';
        },
        connect: (_) async => throw StateError('Unused connection'),
      );
      addTearDown(adapter.dispose);
      expect(adapter.agentEnabled, isFalse);
      final confirmations = <AgentConfirmation>[];
      final paused = <bool>[];
      final c = adapter.agentConfirmations.listen(confirmations.add);
      final p = adapter.agentPausedChanges.listen(paused.add);
      addTearDown(c.cancel);
      addTearDown(p.cancel);
      await Future.wait([adapter.setAgentEnabled(true), adapter.setLanDiscovery(true)]);
      final restored = NativeStore(directory);
      await restored.load();
      expect(restored.agentEnabled, isTrue);
      expect(restored.lanDiscovery, isTrue);
      adapter.receive(
        event(
          'agent_confirmation',
          text: jsonEncode({
            'id': 'agent-1-1',
            'peer_name': 'Controller',
            'method': 'exec',
            'summary': '{"argv":["example"]}',
            'requested_at_ms': 1700000000000,
            'expires_at_ms': 1700000045000,
          }),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(confirmations.single.peerName, 'Controller');
      expect(confirmations.single.method, 'exec');
      expect(
        confirmations.single.expiresAt!.difference(confirmations.single.requestedAt),
        const Duration(seconds: 45),
      );
      final answering = adapter.answerAgentConfirmation('agent-1-1', allow: false);
      await expectLater(
        adapter.answerAgentConfirmation('agent-1-1', allow: true),
        throwsA(isA<KdError>().having((error) => error.code, 'code', 'timeout')),
      );
      await answering;
      expect(calls.where((call) => call['kind'] == 'agent_answer').single['allow'], isFalse);
      adapter.receive(event('agent_paused', text: 'true'));
      expect(adapter.agentPaused, isTrue);
      await adapter.setAgentEnabled(false);
      expect(adapter.agentEnabled, isFalse);
      expect(adapter.agentPaused, isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(paused, [true, false]);
      final disabled = NativeStore(directory);
      await disabled.load();
      expect(disabled.agentEnabled, isFalse);
      expect(disabled.lanDiscovery, isTrue);
    },
  );

  test(
    'client maps LAN discovery, exact host grants, guest scopes and missing MAC errors',
    () async {
      final directory = await Directory.systemTemp.createTemp('native-lan-');
      addTearDown(() => directory.delete(recursive: true));
      final calls = <Map<String, dynamic>>[];
      final connects = <Map<String, Object?>>[];
      final session = NativeRemoteSession(
        info(),
        viewOnly: false,
        keyboardMode: KeyboardMode.mapped,
      );
      addTearDown(session.disposeStreams);
      final adapter = NativeClientAssistance(
        store: NativeStore(directory),
        call: (payload) async {
          final call = jsonDecode(payload) as Map<String, dynamic>;
          calls.add(call);
          if (call['kind'] == 'discover_lan') {
            return jsonEncode([
              {
                'id': 'device-one',
                'name': 'Device',
                'fingerprint': 'untrusted-hint',
                'addresses': ['127.0.0.1:23456'],
              },
            ]);
          }
          if (call['kind'] == 'guest_create') {
            return jsonEncode({
              'url': 'https://example.com:8443/g/Example-Code_123',
              'expires_at': '2026-11-17T20:00:00Z',
              'permissions': ['view', 'chat'],
            });
          }
          if (call['kind'] == 'wake') {
            throw const rust.BridgeError(code: 'not_found', message: 'Missing MAC');
          }
          return 'null';
        },
        connect: (request) async {
          connects.add(request);
          return session;
        },
      );
      addTearDown(adapter.dispose);
      final device = (await adapter.discoverLan()).single;
      expect(device.fingerprint, 'untrusted-hint');
      expect(
        await adapter.connectLan(
          device,
          password: 'example-password',
          viewOnly: true,
          acceptNewPeerKey: true,
        ),
        same(session),
      );
      expect(connects.single['password'], 'example-password');
      expect(connects.single['view_only'], isTrue);
      expect(connects.single['accept_new_peer_key'], isTrue);
      expect((connects.single['device']! as Map<String, Object?>)['addresses'], [
        '127.0.0.1:23456',
      ]);
      await adapter.setHostPermissions('host-one', {
        SessionPermission.view,
        SessionPermission.fileRead,
      });
      expect(calls.last['permissions'], ['view', 'fileRead']);
      final share = await adapter.createGuestShare(
        permissions: {SessionPermission.view, SessionPermission.chat},
      );
      const link = 'https://example.com:8443/g/Example-Code_123';
      expect(share.url, link);
      expect(GuestShare.looksLikeLink(' $link '), isTrue);
      expect(GuestShare.looksLikeLink('kubedesk://guest?id=device-one'), isTrue);
      expect(GuestShare.looksLikeLink('https://example.com/other'), isFalse);
      expect(GuestShare.looksLikeLink('device-one'), isFalse);
      expect(share.permissions, {SessionPermission.view, SessionPermission.chat});
      expect(calls.last['ttl_seconds'], 300);
      expect(
        await adapter.connectGuest(share.url, password: 'guest-password', acceptNewPeerKey: true),
        same(session),
      );
      expect(connects.last['kind'], 'connect_guest');
      expect(connects.last['url'], link);
      expect(connects.last['password'], 'guest-password');
      expect(connects.last['accept_new_peer_key'], isTrue);
      expect(calls.every((call) => !call.containsKey('token')), isTrue);
      await expectLater(
        adapter.wake('device-one'),
        throwsA(isA<KdError>().having((error) => error.code, 'code', 'not_found')),
      );
      final signedOut = NativeClientAssistance(
        store: NativeStore(directory),
        call: (_) async =>
            throw const rust.BridgeError(code: 'not_signed_in', message: 'Sign in first'),
        connect: (_) async => session,
      );
      addTearDown(signedOut.dispose);
      await expectLater(
        signedOut.createGuestShare(permissions: {SessionPermission.view}),
        throwsA(isA<KdError>().having((error) => error.code, 'code', 'not_signed_in')),
      );
    },
  );
  test('fine-grained host grants retain the approved ceiling across live updates', () {
    final initial = nativeHostStarted(
      event(
        'host_started',
        permissions: ['view', 'input'],
        text: jsonEncode({
          'peer_name': 'Controller',
          'session_permissions': ['view', 'input', 'privacy', 'chat'],
          'max_permissions': ['view', 'input', 'privacy', 'chat'],
        }),
      ),
    );
    expect(initial.directRoute, isNull);
    expect(initial.bytesSent, 0);
    expect(initial.bytesReceived, 0);
    expect(initial.sessionPermissions, {
      SessionPermission.view,
      SessionPermission.input,
      SessionPermission.privacy,
      SessionPermission.chat,
    });
    final narrowed = nativeHostUpdated(
      event(
        'host_permissions',
        permissions: ['view'],
        text: jsonEncode({
          'session_permissions': ['view', 'chat'],
          'path': 'direct',
          'direct_route': 'internet',
          'bytes_sent': 200,
          'bytes_received': 40,
        }),
      ),
      initial,
    );
    expect(narrowed.sessionPermissions, {SessionPermission.view, SessionPermission.chat});
    expect(narrowed.maxPermissions, initial.maxPermissions);
    expect(narrowed.controllerName, 'Controller');
    expect(narrowed.directRoute, DirectRoute.internet);
    expect(narrowed.bytesSent, 200);
    expect(narrowed.bytesReceived, 40);
    expect(() => narrowed.maxPermissions.add(SessionPermission.audio), throwsUnsupportedError);
  });

  test('core closure IDs, audit outcomes and persisted LAN choices remain observable', () async {
    final directory = await Directory.systemTemp.createTemp('native-events-');
    addTearDown(() => directory.delete(recursive: true));
    final store = NativeStore(directory)..lanDiscovery = true;
    final adapter = NativeClientAssistance(
      store: store,
      call: (_) async => 'null',
      connect: (_) async => throw StateError('Unused'),
    );
    addTearDown(adapter.dispose);
    final closed = <String>[];
    final lan = <bool>[];
    final activities = <List<AgentActivity>>[];
    final subscriptions = [
      adapter.agentConfirmationsClosed.listen(closed.add),
      adapter.lanDiscoveryChanges.listen(lan.add),
      adapter.agentActivity.listen(activities.add),
    ];
    addTearDown(() async {
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
    });
    expect(adapter.lanDiscoveryEnabled, isTrue);
    await adapter.setLanDiscovery(false);
    expect(adapter.lanDiscoveryEnabled, isFalse);
    final restored = NativeStore(directory);
    await restored.load();
    expect(restored.lanDiscovery, isFalse);
    for (var index = 0; index < 3; index++) {
      adapter.receive(
        event(
          'agent_confirmation',
          text: jsonEncode({
            'id': 'pending-$index',
            'peer_name': 'Controller',
            'method': 'exec',
            'summary': '{}',
            'requested_at_ms': 1700000000000,
            'expires_at_ms': 1700000045000,
          }),
        ),
      );
    }
    adapter.receive(event('agent_confirmation_closed', text: 'pending-0'));
    adapter.receive(event('agent_stopped'));
    await expectLater(
      adapter.answerAgentConfirmation('pending-1', allow: true),
      throwsA(isA<KdError>().having((error) => error.code, 'code', 'timeout')),
    );
    for (var index = 0; index < 55; index++) {
      adapter.receive(
        event(
          'agent_activity',
          text: jsonEncode({
            'peer_name': 'Controller',
            'method': 'method-$index',
            'allowed': index.isEven,
            'at_ms': 1700000000000 + index,
          }),
        ),
      );
    }
    await Future<void>.delayed(Duration.zero);
    expect(lan, [false]);
    expect(closed, ['pending-0', 'pending-1', 'pending-2']);
    expect(adapter.currentAgentActivity.length, 50);
    expect(adapter.currentAgentActivity.first.method, 'method-54');
    expect(adapter.currentAgentActivity.last.method, 'method-5');
    expect(adapter.currentAgentActivity[1].allowed, isFalse);
    expect(adapter.currentAgentActivity.first.at.millisecondsSinceEpoch, 1700000000054);
    expect(activities.first.length, 1);
    expect(activities.last.length, 50);
    expect(() => adapter.currentAgentActivity.clear(), throwsUnsupportedError);
  });
  test('a core timeout still closes a prompt while its local answer is in flight', () async {
    final directory = await Directory.systemTemp.createTemp('native-deadline-');
    addTearDown(() => directory.delete(recursive: true));
    late NativeClientAssistance adapter;
    adapter = NativeClientAssistance(
      store: NativeStore(directory),
      call: (_) async {
        adapter.receive(event('agent_confirmation_closed', text: 'late-answer'));
        throw const rust.BridgeError(code: 'timeout', message: 'Confirmation expired');
      },
      connect: (_) async => throw StateError('Unused'),
    );
    addTearDown(adapter.dispose);
    final closed = <String>[];
    final subscription = adapter.agentConfirmationsClosed.listen(closed.add);
    addTearDown(subscription.cancel);
    adapter.receive(
      event(
        'agent_confirmation',
        text: jsonEncode({
          'id': 'late-answer',
          'peer_name': 'Controller',
          'method': 'exec',
          'summary': '{}',
          'requested_at_ms': 1700000000000,
          'expires_at_ms': 1700000045000,
        }),
      ),
    );
    await expectLater(
      adapter.answerAgentConfirmation('late-answer', allow: true),
      throwsA(isA<KdError>().having((value) => value.code, 'code', 'timeout')),
    );
    await Future<void>.delayed(Duration.zero);
    expect(closed, ['late-answer']);
  });
}
