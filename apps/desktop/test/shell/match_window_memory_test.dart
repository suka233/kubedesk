import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/shell/match_window_memory.dart';

void main() {
  late Directory directory;

  setUp(() => directory = Directory.systemTemp.createTempSync('match-window-memory-'));
  tearDown(() => directory.deleteSync(recursive: true));

  test('what was chosen for a device is there after a restart', () async {
    final first = await MatchWindowMemory.open(directory.path);
    expect(first.of('office-mac'), isNull);
    first.remember('office-mac', const MatchWindowChoice(on: true, hiDpi: MatchHiDpi.off));
    first.remember('home-mac', const MatchWindowChoice(hiDpi: MatchHiDpi.on));
    await first.saved;

    final second = await MatchWindowMemory.open(directory.path);
    expect(second.of('office-mac'), const MatchWindowChoice(on: true, hiDpi: MatchHiDpi.off));
    expect(second.of('home-mac'), const MatchWindowChoice(hiDpi: MatchHiDpi.on));
    expect(second.of('nobody'), isNull);
  });

  test('the same device is the same whatever the case and the spaces around it', () {
    final memory = MatchWindowMemory();
    memory.remember(' Office-Mac ', const MatchWindowChoice(on: true));
    expect(memory.of('office-mac'), const MatchWindowChoice(on: true));
  });

  test('listeners hear of a change, and not of what changed nothing', () {
    final memory = MatchWindowMemory();
    var heard = 0;
    memory.addListener(() => heard++);
    memory.remember('a', const MatchWindowChoice(on: true));
    memory.remember('a', const MatchWindowChoice(on: true));
    expect(heard, 1);
    memory.remember('a', const MatchWindowChoice());
    expect(heard, 2);
  });

  test('a file that is not ours is read as no choices and replaced by the first one', () async {
    File('${directory.path}/${MatchWindowMemory.fileName}').writeAsStringSync('not json {');
    final memory = await MatchWindowMemory.open(directory.path);
    expect(memory.of('a'), isNull);
    memory.remember('a', const MatchWindowChoice(on: true));
    await memory.saved;
    expect(
      (await MatchWindowMemory.open(directory.path)).of('a'),
      const MatchWindowChoice(on: true),
    );
  });

  test('entries that are not choices are skipped, and an unknown HiDPI is automatic', () async {
    File('${directory.path}/${MatchWindowMemory.fileName}').writeAsStringSync(
      '{"a": {"on": true, "hiDpi": "sideways"}, "b": 7, "c": [1]}',
    );
    final memory = await MatchWindowMemory.open(directory.path);
    expect(memory.of('a'), const MatchWindowChoice(on: true));
    expect(memory.of('b'), isNull);
    expect(memory.of('c'), isNull);
  });

  test('a choice that cannot be saved is kept for the run', () async {
    final memory = MatchWindowMemory(
      file: File('${directory.path}/missing/dir/${MatchWindowMemory.fileName}'),
    );
    memory.remember('a', const MatchWindowChoice(on: true));
    await memory.saved;
    expect(memory.of('a'), const MatchWindowChoice(on: true));
  });
}
