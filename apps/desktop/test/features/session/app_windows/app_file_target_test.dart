import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_file_target.dart';

import '../_harness.dart';
import '_app_view_input_fake.dart';

const _view = 7;
const _display = 901;

class _Session extends FakeRemoteSession implements AppViewInputAccess {
  @override
  final FakeAppViewInput appViewInput = FakeAppViewInput();
}

class _NativeDrop {
  _NativeDrop(this.messenger) {
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'pressedOutside' => exiting?.future ?? outside,
        'startDrag' => endDrag.future,
        'configure' => true,
        _ => throw MissingPluginException(call.method),
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  }

  static const _channel = MethodChannel('kubedesk/app-view-files');
  static const _codec = StandardMethodCodec();
  final TestDefaultBinaryMessenger messenger;
  final calls = <MethodCall>[];
  final endDrag = Completer<bool>();
  bool outside = false;
  Completer<bool>? exiting;

  Map<Object?, Object?> get configuration =>
      calls.lastWhere((call) => call.method == 'configure').arguments as Map<Object?, Object?>;

  Future<Object?> send(String method, Map<String, Object?> args) async {
    final reply = Completer<Object?>();
    await messenger.handlePlatformMessage(
      _channel.name,
      _codec.encodeMethodCall(MethodCall(method, {'viewId': _view, ...args})),
      (data) => reply.complete(data == null ? null : _codec.decodeEnvelope(data)),
    );
    return reply.future;
  }
}

AppFileTarget _target(_Session session, {VoidCallback? forgetPress}) {
  addTearDown(session.appViewInput.dispose);
  final target = AppFileTarget(
    session,
    forgetPress ?? () {},
    (local) => ((local.dx * 2).round(), (local.dy * 2).round()),
  );
  addTearDown(target.dispose);
  target.update(view: _view, display: _display, live: true);
  return target;
}

Future<void> _showHint(WidgetTester tester, AppFileTarget target) => tester.pumpWidget(
  SessionHarness(
    child: ListenableBuilder(listenable: target, builder: (c, _) => target.hint(c)),
  ),
);

void main() {
  testWidgets('enter, move, leave and drop update the hint and forward the final position', (
    tester,
  ) async {
    final native = _NativeDrop(tester.binding.defaultBinaryMessenger);
    final session = _Session();
    final input = session.appViewInput..uploaded = Completer<void>();
    final target = _target(session);
    await _showHint(tester, target);
    expect(native.configuration, {'viewId': _view, 'registered': true, 'accept': true});

    await native.send('hover', {'x': 10, 'y': 20, 'count': 1, 'accept': true});
    await tester.pump();
    expect(find.text('Drop 1 item'), findsOneWidget);
    await native.send('hover', {'x': 11.5, 'y': 19, 'count': 2, 'accept': true});
    await tester.pump();
    expect(find.text('Drop 2 items'), findsOneWidget);
    expect(find.text('Drop 1 item'), findsNothing);
    expect(input.drops, isEmpty);
    await native.send('leave', {});
    await tester.pump();
    expect(find.text('Drop 2 items'), findsNothing);

    const paths = ['example/note.txt', 'example/folder'];
    await native.send('hover', {'x': 11, 'y': 19, 'count': 2, 'accept': true});
    final drop = native.send('drop', {'x': 12.5, 'y': 20, 'paths': paths});
    await tester.pump();
    final (display, position, droppedPaths) = input.drops.single;
    expect((display, position), (_display, (25, 40)));
    expect(droppedPaths, paths);
    expect(find.text('Sending files…'), findsOneWidget);
    expect(native.configuration['accept'], isFalse);
    await native.send('leave', {});
    await tester.pump();
    expect(find.text('Sending files…'), findsOneWidget);
    input.uploaded!.complete();
    await drop;
    await tester.pump();
    expect(find.text('Files pasted into the remote app.'), findsOneWidget);
    expect(native.configuration['accept'], isTrue);
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('Files pasted into the remote app.'), findsNothing);
  });

  testWidgets('permissions reject incoming and outgoing file drags', (tester) async {
    final native = _NativeDrop(tester.binding.defaultBinaryMessenger)..outside = true;
    final session = _Session();
    final input = session.appViewInput..permissions = (upload: false, download: false);
    final target = _target(session);
    await _showHint(tester, target);
    expect(native.configuration, {'viewId': _view, 'registered': true, 'accept': false});
    await native.send('hover', {'x': 10, 'y': 20, 'count': 2, 'accept': false});
    await tester.pump();
    expect(find.text('File drop needs remote input, file and clipboard access.'), findsOneWidget);
    await native.send('drop', {
      'x': 12,
      'y': 20,
      'paths': ['example/note.txt'],
    });
    expect(input.drops, isEmpty);
    input.files.value = (id: 11, displayId: _display);
    target.pointer(
      const PointerDownEvent(kind: PointerDeviceKind.mouse, pointer: 1, buttons: kPrimaryButton),
    );
    await tester.pump(const Duration(milliseconds: 48));
    expect(input.taken, isEmpty);
    expect(native.calls.map((call) => call.method), isNot(contains('startDrag')));
  });

  testWidgets('a held drag starts outside its window and cancellation clears the promise', (
    tester,
  ) async {
    final native = _NativeDrop(tester.binding.defaultBinaryMessenger);
    final session = _Session();
    final input = session.appViewInput;
    final destination = Directory.systemTemp.createTempSync();
    addTearDown(() => destination.deleteSync(recursive: true));
    input.promise = (name) async {
      final file = File('${destination.path}/$name');
      await file.writeAsString('promised data');
      return file.path;
    };
    var released = 0;
    final target = _target(session, forgetPress: () => released++);
    await tester.pump();
    input.files.value = (id: 11, displayId: _display + 1);
    target.pointer(
      const PointerDownEvent(kind: PointerDeviceKind.mouse, pointer: 1, buttons: kPrimaryButton),
    );
    await tester.pump(const Duration(milliseconds: 32));
    expect(native.calls.map((call) => call.method), isNot(contains('pressedOutside')));

    input.files.value = (id: 13, displayId: _display);
    await tester.pump(const Duration(milliseconds: 32));
    expect(native.calls.map((call) => call.method), contains('pressedOutside'));
    expect(input.taken, isEmpty);
    native.outside = true;
    await tester.pump(const Duration(milliseconds: 32));
    expect(input.taken, [13]);
    expect(native.calls.singleWhere((call) => call.method == 'startDrag').arguments, {
      'viewId': _view,
      'token': 71,
      'id': 13,
      'files': [
        {'name': 'note.txt', 'directory': false},
      ],
    });
    expect(released, 1);
    expect(input.finished, isEmpty);

    native.endDrag.complete(false);
    await tester.pump();
    expect(input.finished, [13]);
    expect(await native.send('promise', {'id': 13, 'name': 'note.txt'}), isNull);
    expect(destination.listSync(), isEmpty);
    expect(
      target.pointer(const PointerUpEvent(kind: PointerDeviceKind.mouse, pointer: 1)),
      isFalse,
    );
    await tester.pump(const Duration(milliseconds: 48));
    expect(input.taken, [13]);
    expect(native.calls.where((call) => call.method == 'startDrag'), hasLength(1));
  });

  testWidgets('a pending drag check cannot claim an offer from a previous display', (tester) async {
    final native = _NativeDrop(tester.binding.defaultBinaryMessenger)..exiting = Completer<bool>();
    final session = _Session();
    final input = session.appViewInput;
    final target = _target(session);
    await tester.pump();
    input.files.value = (id: 11, displayId: _display);
    target.pointer(
      const PointerDownEvent(kind: PointerDeviceKind.mouse, pointer: 1, buttons: kPrimaryButton),
    );
    await tester.pump(const Duration(milliseconds: 32));
    expect(native.calls.map((call) => call.method), contains('pressedOutside'));

    target.update(view: _view, display: _display + 1, live: true);
    native.exiting!.complete(true);
    await tester.pump();
    expect(input.taken, isEmpty);
    expect(native.calls.where((call) => call.method == 'startDrag'), isEmpty);

    await native.send('drop', {
      'x': 8,
      'y': 12,
      'paths': ['example/note.txt'],
    });
    expect(input.drops.single.$1, _display + 1);
    await tester.pump(const Duration(seconds: 3));
  });
}
