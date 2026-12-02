import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/shell/toolbar_memory.dart';

void main() {
  late Directory directory;

  setUp(() => directory = Directory.systemTemp.createTempSync('toolbar-memory-'));
  tearDown(() => directory.deleteSync(recursive: true));

  test('what was chosen for a device is there after a restart', () async {
    final first = await ToolbarMemory.open(directory.path);
    expect(first.of('office-pc'), isNull);
    first.remember('office-pc', const ToolbarChoice(pinned: true));
    first.remember('home-mac', const ToolbarChoice(collapsed: true));
    await first.saved;

    final second = await ToolbarMemory.open(directory.path);
    expect(second.of('office-pc'), const ToolbarChoice(pinned: true));
    expect(second.of('home-mac'), const ToolbarChoice(collapsed: true));
    expect(second.of('nobody'), isNull);
  });

  test('the same device is the same whatever the case and the spaces around it', () {
    final memory = ToolbarMemory();
    memory.remember(' Office-PC ', const ToolbarChoice(pinned: true));
    expect(memory.of('office-pc'), const ToolbarChoice(pinned: true));
  });

  test('listeners hear of a change, and not of what changed nothing', () {
    final memory = ToolbarMemory();
    var heard = 0;
    memory.addListener(() => heard++);
    memory.remember('a', const ToolbarChoice(pinned: true));
    memory.remember('a', const ToolbarChoice(pinned: true));
    expect(heard, 1);
    memory.remember('a', const ToolbarChoice());
    expect(heard, 2);
  });

  test('a file that is not ours is read as no choices and replaced by the first one', () async {
    File('${directory.path}/${ToolbarMemory.fileName}').writeAsStringSync('not json {');
    final memory = await ToolbarMemory.open(directory.path);
    expect(memory.of('a'), isNull);
    memory.remember('a', const ToolbarChoice(collapsed: true));
    await memory.saved;
    expect(
      (await ToolbarMemory.open(directory.path)).of('a'),
      const ToolbarChoice(collapsed: true),
    );
  });

  test('entries that are not choices are skipped', () async {
    File('${directory.path}/${ToolbarMemory.fileName}').writeAsStringSync(
      '{"a": {"pinned": true}, "b": 7, "c": [1]}',
    );
    final memory = await ToolbarMemory.open(directory.path);
    expect(memory.of('a'), const ToolbarChoice(pinned: true));
    expect(memory.of('b'), isNull);
    expect(memory.of('c'), isNull);
  });

  test('a choice that cannot be saved is kept for the run', () async {
    final memory = ToolbarMemory(
      file: File('${directory.path}/missing/dir/${ToolbarMemory.fileName}'),
    );
    memory.remember('a', const ToolbarChoice(pinned: true));
    await memory.saved;
    expect(memory.of('a'), const ToolbarChoice(pinned: true));
  });
}
