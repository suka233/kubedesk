import 'errors.dart';
import 'models.dart';
import 'session.dart';

/// The local outcome of setting a video preference.
enum VideoCodecSwitchResult {
  /// The request was sent. Observe session statistics for the active codec.
  sent,

  /// Supply the preference in the next [ConnectRequest].
  nextConnection,
}

/// Video codec settings exposed by native and mock sessions.
abstract interface class SessionVideoCodecAccess {
  List<VideoCodec> get availableVideoCodecs;
  VideoCodec get preferredVideoCodec;
  bool get supportsVideoCodecSwitch;
  Future<VideoCodecSwitchResult> setPreferredVideoCodec(VideoCodec codec);
}

extension RemoteSessionVideoCodecs on RemoteSession {
  SessionVideoCodecAccess? get _videoCodecs => switch (this) {
    final SessionVideoCodecAccess access => access,
    _ => null,
  };

  /// Encoders and decoders advertised by both endpoints for manual selection.
  List<VideoCodec> get availableVideoCodecs => _videoCodecs?.availableVideoCodecs ?? const [];

  /// The selected preference. Read [RemoteSession.currentStats] for the actual codec.
  VideoCodec get preferredVideoCodec => _videoCodecs?.preferredVideoCodec ?? VideoCodec.auto;

  /// Whether this session negotiated video codec switching.
  bool get supportsVideoCodecSwitch => _videoCodecs?.supportsVideoCodecSwitch ?? false;

  /// Requests a change for every display. Auto restores the initially negotiated codec.
  /// Recording continues in a new segment when the active codec changes.
  Future<VideoCodecSwitchResult> setPreferredVideoCodec(VideoCodec codec) async {
    final access = _videoCodecs;
    if (access == null) {
      throw const KdError('unsupported', 'Video codec preferences are unavailable');
    }
    return access.setPreferredVideoCodec(codec);
  }
}
