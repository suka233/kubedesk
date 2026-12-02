import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_texture/kd_texture.dart';

void main() {
  const channel = MethodChannel('kubedesk/texture');
  final calls = <MethodCall>[];
  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });
  });

  testWidgets('native cursor receives pixels, hotspot and bitmap scale', (
    tester,
  ) async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const ui.Color(0x80FF0000), ui.BlendMode.src);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(2, 1);
    picture.dispose();
    addTearDown(image.dispose);

    await tester.runAsync(() async {
      await KdTexture.setCursor(
        image: image,
        hotspot: const ui.Offset(1, 0),
        imageScale: 2,
      );
      await KdTexture.restoreCursor();
    });
    expect(calls.map((call) => call.method), ['setCursor', 'restoreCursor']);
    expect(calls.first.arguments, {
      'width': 2,
      'height': 1,
      'hotspotX': 1,
      'hotspotY': 0,
      'imageScale': 2.0,
      'rgba': [128, 0, 0, 128, 128, 0, 0, 128],
    });

    // Restoring during pixel conversion supersedes a pending custom cursor.
    calls.clear();
    await tester.runAsync(() async {
      final pending = KdTexture.setCursor(
        image: image,
        hotspot: ui.Offset.zero,
      );
      await KdTexture.restoreCursor();
      await pending;
    });
    expect(calls.map((call) => call.method), ['restoreCursor']);
  });
}
