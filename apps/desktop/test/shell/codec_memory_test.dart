import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/shell/codec_memory.dart';

void main() {
  late Directory directory;

  setUp(() => directory = Directory.systemTemp.createTempSync('codec-memory-'));
  tearDown(() => directory.deleteSync(recursive: true));

  test('what was picked for a device is there after a restart', () async {
    final first = await CodecMemory.open(directory.path);
    expect(first.of('office-pc'), isNull);
    first.remember('office-pc', VideoCodec.h264);
    first.remember('home-mac', VideoCodec.hevc);
    await first.saved;

    final second = await CodecMemory.open(directory.path);
    expect(second.of('office-pc'), VideoCodec.h264);
    expect(second.of('home-mac'), VideoCodec.hevc);
    expect(second.of('nobody'), isNull);
  });

  test('a new pick replaces the old one', () async {
    final first = await CodecMemory.open(directory.path);
    first.remember('office-pc', VideoCodec.h264);
    first.remember('office-pc', VideoCodec.vp9);
    await first.saved;
    expect((await CodecMemory.open(directory.path)).of('office-pc'), VideoCodec.vp9);
  });

  test('auto forgets the device, in the file as well', () async {
    final first = await CodecMemory.open(directory.path);
    first.remember('office-pc', VideoCodec.h264);
    first.remember('home-mac', VideoCodec.vp9);
    first.remember('office-pc', VideoCodec.auto);
    await first.saved;
    expect(first.of('office-pc'), isNull);

    final second = await CodecMemory.open(directory.path);
    expect(second.of('office-pc'), isNull);
    expect(second.of('home-mac'), VideoCodec.vp9);
    expect(
      File('${directory.path}/${CodecMemory.fileName}').readAsStringSync(),
      isNot(contains('office-pc')),
    );
  });

  test('auto for a device that has no pick writes nothing', () async {
    final memory = await CodecMemory.open(directory.path);
    memory.remember('office-pc', VideoCodec.auto);
    await memory.saved;
    expect(File('${directory.path}/${CodecMemory.fileName}').existsSync(), isFalse);
  });

  test('the same device is the same whatever the case and the spaces around it', () {
    final memory = CodecMemory();
    memory.remember(' Office-PC ', VideoCodec.av1);
    expect(memory.of('office-pc'), VideoCodec.av1);
    memory.remember('OFFICE-PC', VideoCodec.auto);
    expect(memory.of(' office-pc'), isNull);
  });

  test('a file that is not ours is read as no picks and replaced by the first one', () async {
    File('${directory.path}/${CodecMemory.fileName}').writeAsStringSync('not json {');
    final memory = await CodecMemory.open(directory.path);
    expect(memory.of('a'), isNull);
    memory.remember('a', VideoCodec.vp9);
    await memory.saved;
    expect((await CodecMemory.open(directory.path)).of('a'), VideoCodec.vp9);
  });

  test('entries that are not picks are skipped', () async {
    File('${directory.path}/${CodecMemory.fileName}').writeAsStringSync(
      '{"a": "h264", "b": 7, "c": ["vp9"], "d": "vp8", "e": "auto", "f": "H264"}',
    );
    final memory = await CodecMemory.open(directory.path);
    expect(memory.of('a'), VideoCodec.h264);
    expect(memory.of('b'), isNull);
    expect(memory.of('c'), isNull);
    expect(memory.of('d'), isNull);
    expect(memory.of('e'), isNull);
    expect(memory.of('f'), isNull);
  });

  test('a pick that cannot be saved is kept for the run', () async {
    final memory = CodecMemory(
      file: File('${directory.path}/missing/dir/${CodecMemory.fileName}'),
    );
    memory.remember('a', VideoCodec.vp9);
    await memory.saved;
    expect(memory.of('a'), VideoCodec.vp9);
  });
}
