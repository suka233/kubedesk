import 'package:flutter/widgets.dart';

/// Where a scanner is in its life.
enum ScannerStatus {
  /// Not running: before the first start, or paused in the background.
  stopped,

  /// Opening the camera.
  starting,

  /// The preview runs and codes are being read.
  ready,

  /// The user did not allow camera access.
  denied,

  /// The device has no camera.
  noCamera,

  /// The camera could not be opened (busy, driver error).
  failed,
}

/// Source of decoded QR texts. The scan page only talks to this interface, so
/// tests drive it with a fake and the app uses the camera.
///
/// Listeners are notified when [status], [torchSupported] or [torchOn] change.
abstract class QrScannerBackend extends ChangeNotifier {
  ScannerStatus get status;

  /// Whether the flashlight can be switched. Meaningful once [status] is ready.
  bool get torchSupported;
  bool get torchOn;

  /// Texts of the codes read, each reported once per burst of sightings.
  Stream<String> get codes;

  /// Opens the camera. Safe to call again after [stop] or after a failure.
  Future<void> start();

  /// Releases the camera (the page is in the background).
  Future<void> stop();
  Future<void> setTorch({required bool on});

  /// The live picture; only valid while [status] is [ScannerStatus.ready].
  Widget buildPreview(BuildContext context);
}
