import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_pointer_sender.dart';

String _describe(int stream, int x, int y, AppViewPointerEvent e) => switch (e) {
  AppViewPointerMove() => 's$stream move $x,$y',
  AppViewPointerButton(:final button, :final down) =>
    's$stream ${button.name} ${down ? 'down' : 'up'} $x,$y',
  AppViewPointerWheel(:final dx, :final dy) => 's$stream wheel $dx,$dy',
};

void main() {
  late List<String> sent;
  late Completer<void>? hold;
  late AppPointerSender sender;

  setUp(() {
    sent = [];
    hold = null;
    sender = AppPointerSender((stream, x, y, e) async {
      sent.add(_describe(stream, x, y, e));
      await hold?.future;
    });
  });

  test('sends what it is given, in order', () async {
    sender
      ..move(1, 10, 10)
      ..button(1, 10, 10, MouseButton.left, down: true)
      ..move(1, 20, 20)
      ..button(1, 20, 20, MouseButton.left, down: false);
    await sender.idle;
    expect(sent, [
      's1 move 10,10',
      's1 left down 10,10',
      's1 move 20,20',
      's1 left up 20,20',
    ]);
  });

  test('moves that wait behind a send are one, where the pointer is now', () async {
    hold = Completer<void>();
    sender.move(1, 1, 1);
    // The first is on its way; these three wait.
    await Future<void>.delayed(Duration.zero);
    sender
      ..move(1, 2, 2)
      ..move(1, 3, 3)
      ..move(1, 4, 4);
    hold!.complete();
    await sender.idle;
    expect(sent, ['s1 move 1,1', 's1 move 4,4']);
  });

  test('a move is not folded into one before a button, or one of another window', () async {
    hold = Completer<void>();
    sender.move(1, 1, 1);
    await Future<void>.delayed(Duration.zero);
    sender
      ..move(1, 2, 2)
      ..button(1, 2, 2, MouseButton.right, down: true)
      ..move(1, 3, 3)
      ..move(2, 9, 9);
    hold!.complete();
    await sender.idle;
    expect(sent, [
      's1 move 1,1',
      's1 move 2,2',
      's1 right down 2,2',
      's1 move 3,3',
      's2 move 9,9',
    ]);
  });

  test('turns of the wheel that wait are added up', () async {
    hold = Completer<void>();
    sender.move(1, 1, 1);
    await Future<void>.delayed(Duration.zero);
    sender
      ..wheel(1, 5, 5, 0, 10)
      ..wheel(1, 5, 5, 0, 15)
      ..wheel(1, 5, 5, 2, 5);
    hold!.complete();
    await sender.idle;
    expect(sent, ['s1 move 1,1', 's1 wheel 2.0,30.0']);
  });

  test('waits for the barrier, within limits', () async {
    final barrier = Completer<void>();
    sender.barrier = barrier.future;
    sender.button(1, 5, 5, MouseButton.left, down: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(sent, isEmpty);
    barrier.complete();
    await sender.idle;
    expect(sent, ['s1 left down 5,5']);
  });

  test('a barrier that does not lift does not hold the input for good', () async {
    sender.barrier = Completer<void>().future;
    sender.button(1, 5, 5, MouseButton.left, down: true);
    await sender.idle;
    expect(sent, ['s1 left down 5,5']);
  });

  test('a send that fails does not stop the ones after it', () async {
    var first = true;
    final tried = <String>[];
    final flaky = AppPointerSender((stream, x, y, e) async {
      tried.add(_describe(stream, x, y, e));
      if (first) {
        first = false;
        throw StateError('refused');
      }
    });
    flaky
      ..button(1, 1, 1, MouseButton.left, down: true)
      ..button(1, 1, 1, MouseButton.left, down: false);
    await flaky.idle;
    expect(tried.length, 2);
  });
}
