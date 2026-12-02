import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_bridge/native.dart';
import 'package:kubedesk_mobile/features/host/host_approval_watcher.dart';
import 'package:kubedesk_mobile/shell/kd_app.dart';

import '../../support/harness.dart';

const _page = ValueKey('host-approval-page');
const _allow = ValueKey('host-allow');
const _reject = ValueKey('host-reject');
const _channel = MethodChannel('kubedesk/host_approval_notifications');

Future<MockKubeDeskClient> _pump(
  WidgetTester tester,
  ValueListenable<IncomingRequest?>? requests, {
  Size size = kPhone,
}) => pumpMobileApp(
  tester,
  HostApprovalWatcher(
    requests: requests,
    child: const Scaffold(body: Center(child: Text('home'))),
  ),
  size: size,
);

MockIncomingRequest _request(MockKubeDeskClient client, {bool firstContact = true, String? name}) =>
    client.simulateIncomingRequest(
      controllerName: name,
      requireApproval: true,
      firstContact: firstContact,
    );

/// The phone's data layer for pending approvals, as the app wires it, fed by [incoming].
class _Phone {
  _Phone(this.tester) {
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'takeOpenedRequest') {
        final id = opened;
        opened = null;
        return id;
      }
      calls.add(call);
      return null;
    });
    approvals = AndroidHostApprovals(incoming.stream);
  }

  /// Lets go of the data layer (and its timers) before the test ends.
  Future<void> close() async {
    await approvals.dispose();
    await incoming.close();
    messenger.setMockMethodCallHandler(_channel, null);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  final WidgetTester tester;
  final incoming = StreamController<IncomingRequest>.broadcast();
  late final AndroidHostApprovals approvals;
  final calls = <MethodCall>[];
  String? opened;

  TestDefaultBinaryMessenger get messenger => tester.binding.defaultBinaryMessenger;

  /// Delivers [request] and lets the data layer take it.
  Future<void> deliver(IncomingRequest request) async {
    incoming.add(request);
    await tester.pump();
    await tester.pump();
  }

  /// The system tells the app that a notification was tapped.
  Future<void> tapNotification(String id) async {
    opened = id;
    await messenger.handlePlatformMessage(
      _channel.name,
      _channel.codec.encodeMethodCall(const MethodCall('opened')),
      (_) {},
    );
    await tester.pump();
    await tester.pump();
  }

  void background() {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  }

  void foreground() {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  String notifiedId(int index) =>
      (calls.where((c) => c.method == 'show').toList()[index].arguments as Map)['id'] as String;
}

/// A test with the phone's data layer, which is let go of at the end whatever happens.
void _phoneTest(String name, Future<void> Function(WidgetTester tester, _Phone phone) body) {
  testWidgets(name, (tester) async {
    final phone = _Phone(tester);
    try {
      await body(tester, phone);
    } finally {
      await tester.runAsync(phone.close);
    }
  });
}

void main() {
  group('with a request to answer', () {
    testWidgets('does nothing when there is nothing to watch', (tester) async {
      await _pump(tester, null);
      expect(find.text('home'), findsOneWidget);
      expect(find.byKey(_page), findsNothing);
    });

    testWidgets('does nothing while there is no request', (tester) async {
      await _pump(tester, ValueNotifier<IncomingRequest?>(null));
      expect(find.byKey(_page), findsNothing);
    });

    testWidgets('takes the whole screen when a request comes, and gives it back when it is over', (
      tester,
    ) async {
      final current = ValueNotifier<IncomingRequest?>(null);
      final client = await _pump(tester, current);
      final request = _request(client);

      current.value = request;
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsOneWidget);
      expect(find.text('Remote Laptop wants to control this phone'), findsOneWidget);
      expect(find.byKey(const ValueKey('host-scam-warning')), findsOneWidget);

      request.simulateWithdrawal();
      current.value = null;
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsNothing);
      expect(find.text('home'), findsOneWidget);
    });

    testWidgets('a request that is already waiting when the app opens is shown at once', (
      tester,
    ) async {
      final client = await pumpMobileApp(tester, const SizedBox.shrink());
      final current = ValueNotifier<IncomingRequest?>(_request(client));
      await tester.pumpWidget(
        KdApp(
          home: HostApprovalWatcher(
            requests: current,
            child: const Scaffold(body: Text('home')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsOneWidget);
    });

    testWidgets('Allow lets the controller in and the page goes', (tester) async {
      final current = ValueNotifier<IncomingRequest?>(null);
      final client = await _pump(tester, current);
      final request = _request(client, firstContact: false);
      current.value = request;
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(_allow));
      await tester.pumpAndSettle();
      expect(request.approved, isTrue);
      expect(find.byKey(_page), findsNothing);
    });

    testWidgets('Reject turns the controller away and the page goes', (tester) async {
      final current = ValueNotifier<IncomingRequest?>(null);
      final client = await _pump(tester, current);
      final request = _request(client);
      current.value = request;
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(_reject));
      await tester.pumpAndSettle();
      expect(request.approved, isFalse);
      expect(find.byKey(_page), findsNothing);
    });

    testWidgets('does not show the same request again after it was answered', (tester) async {
      final current = ValueNotifier<IncomingRequest?>(null);
      final client = await _pump(tester, current);
      final request = _request(client, firstContact: false);
      current.value = request;
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(_reject));
      await tester.pumpAndSettle();
      // The data layer may still name it for a moment: coming back to the app must not bring
      // it up again.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsNothing);
    });

    testWidgets('lands on top of a page that is open', (tester) async {
      final current = ValueNotifier<IncomingRequest?>(null);
      final navigator = GlobalKey<NavigatorState>();
      final client = await pumpMobileApp(
        tester,
        HostApprovalWatcher(
          requests: current,
          child: const Scaffold(body: Text('home')),
        ),
        navigatorKey: navigator,
      );
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('settings'))),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('settings'), findsOneWidget);

      final request = _request(client);
      current.value = request;
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsOneWidget);

      await tester.tap(find.byKey(_reject));
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsNothing);
      expect(find.text('settings'), findsOneWidget, reason: 'the page under it is still there');
    });

    testWidgets('comes back when something else takes the page away before it is answered', (
      tester,
    ) async {
      final current = ValueNotifier<IncomingRequest?>(null);
      final navigator = GlobalKey<NavigatorState>();
      final client = await pumpMobileApp(
        tester,
        HostApprovalWatcher(
          requests: current,
          child: const Scaffold(body: Text('home')),
        ),
        navigatorKey: navigator,
      );
      final request = _request(client);
      current.value = request;
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsOneWidget);

      navigator.currentState!.popUntil((route) => route.isFirst);
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsOneWidget, reason: 'the request is still unanswered');
      expect(request.approved, isNull);
    });
  });

  group('with the phone\'s own pending approvals', () {
    _phoneTest('a request that arrives in the app is shown; withdrawn, it goes', (
      tester,
      phone,
    ) async {
      final client = await _pump(tester, phone.approvals.currentRequest);
      final request = _request(client);
      await phone.deliver(request);
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsOneWidget);

      request.simulateWithdrawal();
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsNothing);
    });

    _phoneTest('a request that runs out goes, whoever is looking', (tester, phone) async {
      final client = await _pump(tester, phone.approvals.currentRequest);
      await phone.deliver(_request(client));
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsOneWidget);

      await tester.pump(const Duration(seconds: 31));
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsNothing);
    });

    _phoneTest('a request that came while the app was away is there when it comes back', (
      tester,
      phone,
    ) async {
      final client = await _pump(tester, phone.approvals.currentRequest);
      phone.background();
      await tester.pump();
      final request = _request(client);
      await phone.deliver(request);
      expect(phone.calls.where((c) => c.method == 'show'), hasLength(1));

      phone.foreground();
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsOneWidget);
      expect(find.text('Remote Laptop wants to control this phone'), findsOneWidget);
      expect(phone.calls.where((c) => c.method == 'cancel'), hasLength(1));
    });

    _phoneTest('the page that was open stays open through a trip to the background', (
      tester,
      phone,
    ) async {
      final client = await _pump(tester, phone.approvals.currentRequest);
      await phone.deliver(_request(client));
      await tester.pumpAndSettle();

      phone.background();
      await tester.pump();
      phone.foreground();
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsOneWidget);
      // Still locked: the warning was not read while the app was away.
      expect(tester.widget<FilledButton>(find.byKey(_allow)).enabled, isFalse);
    });

    _phoneTest('tapping the notification of the other request shows that one', (
      tester,
      phone,
    ) async {
      final client = await _pump(tester, phone.approvals.currentRequest);
      phone.background();
      await tester.pump();
      final first = _request(client, name: 'First Laptop');
      final second = _request(client, name: 'Second Laptop');
      await phone.deliver(first);
      await phone.deliver(second);
      phone.foreground();
      await tester.pumpAndSettle();
      expect(find.text('First Laptop wants to control this phone'), findsOneWidget);

      phone.background();
      await tester.pump();
      await phone.deliver(_request(client, name: 'Third Laptop'));
      await phone.tapNotification(phone.notifiedId(1));
      phone.foreground();
      await tester.pumpAndSettle();
      expect(find.text('Second Laptop wants to control this phone'), findsOneWidget);
      expect(find.text('First Laptop wants to control this phone'), findsNothing);
      expect(first.approved, isNull, reason: 'the one it left is still waiting');

      // Once the second is answered, the one left behind comes back.
      await tester.tap(find.byKey(_reject));
      await tester.pumpAndSettle();
      expect(second.approved, isFalse);
      expect(find.text('First Laptop wants to control this phone'), findsOneWidget);
    });

    _phoneTest('requests are answered one after the other', (tester, phone) async {
      final client = await _pump(tester, phone.approvals.currentRequest);
      final first = _request(client, name: 'First Laptop', firstContact: false);
      final second = _request(client, name: 'Second Laptop', firstContact: false);
      await phone.deliver(first);
      await phone.deliver(second);
      await tester.pumpAndSettle();
      expect(find.text('First Laptop wants to control this phone'), findsOneWidget);

      await tester.tap(find.byKey(_allow));
      await tester.pumpAndSettle();
      expect(first.approved, isTrue);
      expect(find.text('Second Laptop wants to control this phone'), findsOneWidget);

      await tester.tap(find.byKey(_reject));
      await tester.pumpAndSettle();
      expect(second.approved, isFalse);
      expect(find.byKey(_page), findsNothing);
    });
  });
}
