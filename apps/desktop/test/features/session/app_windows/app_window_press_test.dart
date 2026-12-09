import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_press.dart';

class _Host implements AppPressHost {
  final List<String> log = [];
  Completer<bool>? answer;
  int probes = 0;

  @override
  Future<bool> probe(Offset at) {
    probes++;
    log.add('probe ${at.dx.toInt()},${at.dy.toInt()}');
    return (answer = Completer<bool>()).future;
  }

  @override
  void sendButton(Offset at, {required bool down}) =>
      log.add('${down ? 'down' : 'up'} ${at.dx.toInt()},${at.dy.toInt()}');

  @override
  void sendMove(Offset at) => log.add('move ${at.dx.toInt()},${at.dy.toInt()}');

  @override
  void startNativeDrag() => log.add('drag');

  @override
  void toggleMaximized() => log.add('maximise');
}

Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  late _Host host;
  late AppWindowPress press;
  var now = DateTime(2026);

  setUp(() {
    host = _Host();
    now = DateTime(2026);
    press = AppWindowPress(host, clock: () => now);
  });

  group('a press outside the top of the window', () {
    test('goes as it is, with nothing asked', () {
      press
        ..down(const Offset(100, 400), maybeTitle: false, viewOnly: false)
        ..move(const Offset(110, 410))
        ..up(const Offset(120, 420));
      expect(host.log, ['down 100,400', 'move 110,410', 'up 120,420']);
      expect(host.probes, 0);
    });

    test('a move with no button is a move', () {
      press.hover(const Offset(5, 6));
      expect(host.log, ['move 5,6']);
    });
  });

  group('a press at the top of the window: the system\'s title bar', () {
    test('is asked about, and nothing goes while the answer is on its way', () {
      press
        ..down(const Offset(100, 20), maybeTitle: true, viewOnly: false)
        ..move(const Offset(120, 20));
      expect(host.log, ['probe 100,20']);
      expect(press.holding, isTrue);
    });

    test(
      'if it is, the window is dragged by the system once the pointer has gone a few pixels',
      () async {
        press.down(const Offset(100, 20), maybeTitle: true, viewOnly: false);
        host.answer!.complete(true);
        await _flush();
        expect(press.holding, isTrue);
        press.move(const Offset(102, 21));
        expect(host.log, ['probe 100,20'], reason: 'not far enough yet');
        press.move(const Offset(110, 25));
        expect(host.log, ['probe 100,20', 'drag']);
        expect(press.dragging, isTrue);
        press
          ..move(const Offset(300, 300))
          ..up(const Offset(300, 300));
        // The press was never sent, nor was anything else of it.
        expect(host.log, ['probe 100,20', 'drag']);
        expect(press.dragging, isTrue);
        press.nativeDragEnded();
        expect(press.dragging, isFalse);
      },
    );

    test('if the pointer went already when the answer came, it is dragged at once', () async {
      press.down(const Offset(100, 20), maybeTitle: true, viewOnly: false);
      press.move(const Offset(160, 30));
      host.answer!.complete(true);
      await _flush();
      expect(host.log, ['probe 100,20', 'drag']);
    });

    test('a click on it is sent whole', () async {
      press.down(const Offset(100, 20), maybeTitle: true, viewOnly: false);
      host.answer!.complete(true);
      await _flush();
      press.up(const Offset(101, 20));
      expect(host.log, ['probe 100,20', 'down 100,20', 'up 101,20']);
    });

    test('a click that was over before the answer is sent whole, too', () async {
      press
        ..down(const Offset(100, 20), maybeTitle: true, viewOnly: false)
        ..up(const Offset(100, 20));
      expect(host.log, ['probe 100,20']);
      host.answer!.complete(true);
      await _flush();
      expect(host.log, ['probe 100,20', 'down 100,20', 'up 100,20']);
    });

    test('two clicks in a row maximise the window, and the second is not sent', () async {
      for (var i = 0; i < 2; i++) {
        press.down(const Offset(100, 20), maybeTitle: true, viewOnly: false);
        host.answer!.complete(true);
        await _flush();
        press.up(const Offset(100, 20));
        now = now.add(const Duration(milliseconds: 200));
      }
      expect(host.log.where((e) => e.startsWith('down')).length, 1);
      expect(host.log.last, 'maximise');
    });

    test('two clicks far apart in time are two clicks', () async {
      for (var i = 0; i < 2; i++) {
        press.down(const Offset(100, 20), maybeTitle: true, viewOnly: false);
        host.answer!.complete(true);
        await _flush();
        press.up(const Offset(100, 20));
        now = now.add(const Duration(seconds: 2));
      }
      expect(host.log.where((e) => e.startsWith('down')).length, 2);
      expect(host.log, isNot(contains('maximise')));
    });

    test('if it is not, the press goes late, with the moves that were held back', () async {
      press
        ..down(const Offset(100, 20), maybeTitle: true, viewOnly: false)
        ..move(const Offset(120, 25));
      host.answer!.complete(false);
      await _flush();
      expect(host.log, ['probe 100,20', 'down 100,20', 'move 120,25']);
      expect(press.forwarding, isTrue);
      press
        ..move(const Offset(130, 30))
        ..up(const Offset(130, 30));
      expect(host.log.skip(3), ['move 130,30', 'up 130,30']);
    });

    test('if the button is up already when it is not, the whole of it goes', () async {
      press
        ..down(const Offset(100, 20), maybeTitle: true, viewOnly: false)
        ..up(const Offset(100, 20));
      host.answer!.complete(false);
      await _flush();
      expect(host.log, ['probe 100,20', 'down 100,20', 'up 100,20']);
      expect(press.forwarding, isFalse);
    });

    test('an answer that does not come is a no', () async {
      press.down(const Offset(100, 20), maybeTitle: true, viewOnly: false);
      host.answer!.completeError(StateError('gone'));
      await _flush();
      expect(host.log, ['probe 100,20', 'down 100,20']);
    });

    test('an answer for a press that was called off is dropped', () async {
      press.down(const Offset(100, 20), maybeTitle: true, viewOnly: false);
      press.cancel();
      host.answer!.complete(false);
      await _flush();
      expect(host.log, ['probe 100,20']);
    });
  });

  group('calling a press off', () {
    test('lets go of a button that was sent', () {
      press
        ..down(const Offset(100, 400), maybeTitle: false, viewOnly: false)
        ..move(const Offset(110, 410))
        ..cancel();
      expect(host.log.last, 'up 110,410');
      press.hover(const Offset(1, 1));
      expect(host.log.last, 'move 1,1');
    });

    test('a drag waits for the native signal and resumes hover input afterward', () async {
      press.down(const Offset(100, 20), maybeTitle: true, viewOnly: false);
      host.answer!.complete(true);
      await _flush();
      press.move(const Offset(200, 40));
      expect(press.dragging, isTrue);
      press.hover(const Offset(250, 90));
      expect(press.dragging, isTrue);
      expect(host.log.last, 'drag');
      press.nativeDragEnded();
      expect(press.dragging, isFalse);
      press.hover(const Offset(250, 90));
      expect(host.log.last, 'move 250,90');
    });
  });

  group('a window that sends nothing', () {
    test('is still dragged by the top, with nothing asked and nothing sent', () {
      press.down(const Offset(100, 20), maybeTitle: true, viewOnly: true);
      press.move(const Offset(120, 30));
      expect(host.log, ['drag']);
      press.nativeDragEnded();
      expect(host.log, ['drag']);
      expect(host.probes, 0);
    });

    test('a click on the top sends nothing, but two maximise it', () {
      for (var i = 0; i < 2; i++) {
        press
          ..down(const Offset(100, 20), maybeTitle: true, viewOnly: true)
          ..up(const Offset(100, 20));
        now = now.add(const Duration(milliseconds: 100));
      }
      expect(host.log, ['maximise']);
    });
  });
}
