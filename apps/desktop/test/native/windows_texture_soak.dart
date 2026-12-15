import 'dart:convert';
import 'dart:io';

import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_texture/kd_texture.dart';
import 'package:kubedesk_desktop/main.dart' as desktop;
import 'package:kubedesk_desktop/windowing/workspace.dart';

const _samplePeriod = Duration(seconds: 10);

/// Raster counters are monotonic across texture registration changes.
final class RasterInterval {
  RasterInterval(this.before, this.after, this.duration);

  final Map<String, Object?> before;
  final Map<String, Object?> after;
  final Duration duration;

  int delta(String name) => (after[name] as int) - (before[name] as int);
  int get native => delta('nativeConsumed');
  int get uploads => delta('cpuUploadConsumed');
  int get pixels => delta('pixelBufferConsumed');
  int get frames => native + uploads + pixels;
  double get fps => frames * Duration.microsecondsPerSecond / duration.inMicroseconds;

  String get path {
    final paths = [
      if (native > 0) 'dxgi_shared',
      if (uploads > 0) 'cpu_upload',
      if (pixels > 0) 'cpu_pixel_buffer',
    ];
    return paths.isEmpty ? 'idle' : paths.join('+');
  }

  String? pathFailure({required bool expectNative}) {
    final cpuSubmissions = delta('cpuSubmittedAfterNative');
    if (expectNative && (cpuSubmissions > 0 || uploads > 0 || pixels > 0)) {
      return 'Switched from native D3D11 presentation to CPU during the soak '
          '(path=$path native=$native cpu_submitted=$cpuSubmissions '
          'cpu_upload=$uploads cpu_pixel_buffer=$pixels).';
    }
    if (!expectNative && (native > 0 || pixels > 0)) {
      return 'Expected CPU uploads to the shared surface, observed $path.';
    }
    return null;
  }

  Map<String, Object?> report(int index, Duration elapsed) => {
    'sample': index,
    'elapsed_seconds': elapsed.inMicroseconds / Duration.microsecondsPerSecond,
    'presentation_path': path,
    'raster_fps': fps,
    'native_frames': native,
    'cpu_upload_frames': uploads,
    'cpu_pixel_frames': pixels,
    'cpu_submitted_after_native': delta('cpuSubmittedAfterNative'),
    'superseded': delta('superseded'),
    'upload_timeouts': delta('uploadTimeouts'),
    'upload_blocked': delta('uploadBlocked'),
    'max_upload_us': after['maxUploadUs'],
  };
}

Future<void> main() async {
  final env = Platform.environment;
  final directory = env['KD_DATA_DIR']!;
  final status = File('$directory/soak-status.txt');
  final stop = File('$directory/soak-stop');
  final raster = File('$directory/soak-raster.jsonl');
  try {
    final codec = VideoCodec.values.byName(env['KD_TEXTURE_SOAK_CODEC']!);
    final expectNative = codec != VideoCodec.vp9;
    final endpoint = env['KD_TEXTURE_SOAK_ENDPOINT']!;
    final minFps = double.parse(env['KD_TEXTURE_SOAK_MIN_FPS']!);
    final kbps = int.parse(env['KD_TEXTURE_SOAK_KBPS'] ?? '24000');
    await desktop
        .launchDesktop(
          initialConnection: ConnectRequest(
            peerId: endpoint,
            path: ConnectPath.direct,
            viewOnly: true,
            preferredVideoCodec: codec,
          ),
        )
        .timeout(const Duration(seconds: 60));
    final session = Workspace.instance.mainWindow.sessionTabs.single.session!;
    await session.setQuality(QualityPreset.custom(fps: 60, kbps: kbps));
    final warmup = Stopwatch()..start();
    final warmupStart = await KdTexture.diagnostics();
    var baseline = warmupStart;
    while (true) {
      final warm = RasterInterval(warmupStart, baseline, warmup.elapsed);
      if (expectNative && (baseline['cpuSubmittedAfterNative'] as int) > 0) {
        throw StateError(
          'Switched from native D3D11 presentation to CPU during warmup (path=${warm.path}).',
        );
      }
      if (!expectNative) {
        final failure = warm.pathFailure(expectNative: false);
        if (failure != null) throw StateError(failure);
      }
      if (warmup.elapsed >= _samplePeriod && (expectNative ? warm.native > 0 : warm.uploads > 0)) {
        break;
      }
      if (warmup.elapsed >= const Duration(seconds: 30)) {
        final expected = expectNative
            ? 'native D3D11 presentation'
            : 'CPU uploads to the shared surface';
        throw StateError(
          'The rasterizer did not reach $expected for ${codec.name} (path=${warm.path}).',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
      baseline = await KdTexture.diagnostics();
    }
    final surfaces = baseline['sharedSurfacesCreated'] as int;
    if (surfaces == 0 || surfaces > (baseline['textures'] as int)) {
      throw StateError('Expected a shared surface per active texture for ${codec.name}: $baseline');
    }
    final measurement = Stopwatch()..start();
    await raster.writeAsString(
      '${jsonEncode({
        'sample': 0,
        'elapsed_seconds': 0,
        'presentation_path': expectNative ? 'dxgi_shared' : 'cpu_upload',
      })}\n',
      flush: true,
    );
    await status.writeAsString('ready', flush: true);

    var previous = baseline;
    var previousTime = Duration.zero;
    var nextSample = _samplePeriod;
    var index = 0;
    while (true) {
      if (session.currentState.kind == SessionStateKind.closed) {
        throw StateError('The video session closed during the soak');
      }
      final stopping = await stop.exists();
      if (!stopping && measurement.elapsed < nextSample) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        continue;
      }
      final counters = await KdTexture.diagnostics();
      final elapsed = measurement.elapsed;
      final interval = RasterInterval(previous, counters, elapsed - previousTime);
      final failure = interval.pathFailure(expectNative: expectNative);
      if (!stopping || elapsed >= nextSample || failure != null) {
        await raster.writeAsString(
          '${jsonEncode(interval.report(++index, elapsed))}\n',
          mode: FileMode.append,
          flush: true,
        );
      }
      if (failure != null) throw StateError('${elapsed.inSeconds}s: $failure');
      if (counters['sharedSurfacesCreated'] != surfaces) {
        throw StateError('The rasterizer replaced a shared surface during the soak: $counters');
      }
      if (stopping) {
        final total = RasterInterval(baseline, counters, elapsed);
        final fps = total.fps.toStringAsFixed(1);
        if (total.fps < minFps) {
          throw StateError('Raster FPS was $fps across ${total.frames} frames');
        }
        await session.close();
        final after = await KdTexture.diagnostics();
        if (after['textures'] != 0) {
          throw StateError('Texture registrations remained after close: $after');
        }
        await status.writeAsString(
          'pass frames=${total.frames} path=${total.path} raster_fps=$fps',
          flush: true,
        );
        break;
      }
      previous = counters;
      previousTime = elapsed;
      nextSample += _samplePeriod;
    }
  } on Object catch (error, stack) {
    await status.writeAsString('fail $error\n$stack', flush: true);
  }
  // Keep the engine available for one GPU memory sample after session close.
  final exit = File('$directory/soak-exit');
  final wait = Stopwatch()..start();
  while (!await exit.exists() && wait.elapsed < const Duration(seconds: 30)) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  await Workspace.instance.host.quit();
}
