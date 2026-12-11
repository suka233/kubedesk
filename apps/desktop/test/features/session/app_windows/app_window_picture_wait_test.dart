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

  testWidgets('an old decoded size keeps the wait until the expected frame arrives', (
    tester,
  ) async {
    final wait = AppWindowPictureWait()..sizeIs(small);
    var told = 0;
    wait.addListener(() => told++);
    wait.sizeIs(large);
    expect(wait.waiting, isTrue);
    expect(told, 1);
    // Repeated full-rate samples can still describe the old picture.
    wait
      ..sampled(null)
      ..sampled(small)
      ..sampled(const Size(1599, 1000));
    expect(wait.waiting, isTrue);
    await tester.pump(const Duration(seconds: 2));
    wait.sampled(large);
    expect(wait.waiting, isFalse);
    expect(told, 2);
    // Said once: more samples change nothing.
    wait.sampled(large);
    expect(told, 2);
    wait.dispose();
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('the expected decoded size includes the announced capture region', (tester) async {
    final wait = AppWindowPictureWait()..sizeIs(small);
    final capture = Size(large.width + 42, large.height + 6);
    wait.sizeIs(large, pictureSize: capture);
    wait.sampled(large);
    expect(wait.waiting, isTrue);
    wait.sampled(capture);
    expect(wait.waiting, isFalse);
    wait.dispose();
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
