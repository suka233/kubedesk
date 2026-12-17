import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_mobile/shell/screen_awake.dart';

/// Records what the app tells the platform about the presentation of the window: the one
/// request that carries both the low-latency setting and keeping the screen awake.
class PresentationCalls {
  /// Every request so far: low-latency, and keep awake.
  final calls = <({bool lowLatency, bool keepAwake})>[];

  /// The refresh rate the platform answers with.
  double? rate = 60;

  /// Throws on every request, the way a platform without the plugin does.
  bool missing = false;

  static const _channel = MethodChannel('kubedesk/texture');

  /// The keep-awake of every request, in order.
  List<bool> get awake => [for (final call in calls) call.keepAwake];

  void install() {
    ScreenAwake.reset();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async {
        if (missing) throw MissingPluginException();
        if (call.method != 'mobilePresentation') return null;
        final args = call.arguments as Map;
        calls.add((lowLatency: args['lowLatency'] as bool, keepAwake: args['keepAwake'] as bool));
        return rate;
      },
    );
  }

  void remove() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      null,
    );
    ScreenAwake.reset();
  }
}

/// Installs a [PresentationCalls] for the test that is set up, and takes it away afterwards.
PresentationCalls recordPresentation() {
  final recorder = PresentationCalls()..install();
  addTearDown(recorder.remove);
  return recorder;
}
