import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/src/mock/mock_demo_desktop.dart';
import 'package:kd_bridge/src/mock/mock_desktop.dart';

/// Paints the demonstration desktop for every system and language. Set
/// KD_PREVIEW_DIR and KD_MEDIA_FONT to also write the pictures as PNG files.
void main() {
  final output = Platform.environment['KD_PREVIEW_DIR'];
  final font = Platform.environment['KD_MEDIA_FONT'];

  testWidgets('every system and language paints a desktop', (tester) async {
    if (output != null && font != null) {
      await tester.runAsync(() async {
        final data = ByteData.sublistView(File(font).readAsBytesSync());
        await (FontLoader('Preview Sans')..addFont(Future.value(data))).load();
      });
    }
    for (final platform in [DevicePlatform.macos, DevicePlatform.windows, DevicePlatform.linux]) {
      for (final chinese in [true, false]) {
        final painter = DemoDesktop(
          chinese: chinese,
          platform: platform,
          fontFamily: output == null ? null : 'Preview Sans',
        );
        for (final (index, size) in [
          (0, const ui.Size(1920, 1080)),
          (1, const ui.Size(1440, 900)),
        ]) {
          final scene = DesktopScene(size: size, displayIndex: index)
            ..now = DateTime.utc(2026, 11, 24, 10, 8)
            ..mouse = const ui.Offset(1500, 420);
          scene.demo.selectedFile = 1;
          final recorder = ui.PictureRecorder();
          painter.paint(ui.Canvas(recorder), scene);
          final picture = recorder.endRecording();
          final image = await tester.runAsync(
            () => picture.toImage(size.width.toInt(), size.height.toInt()),
          );
          expect(image!.width, size.width.toInt());
          if (output != null) {
            await tester.runAsync(() async {
              final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
              File('$output/${platform.name}-${chinese ? 'zh' : 'en'}-$index.png')
                ..createSync(recursive: true)
                ..writeAsBytesSync(bytes!.buffer.asUint8List());
            });
          }
          picture.dispose();
        }
      }
    }
  });
}
