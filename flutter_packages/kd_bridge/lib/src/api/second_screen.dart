import 'dart:ui';

import 'cast.dart';
import 'client.dart';
import 'models.dart';
import 'session.dart';

enum SecondScreenSide { left, right, top, bottom }

enum SecondScreenRole { host, display }

enum SecondScreenPhase { connecting, waitingApproval, live, reconnecting, ended }

/// Contact and hover transitions for a single pen.
enum PenPhase { hover, down, move, up, cancel, leave }

/// One pen sample in the remote display's physical pixels.
class PenSample {
  const PenSample(this.position, this.phase, {this.pressure, this.tiltX, this.tiltY});

  final Offset position;
  final PenPhase phase;

  /// Normalized pressure in the range 0 through 1, when available.
  final double? pressure;

  /// Degrees from the perpendicular toward the right and bottom of the screen.
  final int? tiltX;
  final int? tiltY;
}

/// Optional native pen input for a dedicated display session.
abstract interface class SecondScreenPenAccess {
  /// True when the host negotiated pen input. Other hosts use ordinary mouse input.
  bool get supportsPen;

  /// Sends one ordered sample on the session's input channel.
  void sendPen(PenSample sample);
}

class SecondScreenHostSupport {
  const SecondScreenHostSupport({required this.supported, this.reason});

  final bool supported;

  /// noDriver, osTooOld, disabledInSettings, unsupportedPlatform, or policyDenied.
  final String? reason;
}

/// A snapshot of the host's applied layout and the local viewing session.
class SecondScreenSession {
  const SecondScreenSession({
    required this.id,
    required this.role,
    required this.peerId,
    required this.peerName,
    required this.side,
    required this.pixelWidth,
    required this.pixelHeight,
    required this.scale,
    required this.phase,
    required this.currentPhase,
    required this._setSide,
    required this._stop,
    this.session,
    this.endReason,
    this.sas,
    this.refreshHz,
    this.physicalDisplayId,
    this._updateScreen,
    this._pinWindow,
    this._unpinWindow,
  });

  final String id;
  final SecondScreenRole role;
  final String peerId;
  final String peerName;
  final SecondScreenSide side;
  final int pixelWidth;
  final int pixelHeight;
  final double scale;

  /// Refresh rate applied to the virtual monitor, when reported by the host.
  final int? refreshHz;
  final Stream<SecondScreenPhase> phase;
  final SecondScreenPhase currentPhase;
  final String? endReason;
  final RemoteSession? session;

  /// Six digits to compare with the other device while waiting for its approval.
  final String? sas;

  /// An assigned physical monitor for a companion window, if one is required.
  final int? physicalDisplayId;

  final Future<void> Function(SecondScreenSide) _setSide;
  final Future<void> Function() _stop;
  final Future<void> Function(CastScreen?, ({double x, double y})?)? _updateScreen;
  final Future<void> Function(String)? _pinWindow;
  final Future<void> Function()? _unpinWindow;

  /// Moves the display relative to the host's primary monitor. Host role only.
  Future<void> setSide(SecondScreenSide side) => _setSide(side);
  Future<void> stop() => _stop();

  /// Updates the display mode after rotation or a move to another monitor.
  Future<void> updateScreen({CastScreen? screen, ({double x, double y})? center}) async {
    await _updateScreen?.call(screen, center);
  }

  /// Pins the owned window and excludes it from capture before showing video.
  Future<void> pinWindow(String title) async => _pinWindow?.call(title);

  /// Releases the capture exclusion after the playback window has closed.
  Future<void> unpinWindow() async => _unpinWindow?.call();
}

abstract class SecondScreenApi {
  SecondScreenHostSupport get hostSupport;
  Stream<SecondScreenHostSupport> get hostSupportChanges;

  ClientAttempt<SecondScreenSession> useAsSecondScreen(
    CastTarget target, {
    SecondScreenSide side = SecondScreenSide.right,
    String? code,
  });

  ClientAttempt<SecondScreenSession> becomeSecondScreen(
    ConnectRequest request, {
    SecondScreenSide side = SecondScreenSide.right,
  });

  /// Current sessions, with a terminal snapshot on the update where a session ends.
  Stream<List<SecondScreenSession>> get sessions;

  /// Reads the saved placement for a device whose authenticated fingerprint is known.
  Future<SecondScreenSide> preferredSide(String fingerprint) async => SecondScreenSide.right;
}
