import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/shell/app_view_memory.dart';

void main() {
  late Directory directory;

  setUp(() => directory = Directory.systemTemp.createTempSync('app-view-memory-island-'));
  tearDown(() => directory.deleteSync(recursive: true));

  test('where the island sits for an app of a device is there after a restart', () async {
    final first = await AppViewMemory.open(directory.path);
    expect(first.islandDock('office-mac', 'com.apple.Notes'), isNull);
    first.rememberIslandDock('office-mac', 'com.apple.Notes', AppIslandDock.left);
    first.rememberIslandDock('office-mac', 'com.apple.Mail', AppIslandDock.right);
    first.rememberIslandDock('home-mac', 'com.apple.Notes', AppIslandDock.center);
    await first.saved;

    final second = await AppViewMemory.open(directory.path);
    expect(second.islandDock('office-mac', 'com.apple.Notes'), AppIslandDock.left);
    expect(second.islandDock('office-mac', 'com.apple.Mail'), AppIslandDock.right);
    expect(second.islandDock('home-mac', 'com.apple.Notes'), AppIslandDock.center);
    expect(second.islandDock('home-mac', 'com.apple.Mail'), isNull);
  });

  test('the same device and app are the same whatever the case and the spaces around them', () {
    final memory = AppViewMemory()
      ..rememberIslandDock(' Office-Mac ', 'COM.Apple.Notes ', AppIslandDock.right);
    expect(memory.islandDock('office-mac', 'com.apple.notes'), AppIslandDock.right);
  });

  test('it does not get in the way of the keys, and the keys do not get in its way', () async {
    final first = await AppViewMemory.open(directory.path);
    first
      ..rememberKeyMapping('office-mac', 'com.apple.Notes', false)
      ..rememberIslandDock('office-mac', 'com.apple.Notes', AppIslandDock.right)
      ..rememberKeyMapping('office-mac', 'com.apple.Mail', true)
      ..rememberIslandDock('office-mac', 'com.apple.Terminal', AppIslandDock.left)
      ..markToolbarIntroduced();
    await first.saved;

    final second = await AppViewMemory.open(directory.path);
    expect(second.keyMapping('office-mac', 'com.apple.Notes'), isFalse);
    expect(second.islandDock('office-mac', 'com.apple.Notes'), AppIslandDock.right);
    expect(second.keyMapping('office-mac', 'com.apple.Mail'), isTrue);
    expect(second.islandDock('office-mac', 'com.apple.Mail'), isNull);
    expect(second.keyMapping('office-mac', 'com.apple.Terminal'), isNull);
    expect(second.islandDock('office-mac', 'com.apple.Terminal'), AppIslandDock.left);
    expect(second.toolbarIntroduced, isTrue);
  });

  test(
    'a file from before the island, and a side that is not one, are read as no choice',
    () async {
      File('${directory.path}/${AppViewMemory.fileName}').writeAsStringSync(
        jsonEncode({
          'a|b': {'keyMapping': true},
          'c|d': {'islandDock': 'top'},
          'e|f': {'islandDock': 3},
          'g|h': {'islandDock': 'right', 'keyMapping': false},
        }),
      );
      final memory = await AppViewMemory.open(directory.path);
      expect(memory.keyMapping('a', 'b'), isTrue);
      expect(memory.islandDock('a', 'b'), isNull);
      expect(memory.islandDock('c', 'd'), isNull);
      expect(memory.islandDock('e', 'f'), isNull);
      expect(memory.islandDock('g', 'h'), AppIslandDock.right);
      expect(memory.keyMapping('g', 'h'), isFalse);
    },
  );

  test('the look of the island, and whether it comes out by itself, are there after a restart, '
      'for all the apps', () async {
    final first = await AppViewMemory.open(directory.path);
    expect(first.islandStyle, AppIslandStyle.capsule);
    expect(first.islandHoverExpand, isTrue);
    first
      ..markToolbarIntroduced()
      ..setIslandStyle(AppIslandStyle.bar)
      ..setIslandHoverExpand(false)
      ..rememberIslandDock('office-mac', 'com.apple.Notes', AppIslandDock.left);
    await first.saved;

    final second = await AppViewMemory.open(directory.path);
    expect(second.islandStyle, AppIslandStyle.bar);
    expect(second.islandHoverExpand, isFalse);
    expect(second.toolbarIntroduced, isTrue);
    expect(second.islandDock('office-mac', 'com.apple.Notes'), AppIslandDock.left);
    second
      ..setIslandStyle(AppIslandStyle.capsule)
      ..setIslandHoverExpand(true);
    await second.saved;

    final third = await AppViewMemory.open(directory.path);
    expect(third.islandStyle, AppIslandStyle.capsule);
    expect(third.islandHoverExpand, isTrue);
    expect(third.toolbarIntroduced, isTrue);
  });

  test('a look that is not one is read as no choice', () async {
    File('${directory.path}/${AppViewMemory.fileName}').writeAsStringSync(
      jsonEncode({
        '@window': {'toolbarIntroduced': true, 'islandStyle': 'ring', 'islandHoverExpand': 3},
      }),
    );
    final memory = await AppViewMemory.open(directory.path);
    expect(memory.islandStyle, AppIslandStyle.capsule);
    expect(memory.islandHoverExpand, isTrue);
    expect(memory.toolbarIntroduced, isTrue);
  });

  test('listeners hear of a change of the look, and not of what changed nothing', () {
    final memory = AppViewMemory();
    var heard = 0;
    memory
      ..addListener(() => heard++)
      ..setIslandStyle(AppIslandStyle.capsule)
      ..setIslandHoverExpand(true);
    expect(heard, 0);
    memory
      ..setIslandStyle(AppIslandStyle.bar)
      ..setIslandHoverExpand(false);
    expect(heard, 2);
  });

  test('listeners hear of a change, and not of what changed nothing', () {
    final memory = AppViewMemory();
    var heard = 0;
    memory.addListener(() => heard++);
    memory.rememberIslandDock('a', 'b', AppIslandDock.left);
    memory.rememberIslandDock('a', 'b', AppIslandDock.left);
    expect(heard, 1);
    memory.rememberIslandDock('a', 'b', AppIslandDock.center);
    expect(heard, 2);
  });

  test('a side that cannot be saved is kept for as long as the app runs', () async {
    final memory = AppViewMemory(
      file: File('${directory.path}/missing/dir/${AppViewMemory.fileName}'),
    )..rememberIslandDock('a', 'b', AppIslandDock.right);
    await memory.saved;
    expect(memory.islandDock('a', 'b'), AppIslandDock.right);
  });
}
