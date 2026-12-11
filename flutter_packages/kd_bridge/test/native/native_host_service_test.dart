import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/src/native/native_maintenance.dart';
import 'package:kd_bridge/src/native/native_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('macOS background service', () {
    const channel = MethodChannel('kubedesk/maintenance');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late NativeDesktopMaintenance maintenance;
    late List<String> calls;
    late ({String address, String pin}) server;
    late String registration;
    late bool agentEnabled;
    PlatformException? registrationError;
    String? enableError;
    bool failCleanup = false;

    setUp(() async {
      calls = [];
      server = (address: 'https://example.com', pin: 'example-key');
      registration = 'enabled';
      agentEnabled = false;
      registrationError = null;
      enableError = null;
      failCleanup = false;

      final directory = await Directory.systemTemp.createTemp('kd-agent-');
      addTearDown(() => directory.delete(recursive: true));
      final agent = await Directory('${directory.path}/agent').create();
      final listener = await ServerSocket.bind(
        InternetAddress('${agent.path}/control.sock', type: InternetAddressType.unix),
        0,
      );
      addTearDown(listener.close);
      listener.listen((socket) async {
        try {
          final line = await socket
              .cast<List<int>>()
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .first;
          final request = jsonDecode(line) as Map<String, dynamic>;
          final method = request['method'] as String;
          if (method != 'status') calls.add(method);
          if (method == 'enable' && enableError != null) {
            socket.writeln(jsonEncode({'ok': false, 'error': enableError}));
          } else {
            if (method == 'enable') agentEnabled = true;
            if (method == 'disable') agentEnabled = false;
            socket.writeln(
              jsonEncode({
                'ok': true,
                'state': {'enabled': agentEnabled, 'sharedHostState': true},
              }),
            );
          }
          await socket.flush();
        } finally {
          socket.destroy();
        }
      });

      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'registerService':
            if (registrationError case final error?) throw error;
            return {'status': registration};
          case 'unregisterService':
            if (failCleanup) throw PlatformException(code: 'cleanup');
            return {'status': 'notRegistered'};
          case 'openLoginSettings':
            return null;
          default:
            fail('Unexpected maintenance call ${call.method}');
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      maintenance = NativeDesktopMaintenance(
        dataDir: directory.path,
        store: NativeStore(directory),
        activeSessions: () => 0,
        server: () => server,
        proxy: () => null,
        hostDevice: () => throw StateError('Unexpected host request'),
        hasFixedPassword: () => true,
        setFixedPassword: (_) async {},
        beginHostHandoff: () async => calls.add('beginHandoff'),
        finishHostHandoff: () async {
          calls.add('finishHandoff');
          if (failCleanup) throw const KdError('cleanup');
        },
        prepareToExit: () async {},
      );
      addTearDown(maintenance.dispose);
    });

    test('enables the Agent after registration and disables it before unregistering', () async {
      expect(
        (await maintenance.setHostServiceEnabled(true)).status,
        HostServiceChangeStatus.enabled,
      );
      expect(agentEnabled, isTrue);
      expect(calls, ['configure', 'beginHandoff', 'registerService', 'enable', 'finishHandoff']);

      calls.clear();
      expect(
        (await maintenance.setHostServiceEnabled(false)).status,
        HostServiceChangeStatus.disabled,
      );
      expect(agentEnabled, isFalse);
      expect(calls, ['disable', 'unregisterService', 'finishHandoff']);
    });

    test('keeps registration for approval and enables the Agent on retry', () async {
      registration = 'requiresApproval';
      final result = await maintenance.setHostServiceEnabled(true);
      expect(result.status, HostServiceChangeStatus.requiresApproval);
      expect(agentEnabled, isFalse);
      expect(calls, ['configure', 'beginHandoff', 'registerService', 'finishHandoff']);
      await result.openLoginSettings!();
      expect(calls.last, 'openLoginSettings');

      registration = 'enabled';
      expect(
        (await maintenance.setHostServiceEnabled(true)).status,
        HostServiceChangeStatus.enabled,
      );
      expect(agentEnabled, isTrue);
    });

    test('asks for a trusted server before configuring or registering', () async {
      server = (address: server.address, pin: '');
      final result = await maintenance.setHostServiceEnabled(true);
      expect(result.status, HostServiceChangeStatus.requiresTrustedServer);
      expect(calls, isEmpty);
      expect(agentEnabled, isFalse);
    });

    test('preserves registration error details when finishing handoff also fails', () async {
      registrationError = PlatformException(
        code: 'agent',
        message: 'Operation could not be completed',
        details: {'domain': 'ExampleService', 'code': 42},
      );
      failCleanup = true;
      final result = await maintenance.setHostServiceEnabled(true);
      expect(result.status, HostServiceChangeStatus.failed);
      final error = result.error as PlatformException;
      expect(error.code, registrationError!.code);
      expect(error.message, registrationError!.message);
      expect(error.details, registrationError!.details);
      expect(calls, ['configure', 'beginHandoff', 'registerService', 'finishHandoff']);
      expect(agentEnabled, isFalse);
    });

    test('reports a registration that still returns notFound as failed', () async {
      registration = 'notFound';
      final result = await maintenance.setHostServiceEnabled(true);
      expect(result.status, HostServiceChangeStatus.failed);
      expect(result.error.toString(), contains('notFound'));
      expect(agentEnabled, isFalse);
    });

    test('attempts to unregister after the Agent rejects enable and keeps that error', () async {
      enableError = 'Could not save Agent configuration';
      failCleanup = true;
      final result = await maintenance.setHostServiceEnabled(true);
      expect(result.status, HostServiceChangeStatus.failed);
      expect((result.error as KdError).message, enableError);
      expect(calls, [
        'configure',
        'beginHandoff',
        'registerService',
        'enable',
        'unregisterService',
        'finishHandoff',
      ]);
      expect(agentEnabled, isFalse);
    });
  }, skip: !Platform.isMacOS && !Platform.isLinux);
}
