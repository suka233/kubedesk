import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart';
import 'package:kd_bridge/src/native/generated/frb_generated.dart';

const _wait = Duration(seconds: 10);
typedef _Initialize = Pointer<NativeFunction<Bool Function(Pointer<Void>)>>;
typedef _PlatformTick = Pointer<NativeFunction<Void Function()>>;

Future<void> _waitFor(bool Function() ready, String description) async {
  final elapsed = Stopwatch()..start();
  while (!ready()) {
    if (elapsed.elapsed >= _wait) fail('Timed out waiting for $description');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final nativeDir = Platform.environment['KD_NATIVE_DISPLAY_TEST_DIR'];

  test(
    'Dart receives both texture IDs and both receive live frames',
    () async {
      final binaries = Directory(nativeDir!).absolute.path;
      final directory = await Directory.systemTemp.createTemp('display-texture-test-');
      addTearDown(() => directory.delete(recursive: true));
      final library = '$binaries/libkd_flutter.dylib';
      final fixture = '${directory.path}/libdisplay_texture_test.dylib';
      final compile = await Process.run('clang++', [
        '-std=c++17',
        '-Wall',
        '-Wextra',
        '-Werror',
        '-dynamiclib',
        'test/native/display_texture_test_host.cpp',
        '-o',
        fixture,
      ]);
      expect(compile.exitCode, 0, reason: '${compile.stderr}');

      final host = await Process.start('$binaries/kubedesk', [
        '--data-dir',
        '${directory.path}/host',
        'serve',
        '--server',
        '',
        '--listen',
        '127.0.0.1:0',
        '--approve',
        'auto',
        '--permissions',
        'view',
        '--pattern',
        '--pattern-two-displays',
      ]);
      addTearDown(() async {
        host.kill();
        await host.exitCode.timeout(_wait);
      });
      final errors = host.stderr.transform(utf8.decoder).join();
      final address = await host.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .asBroadcastStream()
          .firstWhere((line) => line.startsWith('Hosting ID='), orElse: () => '')
          .timeout(_wait);
      expect(
        address,
        contains(' listen=127.0.0.1:'),
        reason: address.isEmpty ? await errors : null,
      );

      final bridge = DynamicLibrary.open(library);
      final callbacks = DynamicLibrary.open(fixture);
      final start = callbacks
          .lookupFunction<
            Bool Function(_Initialize, _PlatformTick, _PlatformTick),
            bool Function(_Initialize, _PlatformTick, _PlatformTick)
          >('start_display_texture_test');
      final stop = callbacks.lookupFunction<Void Function(), void Function()>(
        'stop_display_texture_test',
      );
      final submitted = callbacks
          .lookupFunction<Uint64 Function(Int64, Uint32, Uint32), int Function(int, int, int)>(
            'submitted_display_frames',
          );
      final started = start(
        bridge.lookup('kd_flutter_initialize'),
        bridge.lookup('kd_flutter_poll'),
        bridge.lookup('kd_flutter_shutdown'),
      );
      addTearDown(stop);
      expect(started, isTrue);

      const channel = MethodChannel('kubedesk/texture');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => switch (call.method) {
          'initialize' => library,
          'permissions' => {'applicable': false, 'screenRecording': true, 'accessibility': true},
          _ => throw MissingPluginException(call.method),
        },
      );
      addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
      addTearDown(KdRust.dispose);
      final client = NativeKubeDeskClient(serverAddress: '');
      final dataDir = '${directory.path}/viewer';
      await client.start(dataDir: dataDir).timeout(_wait);
      addTearDown(client.dispose);
      final session = await client
          .connect(
            ConnectRequest(
              peerId: address.split(' listen=').last,
              path: ConnectPath.direct,
              preferredVideoCodec: VideoCodec.vp9,
            ),
          )
          .timeout(_wait);
      final traffic = session.currentStats;
      expect(traffic.path, LinkPath.direct);
      expect(traffic.directRoute, DirectRoute.lan);
      expect(traffic.bytesSent, greaterThan(0));
      expect(traffic.bytesReceived, greaterThan(0));
      expect(session.availableVideoCodecs, contains(VideoCodec.vp9));
      expect(session.preferredVideoCodec, VideoCodec.vp9);
      expect(session.supportsVideoCodecSwitch, isTrue);
      final presentation = session as SessionFramePresentation;
      final displays = session.displayAccess!;
      expect(displays.supportsMultipleDisplays, isTrue);
      final inventory = session.currentDisplays;
      expect(inventory.map((display) => (display.width, display.height)), [(320, 180), (160, 90)]);
      final ids = inventory.map((display) => display.id).toList();
      final next = displays.displayTextureChanges.firstWhere((textures) => textures.length == 2);
      await displays.subscribeDisplays(ids).timeout(_wait);
      final textures = await next.timeout(_wait);
      expect(textures.keys, unorderedEquals(ids));
      expect({...textures.values, session.textureId}, hasLength(3));
      int frames(RemoteDisplay display) {
        final id = displays.textureIdForDisplay(display.id);
        expect(id, textures[display.id]);
        return submitted(id!, display.width, display.height);
      }

      final initial = {for (final display in inventory) display.id: frames(display)};
      await _waitFor(
        () => inventory.every((display) => frames(display) >= initial[display.id]! + 3),
        'both texture callbacks',
      );
      await _waitFor(
        () =>
            presentation.hasPresentedFrame() == true &&
            ids.every((id) => presentation.hasPresentedFrame(displayId: id) == true),
        'first frame on the main texture and on both display textures',
      );
      await _waitFor(
        () => session.currentStats.bytesReceived > traffic.bytesReceived,
        'updated traffic count',
      );
      expect(session.currentStats.codec, 'VP9');
      final alternate = session.availableVideoCodecs
          .where((codec) => codec != VideoCodec.vp9)
          .firstOrNull;
      if (alternate != null) {
        expect(await session.setPreferredVideoCodec(alternate), VideoCodecSwitchResult.sent);
        final name = alternate == VideoCodec.hevc ? 'H265' : alternate.name.toUpperCase();
        await _waitFor(() => session.currentStats.codec == name, 'video in $name');
      }
      expect(await session.setPreferredVideoCodec(VideoCodec.auto), VideoCodecSwitchResult.sent);
      await _waitFor(() => session.currentStats.codec == 'VP9', 'video in VP9');
      expect(session.preferredVideoCodec, VideoCodec.auto);
      final log = File('$dataDir/core/logs/kubedesk.log');
      await _waitFor(() {
        if (!log.existsSync()) return false;
        final lines = log.readAsLinesSync();
        return textures.entries.every((entry) {
          final fields = RegExp(
            ' display_id=${entry.key} texture_id=${entry.value}'
            r' submitted_frames=[1-9]\d* native_fps=([\d.]+) ',
          );
          return lines.any(
            (line) =>
                line.contains('native texture presentation') &&
                (double.tryParse(fields.firstMatch(line)?.group(1) ?? '') ?? 0) > 0,
          );
        });
      }, 'presentation logs for both displays');

      final secondary = inventory.last;
      final remaining = displays.displayTextureChanges.firstWhere(
        (textures) => textures.length == 1,
      );
      await displays.subscribeDisplays([secondary.id]).timeout(_wait);
      expect(await remaining.timeout(_wait), {secondary.id: textures[secondary.id]});
      expect(displays.textureIdForDisplay(inventory.first.id), isNull);
      expect(presentation.hasPresentedFrame(displayId: inventory.first.id), isFalse);
      expect(presentation.hasPresentedFrame(displayId: secondary.id), isTrue);
      final before = frames(secondary);
      await _waitFor(() => frames(secondary) > before, 'frames with only the second display open');
    },
    skip: !Platform.isMacOS || nativeDir == null,
    timeout: const Timeout(Duration(minutes: 1)),
  );
}
