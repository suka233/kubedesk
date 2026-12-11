import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_picture_wait.dart';

void main() {
  const small = Size(800, 600);
  const large = Size(1600, 1000);

  test('the first size told is the one the picture comes with: nothing is waited for', () {
    final wait = AppWindowPictureWait()..sizeIs(small);
    expect(wait.waiting, isFalse);
    wait
      ..sizeIs(small)
      ..sizeIs(const Size(800.8, 599.4));
    expect(wait.waiting, isFalse, reason: 'a pixel and a half is no other size');
    wait.dispose();
  });

  testWidgets('another size is waited for until a sample has pictures of the window in it', (
    tester,
  ) async {
    final wait = AppWindowPictureWait()..sizeIs(small);
    var told = 0;
    wait.addListener(() => told++);
    wait.sizeIs(large);
    expect(wait.waiting, isTrue);
    expect(told, 1);
    // Samples with none of its pictures in them, or none told of.
    wait
      ..sampled(null)
      ..sampled(0);
    expect(wait.waiting, isTrue);
    await tester.pump(const Duration(seconds: 2));
    wait.sampled(1);
    expect(wait.waiting, isFalse);
    expect(told, 2);
    // Said once: more samples change nothing.
    wait.sampled(5);
    expect(told, 2);
    wait.dispose();
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a size that changes again while it waits is waited for from then on', (
    tester,
  ) async {
    final wait = AppWindowPictureWait()..sizeIs(small);
    var told = 0;
    wait.addListener(() => told++);
    wait.sizeIs(large);
    await tester.pump(const Duration(seconds: 4));
    wait.sizeIs(const Size(1200, 900));
    expect(told, 1, reason: 'it was waiting, and is');
    await tester.pump(const Duration(seconds: 4));
    expect(wait.waiting, isTrue, reason: 'the time began again with the new size');
    await tester.pump(const Duration(seconds: 3));
    expect(wait.waiting, isFalse);
    expect(told, 2);
    wait.dispose();
  });

  testWidgets('it does not wait longer than it is told to', (tester) async {
    final wait = AppWindowPictureWait(timeout: const Duration(seconds: 2))..sizeIs(small);
    wait.sizeIs(large);
    await tester.pump(const Duration(milliseconds: 1900));
    expect(wait.waiting, isTrue);
    await tester.pump(const Duration(milliseconds: 200));
    expect(wait.waiting, isFalse);
    wait.dispose();
  });

  testWidgets('a window with no picture waits for none, and the next size is its first', (
    tester,
  ) async {
    final wait = AppWindowPictureWait()..sizeIs(small);
    wait.sizeIs(large);
    expect(wait.waiting, isTrue);
    wait.noPicture();
    expect(wait.waiting, isFalse);
    wait.sizeIs(small);
    expect(wait.waiting, isFalse, reason: 'the picture that comes is of the size it is');
    wait.dispose();
    await tester.pump(const Duration(seconds: 10));
  });
}
