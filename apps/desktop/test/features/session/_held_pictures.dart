import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

/// A mock Mac whose main picture only changes when the test says so, as a real
/// other computer needs seconds to send the first picture of a new screen. It
/// also records the pointer input it gets, as it is sent.
class HeldPictureMac extends MockRemoteSession {
  HeldPictureMac({
    super.options = const MockOptions.test(remoteVirtualDisplays: true),
    super.peerId = 'office-mac',
  }) : super(
         sessionId: 'mac-1',
         peerName: 'Office Mac',
         peerPlatform: DevicePlatform.macos,
       );

  ui.Image? _held;

  /// Where the pointer was put, in the pixels of the display it is on.
  final moves = <Offset>[];

  /// The buttons that were pressed or let go: `left down`, `left up`.
  final buttons = <String>[];

  /// While set, a request to start matching has been carried out (the screen is
  /// there) but is not answered until it completes.
  Completer<void>? startAnswer;

  /// While set, a request for a new size is not carried out until it completes.
  Completer<void>? resizeAnswer;

  final resized = <MatchWindowSize>[];
  final started = <MatchWindowSize>[];
  int ended = 0;

  /// The picture of the screen as the controller has it: what the test last
  /// gave, and not what the mock draws.
  @override
  ui.Image? get latestFrame => _held ?? super.latestFrame;

  /// From now on this is the picture, and the viewer is told that one came.
  void show(ui.Image image) {
    _held?.dispose();
    _held = image;
    debugRenderFrame();
  }

  /// Keeps the picture there is now until [show] or [release].
  void freeze() {
    _held?.dispose();
    _held = super.latestFrame?.clone();
  }

  /// The pictures the mock draws are the pictures again.
  void release() {
    _held?.dispose();
    _held = null;
    debugRenderFrame();
  }

  @override
  Future<MatchedDisplay> startMatchWindow(MatchWindowSize size) async {
    started.add(size);
    final matched = await super.startMatchWindow(size);
    await startAnswer?.future;
    return matched;
  }

  @override
  Future<void> endMatchWindow() {
    ended++;
    return super.endMatchWindow();
  }

  @override
  Future<MatchedDisplay> resizeMatchWindow(MatchWindowSize size) async {
    resized.add(size);
    await resizeAnswer?.future;
    return super.resizeMatchWindow(size);
  }

  @override
  void sendMouseMove(double x, double y) {
    moves.add(Offset(x, y));
    super.sendMouseMove(x, y);
  }

  @override
  void sendMouseButton(MouseButton button, bool down) {
    buttons.add('${button.name} ${down ? 'down' : 'up'}');
    super.sendMouseButton(button, down);
  }
}

/// A picture of one colour, [width] x [height] pixels.
ui.Image solidPicture(Color color, int width, int height) {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = picture.toImageSync(width, height);
  picture.dispose();
  return image;
}
