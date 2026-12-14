// Stand-ins for what the other computer sends about the windows of an app: the app's
// icon and the small pictures of its windows, drawn here and encoded as PNGs.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_choice.dart';

/// The icon of an app, as the other computer would send it.
Future<Uint8List> fakeAppIcon() async {
  const size = 128.0;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRRect(
    RRect.fromRectAndRadius(const Rect.fromLTWH(10, 10, 108, 108), const Radius.circular(26)),
    Paint()..color = const Color(0xFFF7C948),
  );
  canvas.drawRRect(
    RRect.fromRectAndRadius(const Rect.fromLTWH(10, 10, 108, 30), const Radius.circular(26)),
    Paint()..color = const Color(0xFFE8A91B),
  );
  for (var i = 0; i < 3; i++) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(30, 56 + i * 20.0, i == 2 ? 44 : 68, 8),
        const Radius.circular(4),
      ),
      Paint()..color = Colors.white.withValues(alpha: 0.9),
    );
  }
  final image = await recorder.endRecording().toImage(size.toInt(), size.toInt());
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

/// The small picture of a window: a title bar and a few lines of content, in [tint].
Future<Uint8List> fakeThumbnail(Color tint, {int width = 160, int height = 100}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final w = width.toDouble();
  final h = height.toDouble();
  canvas.drawRect(Rect.fromLTWH(0, 0, w, h), Paint()..color = const Color(0xFFFFFFFF));
  canvas.drawRect(Rect.fromLTWH(0, 0, w, 14), Paint()..color = tint);
  for (var i = 0; i < 3; i++) {
    canvas.drawCircle(
      Offset(8 + i * 9, 7),
      2.5,
      Paint()..color = Colors.white.withValues(alpha: 0.8),
    );
  }
  for (var i = 0; i < 5; i++) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(12, 26 + i * 13.0, i.isEven ? w - 40 : w - 70, 6),
        const Radius.circular(3),
      ),
      Paint()..color = tint.withValues(alpha: i == 0 ? 0.55 : 0.22),
    );
  }
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

/// Windows without thumbnails, the one with [front] in front.
List<RemoteAppWindowChoice> plainWindows(List<String> titles, {int front = 0}) => [
  for (var i = 0; i < titles.length; i++)
    RemoteAppWindowChoice(windowId: 10 + i, title: titles[i], frontmost: i == front),
];
