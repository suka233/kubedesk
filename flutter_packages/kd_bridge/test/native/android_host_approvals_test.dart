import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const channel = MethodChannel('kubedesk/host_approval_notifications');
  late StreamController<IncomingRequest> incoming;
  late AndroidHostApprovals service;
  late List<MethodCall> calls;
  late bool permissionDenied;
  String? opened;

  void start(AppLifecycleState state) {
    binding.handleAppLifecycleStateChanged(state);
    incoming = StreamController<IncomingRequest>();
    calls = [];
    opened = null;
    permissionDenied = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'takeOpenedRequest') {
        final id = opened;
        opened = null;
        return id;
      }
      calls.add(call);
      if (permissionDenied && call.method == 'show') {
        throw PlatformException(code: 'permission_denied');
      }
      return null;
    });
    service = AndroidHostApprovals(incoming.stream);
  }

  Future<void> flush() => Future<void>.delayed(Duration.zero);

  tearDown(() async {
    await service.dispose();
    await incoming.close();
    messenger.setMockMethodCallHandler(channel, null);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  String shownId(MethodCall call) => (call.arguments as Map)['id'] as String;

  test('keeps requests in-app while visible and posts once when hidden', () async {
    start(AppLifecycleState.resumed);
    final request = _Request('Laptop');
    incoming.add(request);
    await flush();
    expect(service.currentRequest.value, same(request));
    expect(calls, isEmpty);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(calls, isEmpty);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await flush();
    expect(calls.single.method, 'show');
    expect(calls.single.arguments, {
      'id': shownId(calls.single),
      'name': 'Laptop',
      'expiresAtMs': request.expiresAt.millisecondsSinceEpoch,
    });

    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await flush();
    expect(calls.last.method, 'cancel');
    expect(calls.last.arguments, shownId(calls.first));
    expect(service.currentRequest.value, same(request));
  });

  for (final (label, close) in <(String, FutureOr<void> Function(_Request))>[
    ('approved', (request) => request.approve({Permission.view})),
    ('rejected', (request) => request.reject()),
    ('withdrawn', (request) => request.withdraw()),
  ]) {
    test('cancels a background notification after the request is $label', () async {
      start(AppLifecycleState.paused);
      final request = _Request('Laptop');
      incoming.add(request);
      await flush();
      expect(calls.single.method, 'show');
      await close(request);
      await flush();
      expect(calls.map((call) => call.method), ['show', 'cancel']);
      expect(calls.last.arguments, shownId(calls.first));
      expect(service.currentRequest.value, isNull);
    });
  }

  testWidgets('removes an expired request even before the close event arrives', (tester) async {
    start(AppLifecycleState.paused);
    final request = _Request('Laptop');
    incoming.add(request);
    await tester.pump();
    expect(service.currentRequest.value, same(request));
    await tester.pump(const Duration(seconds: 30));
    expect(calls.map((call) => call.method), ['show', 'cancel']);
    expect(service.currentRequest.value, isNull);
    request.withdraw();
    await tester.pump();
    expect(calls, hasLength(2));
  });

  test('retains an in-app request when the platform denies notifications', () async {
    start(AppLifecycleState.paused);
    permissionDenied = true;
    final request = _Request('');
    incoming.add(request);
    await flush();
    expect((calls.single.arguments as Map)['name'], request.controllerId);
    expect(service.currentRequest.value, same(request));
    request.withdraw();
    await flush();
    expect(service.currentRequest.value, isNull);
  });

  test('a notification tap selects only its still-pending request', () async {
    start(AppLifecycleState.paused);
    final first = _Request('Laptop');
    final second = _Request('Tablet');
    incoming
      ..add(first)
      ..add(second);
    await flush();
    expect(service.currentRequest.value, same(first));
    final secondId = shownId(calls.last);
    expect(secondId, isNot(shownId(calls.first)));

    Future<void> tap(String id) async {
      opened = id;
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(const MethodCall('opened')),
        null,
      );
    }

    await tap(secondId);
    expect(service.currentRequest.value, same(second));
    second.withdraw();
    await flush();
    expect(calls.last.arguments, secondId);
    expect(service.currentRequest.value, same(first));
    await tap(secondId);
    expect(service.currentRequest.value, same(first));
  });
}

class _Request implements IncomingRequest {
  _Request(this.controllerName);

  final _closed = Completer<void>();
  @override
  final String controllerName;
  @override
  String get controllerId => 'laptop-123';
  @override
  String get fingerprint => 'FINGERPRINT';
  @override
  String get sas => '12-AB';
  @override
  bool get firstContact => true;
  @override
  Set<Permission> get requestedPermissions => const {Permission.view};
  @override
  final expiresAt = DateTime.now().add(const Duration(seconds: 30));
  @override
  Future<void> get closed => _closed.future;

  @override
  Future<void> approve(Set<Permission> granted) async => _closed.complete();
  @override
  Future<void> reject() async => _closed.complete();
  void withdraw() => _closed.complete();
}
