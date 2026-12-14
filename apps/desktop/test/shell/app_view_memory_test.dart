import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/shell/app_view_memory.dart';

void main() {
  late Directory directory;

  setUp(() => directory = Directory.systemTemp.createTempSync('app-view-memory-'));
  tearDown(() => directory.deleteSync(recursive: true));

  test('what was chosen for an app of a device is there after a restart', () async {
    final first = await AppViewMemory.open(directory.path);
    expect(first.keyMapping('office-mac', 'com.google.Chrome'), isNull);
    first.rememberKeyMapping('office-mac', 'com.google.Chrome', false);
    first.rememberKeyMapping('office-mac', 'com.apple.Terminal', true);
    first.rememberKeyMapping('home-mac', 'com.google.Chrome', true);
    await first.saved;

    final second = await AppViewMemory.open(directory.path);
    expect(second.keyMapping('office-mac', 'com.google.Chrome'), isFalse);
    expect(second.keyMapping('office-mac', 'com.apple.Terminal'), isTrue);
    expect(second.keyMapping('home-mac', 'com.google.Chrome'), isTrue);
    expect(second.keyMapping('home-mac', 'com.apple.Terminal'), isNull);
  });

  test('the same device and app are the same whatever the case and the spaces around them', () {
    final memory = AppViewMemory()..rememberKeyMapping(' Office-Mac ', 'COM.Google.Chrome ', false);
    expect(memory.keyMapping('office-mac', 'com.google.chrome'), isFalse);
  });

  test('opening preferences are saved independently for each device and app', () async {
    final memory = await AppViewMemory.open(directory.path);
    memory
      ..rememberKeyMapping('office', 'com.example.Editor', false)
      ..rememberOpenChoice('office', 'com.example.Editor', RememberedAppOpen.newWindow)
      ..rememberOpenChoice('home', 'com.example.Editor', RememberedAppOpen.frontmost);
    await memory.saved;
    final restored = await AppViewMemory.open(directory.path);
    expect(restored.openChoice(' OFFICE ', 'com.example.editor'), RememberedAppOpen.newWindow);
    expect(restored.openChoice('home', 'com.example.editor'), RememberedAppOpen.frontmost);
    expect(restored.openChoice('office', 'com.example.browser'), isNull);
    expect(restored.keyMapping('office', 'com.example.editor'), isFalse);
  });

  test('listeners hear of a change, and not of what changed nothing', () {
    final memory = AppViewMemory();
    var heard = 0;
    memory.addListener(() => heard++);
    memory.rememberKeyMapping('a', 'b', true);
    memory.rememberKeyMapping('a', 'b', true);
    expect(heard, 1);
    memory.rememberKeyMapping('a', 'b', false);
    expect(heard, 2);
  });

  test('a file that is not ours is read as no choices and replaced by the first one', () async {
    File('${directory.path}/${AppViewMemory.fileName}').writeAsStringSync('not json {');
    final memory = await AppViewMemory.open(directory.path);
    expect(memory.keyMapping('a', 'b'), isNull);
    memory.rememberKeyMapping('a', 'b', false);
    await memory.saved;
    expect((await AppViewMemory.open(directory.path)).keyMapping('a', 'b'), isFalse);
  });

  test('that the toolbar of a remote app window was shown is there after a restart', () async {
    final first = await AppViewMemory.open(directory.path);
    expect(first.toolbarIntroduced, isFalse);
    var heard = 0;
    first.addListener(() => heard++);
    first
      ..rememberKeyMapping('office-mac', 'com.google.Chrome', false)
      ..markToolbarIntroduced()
      ..markToolbarIntroduced();
    expect(heard, 2, reason: 'saying it twice changes nothing');
    await first.saved;

    final second = await AppViewMemory.open(directory.path);
    expect(second.toolbarIntroduced, isTrue);
    // It does not get in the way of what was chosen for the apps.
    expect(second.keyMapping('office-mac', 'com.google.Chrome'), isFalse);
    expect(second.keyMapping('@window', 'toolbarIntroduced'), isNull);
  });

  test('a choice that cannot be saved is kept for as long as the app runs', () async {
    final memory = AppViewMemory(
      file: File('${directory.path}/missing/dir/${AppViewMemory.fileName}'),
    )..rememberKeyMapping('a', 'b', true);
    await memory.saved;
    expect(memory.keyMapping('a', 'b'), isTrue);
  });
}
