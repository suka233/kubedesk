import 'package:flutter_test/flutter_test.dart';

import 'windows_texture_soak.dart';

Map<String, Object?> counts({
  required int native,
  int uploads = 0,
  int pixels = 0,
  int cpuSubmitted = 0,
}) => {
  'nativeConsumed': native,
  'cpuUploadConsumed': uploads,
  'pixelBufferConsumed': pixels,
  'cpuSubmittedAfterNative': cpuSubmitted,
};

void main() {
  test('reports actual raster FPS and ignores CPU frames from before measurement', () {
    final interval = RasterInterval(
      counts(native: 420, uploads: 30),
      counts(native: 1008, uploads: 30),
      const Duration(seconds: 10),
    );
    expect(interval.path, 'dxgi_shared');
    expect(interval.fps, 58.8);
    expect(interval.pathFailure(expectNative: true), isNull);
  });

  test('a CPU frame between native frames is still a soak failure', () {
    final interval = RasterInterval(
      counts(native: 420, uploads: 30),
      counts(native: 1008, uploads: 31),
      const Duration(seconds: 10),
    );
    expect(interval.path, 'dxgi_shared+cpu_upload');
    expect(interval.pathFailure(expectNative: true), contains('to CPU during the soak'));
  });

  test('a replacement CPU pixel buffer stays visible in the interval totals', () {
    final interval = RasterInterval(
      counts(native: 420, uploads: 30),
      counts(native: 420, uploads: 30, pixels: 250),
      const Duration(seconds: 10),
    );
    expect(interval.path, 'cpu_pixel_buffer');
    expect(interval.fps, 25);
    expect(interval.pathFailure(expectNative: true), contains('to CPU during the soak'));
  });

  test('detects a late CPU fallback before its first frame reaches raster', () {
    final interval = RasterInterval(
      counts(native: 420),
      counts(native: 420, cpuSubmitted: 1),
      const Duration(seconds: 10),
    );
    expect(interval.path, 'idle');
    expect(interval.fps, 0);
    expect(interval.pathFailure(expectNative: true), contains('to CPU during the soak'));
  });

  test('the VP9 test expects CPU uploads and an idle interval preserves its path check', () {
    final prior = counts(native: 0, uploads: 300);
    final uploads = RasterInterval(
      prior,
      counts(native: 0, uploads: 600),
      const Duration(seconds: 10),
    );
    expect(uploads.path, 'cpu_upload');
    expect(uploads.pathFailure(expectNative: false), isNull);
    final idle = RasterInterval(prior, prior, const Duration(seconds: 10));
    expect(idle.path, 'idle');
    expect(idle.fps, 0);
    expect(idle.pathFailure(expectNative: true), isNull);
  });
}
