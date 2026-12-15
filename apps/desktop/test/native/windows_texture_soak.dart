import 'dart:io';

import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_texture/kd_texture.dart';
import 'package:kubedesk_desktop/main.dart' as desktop;
import 'package:kubedesk_desktop/windowing/workspace.dart';

Future<void> main() async {
  final env = Platform.environment;
  final directory = env['KD_DATA_DIR']!;
  final status = File('$directory/soak-status.txt');
  final stop = File('$directory/soak-stop');
  try {
    final codec = VideoCodec.values.byName(env['KD_TEXTURE_SOAK_CODEC']!);
    final endpoint = env['KD_TEXTURE_SOAK_ENDPOINT']!;
    final minFps = double.parse(env['KD_TEXTURE_SOAK_MIN_FPS']!);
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
    await session.setQuality(const QualityPreset.custom(fps: 60, kbps: 24_000));
    final warmup = Stopwatch()..start();
    var baseline = await KdTexture.diagnostics();
    while (warmup.elapsed < const Duration(seconds: 10) || baseline['consumed'] as int == 0) {
      if (warmup.elapsed >= const Duration(seconds: 30)) {
        throw StateError('The Flutter rasterizer did not consume video');
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
      baseline = await KdTexture.diagnostics();
    }
    final surfaces = baseline['sharedSurfacesCreated'] as int;
    final consumed = baseline['consumed'] as int;
    final nativeConsumed = baseline['nativeConsumed'] as int;
    if (surfaces == 0 ||
        surfaces > (baseline['textures'] as int) ||
        (codec == VideoCodec.vp9 ? nativeConsumed != 0 : nativeConsumed == 0)) {
      throw StateError(
        'Expected a shared surface per active texture for ${codec.name}: $baseline',
      );
    }
    final measurement = Stopwatch()..start();
    await status.writeAsString('ready', flush: true);
    while (!await stop.exists()) {
      if (session.currentState.kind == SessionStateKind.closed) {
        throw StateError('The video session closed during the soak');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final counters = await KdTexture.diagnostics();
    final frames = (counters['consumed'] as int) - consumed;
    final nativeFrames = (counters['nativeConsumed'] as int) - nativeConsumed;
    final fps = frames / (measurement.elapsedMicroseconds / Duration.microsecondsPerSecond);
    if (counters['sharedSurfacesCreated'] != surfaces ||
        (codec == VideoCodec.vp9 ? nativeFrames != 0 : nativeFrames != frames)) {
      throw StateError(
        'The rasterizer changed surfaces or presentation paths: $counters',
      );
    }
    if (fps < minFps) {
      throw StateError(
        'Raster FPS was ${fps.toStringAsFixed(1)} across $frames frames',
      );
    }
    await session.close();
    final after = await KdTexture.diagnostics();
    if (after['textures'] != 0) {
      throw StateError('Texture registrations remained after close: $after');
    }
    await status.writeAsString(
      'pass frames=$frames native=$nativeFrames raster_fps=${fps.toStringAsFixed(1)}',
      flush: true,
    );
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
