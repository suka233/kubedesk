import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/shell/clipboard_memory.dart';

void main() {
  late Directory directory;

  setUp(() => directory = Directory.systemTemp.createTempSync('clipboard-memory-'));
  tearDown(() => directory.deleteSync(recursive: true));

  test('what was chosen for a device is there after a restart', () async {
    final first = await ClipboardMemory.open(directory.path);
    expect(first.of('office-pc'), isNull);
    first.remember('office-pc', false);
    first.remember('home-mac', true);
    await first.saved;

    final second = await ClipboardMemory.open(directory.path);
    expect(second.of('office-pc'), isFalse);
    expect(second.of('home-mac'), isTrue);
    expect(second.of('nobody'), isNull);
  });

  test('switching it back on is remembered too', () async {
    final first = await ClipboardMemory.open(directory.path);
    first.remember('office-pc', false);
    first.remember('office-pc', true);
    await first.saved;
    expect((await ClipboardMemory.open(directory.path)).of('office-pc'), isTrue);
  });

  test('the same device is the same whatever the case and the spaces around it', () {
    final memory = ClipboardMemory();
    memory.remember(' Office-PC ', false);
    expect(memory.of('office-pc'), isFalse);
  });

  test('a file that is not ours is read as no choices and replaced by the first one', () async {
    File('${directory.path}/${ClipboardMemory.fileName}').writeAsStringSync('not json {');
    final memory = await ClipboardMemory.open(directory.path);
    expect(memory.of('a'), isNull);
    memory.remember('a', false);
    await memory.saved;
    expect((await ClipboardMemory.open(directory.path)).of('a'), isFalse);
  });

  test('entries that are not choices are skipped', () async {
    File('${directory.path}/${ClipboardMemory.fileName}').writeAsStringSync(
      '{"a": false, "b": 7, "c": [1], "d": "yes"}',
    );
    final memory = await ClipboardMemory.open(directory.path);
    expect(memory.of('a'), isFalse);
    expect(memory.of('b'), isNull);
    expect(memory.of('c'), isNull);
    expect(memory.of('d'), isNull);
  });

  test('a choice that cannot be saved is kept for the run', () async {
    final memory = ClipboardMemory(
      file: File('${directory.path}/missing/dir/${ClipboardMemory.fileName}'),
    );
    memory.remember('a', false);
    await memory.saved;
    expect(memory.of('a'), isFalse);
  });
}
