import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/shell/app_desktop_memory.dart';

void main() {
  late Directory directory;

  setUp(() => directory = Directory.systemTemp.createTempSync('app-desktop-memory-'));
  tearDown(() => directory.deleteSync(recursive: true));

  test('with nothing chosen the tray is kept and every app may notify', () async {
    final memory = await AppDesktopMemory.open(directory.path);
    expect(memory.keepInTray, isTrue);
    expect(memory.notificationsOn('office-mac', 'com.apple.Notes'), isTrue);
    expect(memory.shortcutOf('office-mac', 'com.apple.Notes'), ShortcutPlacement.none);
    expect(memory.records, isEmpty);
  });

  test('the choices are there after a restart', () async {
    final first = await AppDesktopMemory.open(directory.path);
    first
      ..setKeepInTray(false)
      ..noteUsed(
        'office-mac',
        'com.tencent.xinWeChat',
        appName: 'WeChat',
        deviceName: 'MacBook',
        iconPng: Uint8List.fromList([1, 2, 3]),
        at: DateTime.fromMillisecondsSinceEpoch(1000),
      )
      ..setNotifications('office-mac', 'com.tencent.xinWeChat', false)
      ..rememberShortcut(
        'office-mac',
        'com.tencent.xinWeChat',
        placement: ShortcutPlacement.menuAndDesktop,
        name: 'WeChat (MacBook)',
        appName: 'WeChat',
        deviceName: 'MacBook',
      );
    await first.saved;

    final second = await AppDesktopMemory.open(directory.path);
    expect(second.keepInTray, isFalse);
    expect(second.notificationsOn('office-mac', 'com.tencent.xinWeChat'), isFalse);
    final record = second.record('office-mac', 'com.tencent.xinWeChat')!;
    expect(record.appName, 'WeChat');
    expect(record.deviceName, 'MacBook');
    expect(record.iconPng, [1, 2, 3]);
    expect(record.shortcut, ShortcutPlacement.menuAndDesktop);
    expect(record.shortcutName, 'WeChat (MacBook)');
    expect(record.usedAt, DateTime.fromMillisecondsSinceEpoch(1000));
  });

  test('the same device and app are the same whatever the case, but the link keeps its own', () {
    final memory = AppDesktopMemory()
      ..noteUsed(' Office-Mac ', 'COM.Google.Chrome', appName: 'Chrome', deviceName: 'Office');
    expect(memory.record('office-mac', 'com.google.chrome')!.appKey, 'COM.Google.Chrome');
    expect(memory.record('office-mac', 'com.google.chrome')!.peerId, ' Office-Mac ');
  });

  test('turning notifications off is remembered with the names, on again keeps the app', () {
    final memory = AppDesktopMemory()
      ..setNotifications('home', 'com.apple.Mail', false, appName: 'Mail', deviceName: 'Home Mac');
    expect(memory.notificationsOn('home', 'com.apple.Mail'), isFalse);
    expect(memory.records.single.appName, 'Mail');
    memory.setNotifications('home', 'com.apple.Mail', true);
    expect(memory.notificationsOn('home', 'com.apple.Mail'), isTrue);
    expect(memory.records, hasLength(1));
    // Turning on what was never off is nothing to remember.
    final fresh = AppDesktopMemory()..setNotifications('home', 'x', true);
    expect(fresh.records, isEmpty);
  });

  test('the apps come with the one used last first', () {
    final memory = AppDesktopMemory()
      ..noteUsed('a', 'one', appName: 'One', deviceName: 'A', at: DateTime.utc(2026, 1, 1))
      ..noteUsed('a', 'two', appName: 'Two', deviceName: 'A', at: DateTime.utc(2026, 3, 1))
      ..noteUsed('b', 'three', appName: 'Three', deviceName: 'B', at: DateTime.utc(2026, 2, 1));
    expect(memory.records.map((r) => r.appName), ['Two', 'Three', 'One']);
    memory.noteUsed('a', 'one', appName: 'One', deviceName: 'A', at: DateTime.utc(2026, 4, 1));
    expect(memory.records.first.appName, 'One');
  });

  test('a shortcut that was made is told by where it is, and gone when it is forgotten', () {
    final memory = AppDesktopMemory()
      ..rememberShortcut(
        'a',
        'one',
        placement: ShortcutPlacement.menu,
        name: 'One (A)',
        appName: 'One',
        deviceName: 'A',
      );
    expect(memory.shortcutOf('a', 'one'), ShortcutPlacement.menu);
    expect(memory.shortcutOf('a', 'one').exists, isTrue);
    memory.forgetShortcut('a', 'one');
    expect(memory.shortcutOf('a', 'one'), ShortcutPlacement.none);
    expect(memory.record('a', 'one')!.shortcutName, isNull);
  });

  test('a picture that is too big is not kept, and an older one stays', () {
    final memory = AppDesktopMemory()
      ..noteUsed(
        'a',
        'one',
        appName: 'One',
        deviceName: 'A',
        iconPng: Uint8List.fromList([7]),
      )
      ..noteUsed(
        'a',
        'one',
        appName: 'One',
        deviceName: 'A',
        iconPng: Uint8List(AppDesktopMemory.maxIconBytes + 1),
      );
    expect(memory.record('a', 'one')!.iconPng, [7]);
  });

  test('listeners hear of a change, and not of what changed nothing', () {
    final memory = AppDesktopMemory();
    var heard = 0;
    memory.addListener(() => heard++);
    memory.setKeepInTray(true);
    expect(heard, 0);
    memory.setKeepInTray(false);
    expect(heard, 1);
  });

  test(
    'a file that is not ours is read as the defaults and replaced by the first choice',
    () async {
      File('${directory.path}/${AppDesktopMemory.fileName}').writeAsStringSync('not json {');
      final memory = await AppDesktopMemory.open(directory.path);
      expect(memory.keepInTray, isTrue);
      memory.setKeepInTray(false);
      await memory.saved;
      expect((await AppDesktopMemory.open(directory.path)).keepInTray, isFalse);
    },
  );

  test('an entry that is broken is left out and the rest is read', () async {
    File('${directory.path}/${AppDesktopMemory.fileName}').writeAsStringSync(
      '{"keepInTray":true,"apps":[{"peerId":"a"},{"peerId":"b","appKey":"two","appName":"Two",'
      '"deviceName":"B","icon":"%%%"}]}',
    );
    final memory = await AppDesktopMemory.open(directory.path);
    expect(memory.records.map((r) => r.appKey), ['two']);
    expect(memory.records.single.iconPng, isNull);
  });
}
