import 'dart:async';

import '../api/assistance.dart';
import '../api/errors.dart';

/// In-memory assistance behavior for previews; it never creates recordings or affects the OS.
mixin MockSessionAssistance implements SessionAssistance {
  final _assistanceEvents = StreamController<AssistanceState>.broadcast();
  final _permissionEvents = StreamController<Set<SessionPermission>>.broadcast();
  AssistanceState _assistance = const AssistanceState();
  Set<SessionPermission> _grants = Set.of(SessionPermission.values)
    ..remove(SessionPermission.camera);
  bool _assistanceClosed = false;
  String _recordingStem = '';
  int _recordingPart = 1;
  bool get supportsMockPrivacy;

  /// Whether timers may run (previews); tests keep every delay short.
  bool get mockAnimated;

  /// How long a restart with reconnect keeps `waitingRestart` set.
  Duration get mockRestartDelay;

  /// Ends the session the way the remote side would (`remote`, `timeout`).
  void mockEndSession(String reason);

  /// When set, a restart with reconnect waits for it instead of the delay, so
  /// a test decides when the other computer is back.
  Future<void>? mockRestartGate;

  /// Whether privacy mode currently also blocks the host's keyboard and mouse.
  bool get mockPrivacyBlocksInput => _assistance.privacyBlocksInput;

  @override
  AssistanceState get assistanceState => _assistance;
  @override
  Stream<AssistanceState> get assistanceChanges => _assistanceEvents.stream;
  @override
  Set<SessionPermission> get grantedPermissions => Set.unmodifiable(_grants);
  @override
  Stream<Set<SessionPermission>> get permissionChanges => _permissionEvents.stream;

  void _require(SessionPermission permission) {
    if (_assistanceClosed) throw const KdError('closed', 'Session ended');
    if (!_grants.contains(permission)) throw const KdError('rejected', 'Permission was revoked');
  }

  void _emit({
    bool? audio,
    double? volume,
    bool? privacy,
    bool? blocksInput,
    String? path,
    bool clearPath = false,
    bool? required,
    bool? waiting,
  }) {
    _assistance = AssistanceState(
      audioEnabled: audio ?? _assistance.audioEnabled,
      volume: volume ?? _assistance.volume,
      privacyEnabled: privacy ?? _assistance.privacyEnabled,
      privacyBlocksInput: privacy == false ? false : blocksInput ?? _assistance.privacyBlocksInput,
      recordingPath: clearPath ? null : path ?? _assistance.recordingPath,
      recordingRequired: required ?? _assistance.recordingRequired,
      waitingRestart: waiting ?? _assistance.waitingRestart,
    );
    if (!_assistanceEvents.isClosed) _assistanceEvents.add(_assistance);
  }

  /// Simulates an authenticated host replacing the complete grant set.
  void simulatePermissions(Set<SessionPermission> permissions) {
    _grants = Set.of(permissions);
    if (!_grants.contains(SessionPermission.audio)) _emit(audio: false);
    if (!_grants.contains(SessionPermission.privacy)) _emit(privacy: false);
    _permissionEvents.add(grantedPermissions);
  }

  /// Pretends the host's policy demands a recording: starts one at a policy
  /// path when none runs yet, then forbids stopping it.
  void simulateRecordingPolicy() {
    if (_assistance.recordingPath == null) _startRecording('policy-recording.webm');
    _emit(required: true);
  }

  /// Enables a mandatory recording policy only after a destination is supplied.
  void simulateRecordingRequired() {
    if (_assistance.recordingPath == null) {
      throw const KdError('rejected', 'Recording destination is required');
    }
    _emit(required: true);
  }

  @override
  Future<void> setAudio({required bool enabled, double? volume}) async {
    if (enabled) _require(SessionPermission.audio);
    if (volume != null && (!volume.isFinite || volume < 0 || volume > 1)) {
      throw const KdError('invalid_argument', 'Volume must be between zero and one');
    }
    _emit(audio: enabled, volume: volume);
  }

  @override
  Future<void> setPrivacy({required bool enabled, bool blockLocalInput = false}) async {
    _require(SessionPermission.privacy);
    if (!supportsMockPrivacy) throw const KdError('unsupported', 'Privacy mode requires Windows');
    _emit(privacy: enabled, blocksInput: enabled && blockLocalInput);
  }

  @override
  Future<void> power(RemotePowerAction action, {bool reconnect = false}) async {
    _require(SessionPermission.restart);
    if (reconnect && action != RemotePowerAction.restart) {
      throw const KdError('invalid_argument', 'Reconnect requires restart');
    }
    if (reconnect) {
      _emit(waiting: true);
      await (mockRestartGate ?? Future<void>.delayed(mockRestartDelay));
      if (!_assistanceClosed) _emit(waiting: false);
    } else if (action != RemotePowerAction.lock && mockAnimated) {
      // Animated previews end the session as a real sign-out or restart would.
      Timer(const Duration(milliseconds: 1500), () => mockEndSession('remote'));
    }
  }

  @override
  Future<void> startRecording(String path) async {
    _require(SessionPermission.view);
    if (path.isEmpty || _assistance.recordingPath != null) {
      throw const KdError('invalid_argument', 'Choose a new recording path');
    }
    _startRecording(path);
  }

  void _startRecording(String path) {
    _recordingStem = path.replaceFirst(RegExp(r'\.[^./\\]+$'), '');
    _recordingPart = 1;
    _emit(path: path);
  }

  /// Advances the simulated recording when a new codec starts.
  void mockSplitRecording(String extension) {
    if (_assistance.recordingPath != null) {
      _emit(path: '$_recordingStem-${++_recordingPart}.$extension');
    }
  }

  @override
  Future<void> stopRecording() async {
    if (_assistance.recordingRequired) {
      throw const KdError('rejected', 'Recording is required by host policy');
    }
    _emit(clearPath: true);
  }

  void disposeAssistance() {
    _assistanceClosed = true;
    _emit(audio: false, privacy: false, waiting: false, clearPath: true);
    unawaited(_assistanceEvents.close());
    unawaited(_permissionEvents.close());
  }
}
