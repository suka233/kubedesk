import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import '../api/account.dart';
import '../api/annotation.dart';
import '../api/app_view.dart';
import '../api/assistance.dart';
import '../api/camera.dart';
import '../api/cast.dart';
import '../api/client.dart';
import '../api/collaboration.dart';
import '../api/connect_targets.dart';
import '../api/control_switch.dart';
import '../api/display.dart';
import '../api/errors.dart';
import '../api/group_chat.dart';
import '../api/host_platform.dart';
import '../api/host_security.dart';
import '../api/kvm.dart';
import '../api/maintenance.dart';
import '../api/models.dart';
import '../api/proxy.dart';
import '../api/qr.dart';
import '../api/second_screen.dart';
import '../api/session.dart';
import '../api/virtual_display_driver.dart';
import '../api/voice.dart';
import '../api/windows_install.dart';
import '../api/windows_sessions.dart';
import '../api/workspace.dart';
import '../recent_targets.dart';
import 'mock_account.dart';
import 'mock_agent.dart';
import 'mock_camera.dart';
import 'mock_cast.dart';
import 'mock_client_assistance.dart';
import 'mock_collaboration.dart';
import 'mock_demo.dart';
import 'mock_elevation.dart';
import 'mock_files.dart';
import 'mock_group_chat.dart';
import 'mock_host_security.dart';
import 'mock_kvm.dart';
import 'mock_maintenance.dart';
import 'mock_options.dart';
import 'mock_qr.dart';
import 'mock_second_screen.dart';
import 'mock_session.dart';
import 'mock_social.dart';
import 'mock_virtual_display_driver.dart';
import 'mock_voice.dart';

/// Connection request waiting for a local decision (mock).
class MockIncomingRequest implements IncomingRequest, IncomingCollaborationAccess {
  MockIncomingRequest._(
    this._client, {
    required this.controllerName,
    required this.controllerId,
    required this.fingerprint,
    required this.sas,
    required this.firstContact,
    required this.requestedPermissions,
    required this.expiresAt,
    required this.onlineParticipants,
  });

  final MockKubeDeskClient _client;

  @override
  final String controllerName;
  @override
  final String controllerId;
  @override
  final String fingerprint;
  @override
  final String sas;
  @override
  final bool firstContact;
  @override
  final Set<Permission> requestedPermissions;
  @override
  final DateTime expiresAt;
  @override
  final List<OnlineCollaborationParticipant> onlineParticipants;

  bool? _approved;
  Set<Permission> _granted = const {};
  bool _expired = false;
  Timer? _expiry;
  final _closed = Completer<void>();

  @override
  Future<void> get closed => _closed.future;

  /// null while undecided, then true (approved) or false (rejected/expired).
  bool? get approved => _approved;

  /// Permissions passed to [approve]; empty before approval.
  Set<Permission> get granted => _granted;

  /// True when nobody answered before [expiresAt] (animated mode only).
  bool get expired => _expired;

  @override
  Future<void> approve(Set<Permission> granted) async {
    if (_approved != null) return;
    _granted = Set.unmodifiable(granted);
    _finish(true);
    _client._onApproved(this);
  }

  @override
  Future<void> reject() async {
    _finish(false);
  }

  /// Simulates the controller abandoning an unanswered request.
  void simulateWithdrawal() => _finish(false);

  void _finish(bool approved) {
    if (_approved != null) return;
    _expiry?.cancel();
    _approved = approved;
    _client._pendingApprovals.remove(this);
    _closed.complete();
  }
}

/// Client with no backend: every call is answered by in-memory fakes.
///
/// Peer IDs given to [connect] script the outcome (case-insensitive):
/// `offline`, `notfound`/`nf`, `pw*` (needs a fixed or one-time password), `reject`,
/// `timeout`, `keychanged`, `ratelimit`, `network`, `srvkey`, `slow`; any other
/// ID connects.
class MockKubeDeskClient extends KubeDeskClient
    with
        MockClientAssistance,
        MockHostSecurity,
        MockHostAgentAccess,
        MockAccountService,
        MockHostElevation
    implements
        HostPanel,
        HostPlatformSupportAccess,
        HostCollaborationProvider,
        HostGroupChatProvider,
        HostAnnotationAccess,
        HostVirtualDisplayAccess,
        HostMatchWindowAccess,
        HostAppViewAccess,
        ConnectTargets,
        DesktopMaintenanceClient,
        DefaultServerClient,
        WindowsInstallAccess,
        VirtualDisplayDriverAccess,
        VoiceClient,
        CameraClient,
        ControlSwitchAccess {
  late final MockCast mockCast = MockCast(options, _incoming.add);
  @override
  CastApi get cast => mockCast;

  late final MockSecondScreen mockSecondScreen = MockSecondScreen(options);
  late final mockVirtualDisplayDriver = MockVirtualDisplayDriver(
    options.stepDelay,
    mockSecondScreen.simulateHostSupport,
  );

  @override
  VirtualDisplayDriverApi get virtualDisplayDriver => mockVirtualDisplayDriver;
  @override
  SecondScreenApi get secondScreen => mockSecondScreen;

  late final MockHostCollaboration mockHostCollaboration = MockHostCollaboration(
    platform: CollaborationPlatform.values.byName(options.platform.name),
    microphonePermission: () => _voice.permission,
  );

  @override
  HostCollaborationAccess get hostCollaborationAccess => mockHostCollaboration;

  late final mockGroupChat = MockGroupChat(
    () => mockHostCollaboration.room.state,
    host: true,
    canSend: () => _hostSessions.isNotEmpty,
  );

  @override
  GroupChatAccess get hostGroupChatAccess => mockGroupChat;

  /// Providing a maintenance mock enables simulated desktop update checks.
  MockKubeDeskClient({
    this.options = const MockOptions(),
    math.Random? random,
    this._maintenance,
  }) : _random = random ?? (options.demoData == null ? math.Random() : math.Random(0)),
       _settings = options.initialSettings,
       _permissions = SystemPermissionStatus(
         applicable:
             options.platform == DevicePlatform.macos || options.platform == DevicePlatform.android,
       ) {
    if (options.autoApproveGuests) guestApproval = (_) async => true;
    _localFs = switch (options.demoData) {
      final demo? => MockFileSystem.demo(
        _flavor(options.platform),
        chinese: demo.chinese,
        now: options.now(),
        user: MockDemo.mia.username,
      ),
      null => MockFileSystem.seeded(_flavor(options.platform)),
    };
    _otp = options.demoData == null ? _newOtp(_settings.otpLength) : MockDemo.oneTimePassword;
    final now = options.now();
    _recents = [
      for (var i = 0; i < _directory.length; i++)
        RecentConnection(
          peerId: _directory[i].id,
          name: _directory[i].name,
          platform: _directory[i].platform,
          lastConnectedAt: i == 0
              ? now
              : DateTime(now.year, now.month, now.day - [0, 1, 2, 4, 10][i % 5], 12),
          online: _directory[i].online,
        ),
    ];
  }

  final MockDesktopMaintenance? _maintenance;
  @override
  DesktopMaintenance? get maintenance => _maintenance;

  @override
  final MockOptions options;

  @override
  HostPlatformSupport get hostPlatformSupport => options.hostPlatformSupport;
  @override
  bool get mockPortableElevation => options.windowsPortableElevation && !_installed;
  final math.Random _random;
  late final _camera = MockCamera(
    (id, hosted) => hosted
        ? (options.platform == DevicePlatform.macos ||
                  options.platform == DevicePlatform.windows) &&
              _hostSessions.any((session) => session.sessionId == id)
        : _sessions.any((session) => session.sessionId == id),
    (id) =>
        hostSecurity.allowUnattendedCamera &&
        _hostSessions.any(
          (session) => session.sessionId == id && session.approval == SessionApproval.automatic,
        ),
    _cameraGrant,
  );

  @override
  CameraSession sessionCamera(String sessionId, {bool hosted = false}) =>
      _camera.sessionCamera(sessionId, hosted: hosted);
  @override
  Stream<IncomingCameraRequest> get incomingCameraRequests => _camera.incomingCameraRequests;

  /// Creates a local consent prompt for a simulated incoming camera request.
  int simulateIncomingCameraRequest(String sessionId, int deviceId) =>
      _camera.sessionCamera(sessionId, hosted: true).simulateIncoming(deviceId);

  /// Acts as the remote host for an outgoing mock request.
  void simulateCameraAnswer(String sessionId, {required bool allow}) =>
      _camera.sessionCamera(sessionId).simulatePeerAnswer(allow);

  /// Simulates an operating-system or policy failure when a camera is opened.
  set mockCameraFailure(CameraFailure? failure) => _camera.failure = failure;

  void _cameraGrant(String id, bool hosted, bool granted) {
    if (hosted) {
      final index = _hostSessions.indexWhere((session) => session.sessionId == id);
      if (index < 0) return;
      final old = _hostSessions[index];
      Set<SessionPermission> update(Set<SessionPermission> permissions) => Set.unmodifiable({
        ...permissions.where((grant) => grant != SessionPermission.camera),
        if (granted) SessionPermission.camera,
      });
      _hostSessions[index] = HostSessionInfo(
        sessionId: id,
        controllerName: old.controllerName,
        controllerId: old.controllerId,
        startedAt: old.startedAt,
        permissions: old.permissions,
        sessionPermissions: update(old.sessionPermissions),
        maxPermissions: update(old.maxPermissions),
        controllerPlatform: old.controllerPlatform,
        path: old.path,
        directRoute: old.directRoute,
        bytesSent: old.bytesSent,
        bytesReceived: old.bytesReceived,
        approval: old.approval,
        workspaceAdjustment: old.workspaceAdjustment,
        virtualDisplay: old.virtualDisplay,
        matchedDisplay: old.matchedDisplay,
        appView: old.appView,
        annotation: old.annotation,
      );
      _hostController.add(currentHostSessions);
    } else {
      final session = _sessions.where((session) => session.sessionId == id).firstOrNull;
      if (session == null ||
          session.grantedPermissions.contains(SessionPermission.camera) == granted) {
        return;
      }
      session.simulatePermissions({
        ...session.grantedPermissions.where((grant) => grant != SessionPermission.camera),
        if (granted) SessionPermission.camera,
      });
    }
  }

  late final _voice = MockVoice(
    (id, hosted) => hosted
        ? _hostSessions.any(
            (session) =>
                session.sessionId == id &&
                session.sessionPermissions.contains(SessionPermission.voice),
          )
        : _sessions.any(
            (session) =>
                session.sessionId == id &&
                session.grantedPermissions.contains(SessionPermission.voice),
          ),
    roomFor: (id, hosted) => hosted
        ? mockHostCollaboration.room
        : _sessions.where((session) => session.sessionId == id).firstOrNull?.mockCollaboration,
  );

  @override
  VoiceSession sessionVoice(String sessionId, {bool hosted = false}) =>
      _voice.sessionVoice(sessionId, hosted: hosted);
  @override
  Stream<IncomingVoiceCall> get incomingVoiceCalls => _voice.incomingVoiceCalls;
  @override
  Future<MicrophonePermission> microphonePermission() => _voice.microphonePermission();
  @override
  Future<MicrophonePermission> requestMicrophonePermission() =>
      _voice.requestMicrophonePermission();

  /// Simulates a peer placing a call on the selected session.
  int simulateIncomingVoiceCall(String sessionId, {bool hosted = false}) =>
      _voice.sessionVoice(sessionId, hosted: hosted).simulateIncoming();

  /// Simulates a peer accepting a local outgoing call.
  void simulateVoicePeerAnswer(String sessionId, {bool hosted = false}) =>
      _voice.sessionVoice(sessionId, hosted: hosted).simulatePeerAnswer();

  /// Simulates the peer ending this call while the desktop stays connected.
  void simulateVoicePeerHangUp(String sessionId, {bool hosted = false}) =>
      _voice.sessionVoice(sessionId, hosted: hosted).simulatePeerHangUp();

  void simulateMicrophonePermission(MicrophonePermission permission) =>
      _voice.permission = permission;
  late bool _installed = options.windowsInstalled;
  late bool _serviceInstalled = options.windowsInstalled;
  var _installing = false;
  final _installProgress = StreamController<InstallProgress>.broadcast();
  final _installChanges = StreamController<WindowsInstallState>.broadcast();
  Completer<void>? _pendingElevation;

  @override
  bool get installAvailable => options.windowsInstallAvailable;

  @override
  WindowsInstallState get installState => _installing
      ? WindowsInstallState.installing
      : _installed
      ? WindowsInstallState.installed
      : WindowsInstallState.portable;

  @override
  Stream<WindowsInstallState> get installStateChanges => _installChanges.stream;

  @override
  Stream<InstallProgress> get installProgress => _installProgress.stream;

  @override
  Future<void> install({
    required bool desktopShortcut,
    required bool service,
  }) async {
    if (_installing) {
      throw const KdError('busy', 'An installation operation is in progress');
    }
    if (!installAvailable) {
      throw const KdError(
        'launcher_missing',
        'Start the app from the Windows launcher to install it',
      );
    }
    _setInstallInProgress(true);
    try {
      final pending = _pendingElevation = Completer<void>();
      _installProgress.add(InstallProgress.elevating);
      await Future.any([pending.future, mockWait(options.stepDelay)]);
      _pendingElevation = null;
      if (pending.isCompleted || _disposed) throw const KdError(KdErrorCode.cancelled);
      _checkMockElevation();
      _installProgress.add(InstallProgress.copying);
      await mockWait(options.stepDelay);
      _checkMockSetup('install_failed', 'Unable to copy program files');
      if (service) {
        _installProgress.add(InstallProgress.service);
        await mockWait(options.stepDelay);
      }
      if (_disposed) throw const KdError(KdErrorCode.cancelled);
      _installed = true;
      _serviceInstalled = service;
      setHostBackend(service ? HostBackend.service : HostBackend.app);
    } finally {
      _setInstallInProgress(false);
    }
    _installProgress.add(InstallProgress.done);
  }

  @override
  Future<bool> cancelInstall() async {
    final pending = _pendingElevation;
    if (pending == null || pending.isCompleted) return false;
    pending.complete();
    return true;
  }

  void _setInstallInProgress(bool value) {
    _installing = value;
    if (!_disposed) _installChanges.add(installState);
  }

  void _checkMockElevation() {
    if (options.windowsInstallOutcome == MockInstallOutcome.cancelled) {
      throw const KdError(KdErrorCode.cancelled);
    }
    if (options.windowsInstallOutcome == MockInstallOutcome.elevationTimeout) {
      throw const KdError(KdErrorCode.timeout, 'Windows elevation timed out');
    }
  }

  void _checkMockSetup(String code, String message) {
    if (_disposed) throw const KdError(KdErrorCode.cancelled);
    if (options.windowsInstallOutcome == MockInstallOutcome.setupTimeout) {
      throw const KdError(
        KdErrorCode.timeout,
        'Windows setup is still running',
      );
    }
    if (options.windowsInstallOutcome == MockInstallOutcome.failure) {
      final reason = options.windowsInstallFailureReason;
      throw KdError.withReason(
        code,
        InstallFailureReason.values.contains(reason) ? reason : InstallFailureReason.unknown,
        message,
      );
    }
  }

  @override
  Future<void> uninstall() async {
    if (_installing) {
      throw const KdError('busy', 'An installation operation is in progress');
    }
    if (!_installed) {
      throw const KdError('not_installed', 'The app is not installed');
    }
    _setInstallInProgress(true);
    try {
      _checkMockElevation();
      _checkMockSetup('uninstall_failed', 'Unable to remove program files');
      _installed = false;
      _serviceInstalled = false;
      setHostBackend(HostBackend.app);
    } finally {
      _setInstallInProgress(false);
    }
  }

  @override
  Future<void> relaunchInstalled() async {
    if (!_installed) {
      throw const KdError('not_installed', 'The app is not installed');
    }
  }

  /// Password accepted for peers whose ID starts with `pw`.
  static const peerPassword = 'demo123';
  static const peerOneTimePassword = '123456';

  late final _demoDevice = options.demoData == null
      ? null
      : MockDemo.devices.firstWhere(
          (device) => device.platform == options.platform.name,
          orElse: () => options.platform == DevicePlatform.ios ? MockDemo.phone : MockDemo.macBook,
        );

  String get _deviceId => _demoDevice?.id ?? 'desk-482907';

  late final _directory = switch (options.demoData) {
    final demo? => [
      for (final device in MockDemo.devices)
        (
          id: device.id,
          name: demo.deviceName(device),
          platform: DevicePlatform.values.byName(device.platform),
          online: device.online,
        ),
    ],
    null => _defaultDirectory,
  };

  static const _defaultDirectory = [
    (id: 'office-pc', name: 'Office PC', platform: DevicePlatform.windows, online: true),
    (id: 'mac-mini', name: 'Mac mini (living room)', platform: DevicePlatform.macos, online: true),
    (id: 'build-box', name: 'Build box', platform: DevicePlatform.linux, online: false),
    (id: 'design-imac', name: 'Design iMac', platform: DevicePlatform.macos, online: true),
    (id: 'front-desk', name: 'Front desk PC', platform: DevicePlatform.windows, online: false),
  ];

  static MockFsFlavor _flavor(DevicePlatform p) => switch (p) {
    DevicePlatform.windows => MockFsFlavor.windows,
    DevicePlatform.macos => MockFsFlavor.mac,
    _ => MockFsFlavor.linux,
  };

  late final MockFileSystem _localFs;
  final _workspaceZoom = <String, Map<String, int>>{};
  bool _disposed = false;
  final _fixedChanges = StreamController<bool>.broadcast();
  @override
  Stream<bool> get fixedPasswordChanges => _fixedChanges.stream;
  String? _dataDir;
  final List<Timer> _timers = [];
  final _savedPasswords = <(String, String), bool>{};
  final _pendingApprovals = <MockIncomingRequest>{};

  /// Directory passed to [start].
  String? get dataDir => _dataDir;

  // Server and identity ----------------------------------------------------

  AppSettings _settings;
  ServerStatus _status = const ServerStatus.offline();
  String? _registeredId;
  String? _deviceName;
  @override
  void updateMockDeviceId(String id) {
    _registeredId = id;
    _setStatus(ServerStatus.online(id));
  }

  int _statusEpoch = 0;
  Timer? _serverRetry;
  final StreamController<ServerStatus> _statusController = StreamController.broadcast();

  @override
  Future<void> start({required String dataDir}) async {
    _dataDir = dataDir;
    _maintenance?.start();
    if (_settings.serverAddress.isNotEmpty) {
      final f = _goOnline();
      if (!options.animate) await f;
    }
  }

  @override
  Stream<ServerStatus> get serverStatus => _statusController.stream;
  @override
  ServerStatus get currentServerStatus => _status;

  @override
  Future<void> reconnectServer() async {
    if (_disposed ||
        _settings.serverAddress.isEmpty ||
        _status.isOnline ||
        (_status.kind == ServerStatusKind.connecting && _status.retryAt == null)) {
      return;
    }
    unawaited(_goOnline());
  }

  @override
  LocalDevice get localDevice => LocalDevice(
    id: _hostServiceConnection.controllerOnly ? null : _registeredId,
    name:
        _deviceName ??
        (_demoDevice == null ? null : options.demoData!.deviceName(_demoDevice)) ??
        switch (options.platform) {
          DevicePlatform.windows => 'Studio PC',
          DevicePlatform.linux => 'Studio Linux',
          DevicePlatform.android => 'Pixel phone',
          DevicePlatform.ios => 'iPhone',
          _ => 'Studio Mac',
        },
    fingerprint: _hostServiceConnection.controllerOnly
        ? ''
        : 'a3f2 91cb 07de 4a58 b6c1 2e9d f041 7c3a',
    platform: options.platform,
  );

  @override
  Future<void> setDeviceName(String name) async {
    _requireFullHostPanel();
    requireMockSettingsUnlocked();
    final label = name.trim();
    if (label.isEmpty ||
        utf8.encode(label).length > 128 ||
        label.runes.any((ch) => ch < 32 || (ch >= 127 && ch < 160))) {
      throw const KdError(KdErrorCode.invalidArgument, 'Use 1 to 128 printable UTF-8 bytes');
    }
    _deviceName = label;
    _setStatus(_status);
  }

  void _setStatus(ServerStatus s) {
    final becameOnline = s.isOnline && !_status.isOnline;
    _status = s;
    if (!_statusController.isClosed) _statusController.add(s);
    if (becameOnline) retryMockDeviceClaim();
  }

  Future<void> _goOnline() async {
    _serverRetry?.cancel();
    final epoch = ++_statusEpoch;
    _setStatus(const ServerStatus.connecting());
    await mockWait(options.stepDelay);
    if (_disposed || epoch != _statusEpoch || _settings.serverAddress.isEmpty) return;
    _registeredId = _deviceId;
    _setStatus(
      ServerStatus.online(_hostServiceConnection.controllerOnly ? _appDeviceId : _deviceId),
    );
  }

  /// Forces the server status shown by the interface.
  void setServerStatus(ServerStatus status) {
    _serverRetry?.cancel();
    _statusEpoch++;
    if (status.deviceId != null) _registeredId = status.deviceId;
    _setStatus(status);
  }

  /// Shortcut for `setServerStatus(const ServerStatus.offline())`.
  void simulateServerOffline() => setServerStatus(const ServerStatus.offline());

  /// Simulates a dropped server link followed by automatic recovery.
  void simulateServerDisconnect({Duration retryDelay = const Duration(seconds: 1)}) {
    if (_disposed || _settings.serverAddress.isEmpty) return;
    setServerStatus(ServerStatus.connecting(retryAt: DateTime.now().add(retryDelay)));
    _serverRetry = Timer(retryDelay, () => unawaited(_goOnline()));
  }

  // Host side --------------------------------------------------------------

  late String _otp;
  bool _hasFixed = false;
  String? _fixedPassword;
  final StreamController<IncomingRequest> _incoming = StreamController.broadcast();

  /// Simulation controls for keyboard and mouse sharing.
  late final mockKvm = MockKvm(
    localDevice.id ?? 'local-desktop',
    localDevice.name,
    localDevice.platform.name,
    _incoming.add,
  );

  @override
  KvmApi get kvm => mockKvm;
  final StreamController<List<HostSessionInfo>> _hostController = StreamController.broadcast();
  final List<HostSessionInfo> _hostSessions = [];
  Timer? _hostTrafficTimer;
  int _hostSeq = 0;
  SystemPermissionStatus _permissions;
  final StreamController<SystemPermissionStatus> _permissionController =
      StreamController.broadcast();

  /// Page opened by the latest [openSystemSettings] call.
  SystemPermission? lastOpenedSettingsPage;

  static const _otpAlphabet = 'abcdefghjkmnpqrstuvwxyz23456789';

  String _newOtp(int length) =>
      List.generate(length, (_) => _otpAlphabet[_random.nextInt(_otpAlphabet.length)]).join();

  @override
  String get oneTimePassword => _hostServiceConnection.controllerOnly ? '' : _otp;

  @override
  Future<String> refreshOneTimePassword() async {
    if (_hostServiceConnection.controllerOnly) {
      throw const KdError('offline', 'The service control panel is unavailable in this session');
    }
    _otp = _newOtp(_settings.otpLength);
    return _otp;
  }

  @override
  Future<void> setFixedPassword(String? password) async {
    _requireFullHostPanel();
    requireMockSettingsUnlocked();
    _fixedPassword = (password == null || password.isEmpty) ? null : password;
    _hasFixed = _fixedPassword != null;
    _fixedChanges.add(_hasFixed);
  }

  @override
  bool get hasFixedPassword => !_hostServiceConnection.controllerOnly && _hasFixed;

  /// The fixed password last set (mock only).
  String? get debugFixedPassword => _fixedPassword;

  @override
  Stream<IncomingRequest> get incomingRequests => _incoming.stream;

  @override
  Stream<List<HostSessionInfo>> get hostSessions => _hostController.stream;
  @override
  List<HostSessionInfo> get currentHostSessions => List.unmodifiable(_hostSessions);

  @override
  Future<void> disconnectHostSession(String sessionId) async =>
      simulateHostSessionEnd(sessionId, HostSessionEndReason.disconnectedByHost);

  /// Ends an incoming session. Tests can supply a reason from an older bridge.
  void simulateHostSessionEnd(
    String sessionId, [
    String reason = HostSessionEndReason.normal,
    String? disconnectedBy,
  ]) {
    _voice.ended(sessionId, hosted: true);
    _camera.ended(sessionId, hosted: true);
    final before = _hostSessions.length;
    _hostSessions.removeWhere((s) => s.sessionId == sessionId);
    mockHostCollaboration.detach(sessionId);
    if (_hostSessions.isEmpty) {
      _hostTrafficTimer?.cancel();
      _hostTrafficTimer = null;
    }
    _hostChats.remove(sessionId)?.dispose();
    if (_hostSessions.length != before) {
      _hostController.add(currentHostSessions);
      _hostEnds.add(
        HostSessionEnd(sessionId: sessionId, reason: reason, disconnectedBy: disconnectedBy),
      );
    }
  }

  // Host panel -------------------------------------------------------------

  HostBackend _hostBackend = HostBackend.app;
  HostServiceConnection _hostServiceConnection = HostServiceConnection.notRunning;
  bool _drmCapture = false;
  WindowsHostStatus? _hostServiceStatus;
  static const _appDeviceId = 'app-731520';
  final StreamController<HostBackend> _hostBackendController = StreamController.broadcast();
  final _serviceConnectionController = StreamController<HostServiceConnection>.broadcast();
  final _hostServiceStatusController = StreamController<WindowsHostStatus?>.broadcast();
  final StreamController<HostActivity> _hostActivityController = StreamController.broadcast();
  final _hostEnds = StreamController<HostSessionEnd>.broadcast();
  final _hostRejections = StreamController<HostRejection>.broadcast();
  final _controlSwitchEvents = StreamController<ControlSwitchEvent>.broadcast();
  final _switchAnswers = <(String, int), DateTime>{};
  final _outgoingSwitches = <String>{};
  var _switchSequence = 0;

  /// Allows previews to simulate a stopped or restricted local host.
  bool controlSwitchHostAvailable = true;

  /// Terminal status to simulate for the next requested reversal.
  ControlSwitchReason? nextControlSwitchFailure;

  @override
  Stream<ControlSwitchEvent> get controlSwitchEvents => _controlSwitchEvents.stream;

  bool _switchDesktop(DevicePlatform platform) =>
      platform == DevicePlatform.macos || platform == DevicePlatform.windows;

  @override
  Future<ControlSwitchAvailability> controlSwitchAvailability(String sessionId) async {
    final viewer = _sessions.where((s) => s.sessionId == sessionId).firstOrNull;
    return ControlSwitchAvailability(
      !_switchDesktop(options.platform)
          ? ControlSwitchReason.unsupportedPlatform
          : viewer == null
          ? ControlSwitchReason.unavailable
          : !_switchDesktop(viewer.peerPlatform)
          ? ControlSwitchReason.peerUnsupported
          : _outgoingSwitches.contains(sessionId)
          ? ControlSwitchReason.busy
          : !controlSwitchHostAvailable
          ? ControlSwitchReason.hostUnavailable
          : null,
    );
  }

  @override
  Future<void> requestControlSwitch(String sessionId) async {
    final availability = await controlSwitchAvailability(sessionId);
    if (availability.reason case final reason?) throw KdError(reason.code);
    if (!_outgoingSwitches.add(sessionId)) throw KdError(ControlSwitchReason.busy.code);
    final viewer = _sessions.firstWhere((s) => s.sessionId == sessionId);
    unawaited(_mockRequestSwitch(viewer, ++_switchSequence));
  }

  Future<void> _mockRequestSwitch(MockRemoteSession viewer, int id) async {
    final sessionId = viewer.sessionId;
    final failure = nextControlSwitchFailure;
    nextControlSwitchFailure = null;
    try {
      _switchEvent(sessionId, id, ControlSwitchPhase.requested);
      await mockWait(options.stepDelay);
      if (_disposed) return;
      if (failure == ControlSwitchReason.declined || failure == ControlSwitchReason.timedOut) {
        _switchEvent(sessionId, id, ControlSwitchPhase.failed, reason: failure);
        return;
      }
      _switchEvent(sessionId, id, ControlSwitchPhase.connecting);
      await mockWait(options.stepDelay);
      if (_disposed) return;
      if (failure != null || viewer.currentState.isClosed) {
        _switchEvent(
          sessionId,
          id,
          ControlSwitchPhase.failed,
          reason: failure ?? ControlSwitchReason.connectionFailed,
        );
        return;
      }
      final host = simulateHostSession(
        controllerName: viewer.peerName,
        controllerId: viewer.peerId,
        controllerPlatform: viewer.peerPlatform,
        permissions: const {Permission.view, Permission.input, Permission.clipboard},
        approval: SessionApproval.automatic,
      );
      _switchEvent(sessionId, id, ControlSwitchPhase.completed, newSessionId: host.sessionId);
      await viewer.close();
    } finally {
      _outgoingSwitches.remove(sessionId);
    }
  }

  /// Creates a preview request from the controller of an active host session.
  int simulateControlSwitchRequest(String sessionId) {
    final host = _hostSessions.where((s) => s.sessionId == sessionId).firstOrNull;
    if (host == null || !_switchDesktop(options.platform)) {
      throw KdError(ControlSwitchReason.unavailable.code);
    }
    if (_switchAnswers.keys.any((key) => key.$1 == sessionId)) {
      throw KdError(ControlSwitchReason.busy.code);
    }
    final id = ++_switchSequence;
    const timeout = Duration(seconds: 30);
    final deadline = DateTime.now().add(timeout);
    final key = (sessionId, id);
    _switchAnswers[key] = deadline;
    _controlSwitchEvents.add(
      ControlSwitchEvent(
        sessionId: sessionId,
        requestId: id,
        phase: ControlSwitchPhase.incoming,
        expiresAt: deadline,
        peerId: host.controllerId,
        peerName: host.controllerName,
      ),
    );
    if (options.animate) {
      _timers.add(
        Timer(timeout, () {
          if (_switchAnswers.remove(key) != null) {
            _switchEvent(
              sessionId,
              id,
              ControlSwitchPhase.failed,
              reason: ControlSwitchReason.timedOut,
            );
          }
        }),
      );
    }
    return id;
  }

  @override
  Future<void> answerControlSwitch(String sessionId, int requestId, {required bool allow}) async {
    final deadline = _switchAnswers.remove((sessionId, requestId));
    final host = _hostSessions.where((s) => s.sessionId == sessionId).firstOrNull;
    if (deadline == null || host == null) throw KdError(ControlSwitchReason.unavailable.code);
    if (!deadline.isAfter(DateTime.now())) {
      _switchEvent(
        sessionId,
        requestId,
        ControlSwitchPhase.failed,
        reason: ControlSwitchReason.timedOut,
      );
      throw KdError(ControlSwitchReason.timedOut.code);
    }
    if (!allow) {
      _switchEvent(
        sessionId,
        requestId,
        ControlSwitchPhase.failed,
        reason: ControlSwitchReason.declined,
      );
      return;
    }
    _switchEvent(sessionId, requestId, ControlSwitchPhase.connecting);
    final failure = nextControlSwitchFailure;
    nextControlSwitchFailure = null;
    await mockWait(options.stepDelay);
    if (_disposed) return;
    if (failure != null || !_hostSessions.contains(host)) {
      _switchEvent(
        sessionId,
        requestId,
        ControlSwitchPhase.failed,
        reason: failure ?? ControlSwitchReason.connectionFailed,
      );
      return;
    }
    final viewer = _createViewer(host.controllerId, host.controllerName, host.controllerPlatform);
    viewer.simulatePermissions(const {
      SessionPermission.view,
      SessionPermission.input,
      SessionPermission.clipboardRead,
      SessionPermission.clipboardWrite,
    });
    _switchEvent(
      sessionId,
      requestId,
      ControlSwitchPhase.completed,
      newSessionId: viewer.sessionId,
      newSession: viewer,
    );
    simulateHostSessionEnd(sessionId);
  }

  void _switchEvent(
    String sessionId,
    int id,
    ControlSwitchPhase phase, {
    ControlSwitchReason? reason,
    String? newSessionId,
    RemoteSession? newSession,
  }) {
    _controlSwitchEvents.add(
      ControlSwitchEvent(
        sessionId: sessionId,
        requestId: id,
        phase: phase,
        reason: reason,
        newSessionId: newSessionId,
        newSession: newSession,
      ),
    );
  }

  @override
  Stream<HostSessionEnd> get hostSessionEnds => _hostEnds.stream;
  @override
  Stream<HostRejection> get hostRejections => _hostRejections.stream;

  /// Delivers one refusal without creating a mock session.
  void simulateHostRejection(String code, {String? sourceAddress, DateTime? at}) {
    _hostRejections.add(
      HostRejection(code: code, sourceAddress: sourceAddress, at: at ?? DateTime.now()),
    );
  }

  final Map<String, MockChat> _hostChats = {};

  @override
  HostBackend get hostBackend => _hostBackend;

  @override
  Stream<HostBackend> get hostBackendChanges => _hostBackendController.stream;
  @override
  HostServiceConnection get hostServiceConnection => _hostServiceConnection;
  @override
  Stream<HostServiceConnection> get hostServiceConnectionChanges =>
      _serviceConnectionController.stream;
  @override
  WindowsHostStatus? get hostServiceStatus => _hostServiceStatus;
  @override
  Stream<WindowsHostStatus?> get hostServiceStatusChanges => _hostServiceStatusController.stream;

  void _requireFullHostPanel() {
    if (_hostServiceConnection == HostServiceConnection.readOnly) {
      throw const KdError('permission_denied', 'The service panel is read-only');
    }
  }

  /// Switches who hosts incoming sessions, as starting or stopping the
  /// background service does. [localDevice] stays the identity shown to
  /// others (the service's while it hosts).
  void setHostBackend(HostBackend backend) => setHostServiceConnection(
    backend == HostBackend.service
        ? HostServiceConnection.attached
        : HostServiceConnection.notRunning,
  );

  /// Simulates the App moving between Windows logins or attaching to its service.
  /// When [status] is omitted, [readOnlyReason] configures the generated read-only status.
  void setHostServiceConnection(
    HostServiceConnection connection, {
    WindowsHostStatus? status,
    HostServiceReadOnlyReason? readOnlyReason,
  }) {
    final changed = _hostServiceConnection != connection;
    final readOnly = connection == HostServiceConnection.readOnly;
    if (!changed && status == null && (!readOnly || readOnlyReason == null)) return;
    final previousBackend = _hostBackend;
    _hostServiceConnection = connection;
    if (connection.access == HostServiceAccess.unavailable) {
      status = null;
    } else if (status == null && (options.platform == DevicePlatform.windows || readOnly)) {
      status = WindowsHostStatus(
        deviceId: _registeredId ?? _deviceId,
        deviceName: localDevice.name,
        serverStatus: _status.kind,
        readOnlyReason: readOnly
            ? readOnlyReason ?? HostServiceReadOnlyReason.differentConsoleUser
            : null,
        currentWindowsSessionId: 2,
        windowsSessions: [
          HostWindowsSession(
            id: 2,
            kind: readOnly ? WindowsSessionKind.rdp : WindowsSessionKind.console,
            username: 'Example User',
            selectable: true,
          ),
        ],
      );
    }
    if (_hostServiceStatus != status && !_hostServiceStatusController.isClosed) {
      _hostServiceStatus = status;
      _hostServiceStatusController.add(status);
    }
    final backend = connection == HostServiceConnection.attached
        ? HostBackend.service
        : HostBackend.app;
    _hostBackend = backend;
    if (backend != previousBackend && !_hostBackendController.isClosed) {
      _hostBackendController.add(backend);
    }
    if (changed && !_serviceConnectionController.isClosed) {
      _serviceConnectionController.add(connection);
    }
    if (_status.isOnline) {
      _setStatus(
        ServerStatus.online(connection.controllerOnly ? _appDeviceId : _registeredId ?? _deviceId),
      );
    }
  }

  @override
  LocalDevice? get applicationDevice => _hostServiceConnection == HostServiceConnection.notRunning
      ? null
      : LocalDevice(
          id: _appDeviceId,
          name: '${localDevice.name} (app)',
          fingerprint: '19ce 5d02 b7a4 6f83 c0d1 38e5 a29b 7704',
          platform: options.platform,
        );

  @override
  Chat hostChat(String sessionId) {
    if (!_hostSessions.any((s) => s.sessionId == sessionId)) {
      throw const KdError(KdErrorCode.notFound, 'Host session ended');
    }
    return _hostChats.putIfAbsent(
      sessionId,
      () => MockChat(options: options, failWhenClosed: true),
    );
  }

  @override
  Stream<HostActivity> get hostActivity => _hostActivityController.stream;

  /// Pretends the person controlling this computer wrote [text] in the chat of
  /// [sessionId].
  void simulateHostChatMessage(String sessionId, String text) {
    (hostChat(sessionId) as MockChat).simulateRemote(text);
    final id = mockHostCollaboration.desktops
        .expand((desktop) => desktop.sessions.entries)
        .where((entry) => entry.value == sessionId)
        .firstOrNull
        ?.key;
    if (id != null &&
        _hostSessions.any(
          (session) =>
              session.sessionId == sessionId &&
              session.sessionPermissions.contains(SessionPermission.chat),
        )) {
      mockGroupChat.simulateMessage(id, text);
    }
  }

  /// Pretends the controller of [sessionId] just did something of [kind].
  void simulateHostActivity(String sessionId, HostActivityKind kind) {
    if (_hostActivityController.isClosed) return;
    _hostActivityController.add(
      HostActivity(sessionId: sessionId, kind: kind, at: DateTime.now()),
    );
  }

  /// Simulates the arrival of a controller and applies the local approval setting.
  MockIncomingRequest simulateIncomingRequest({
    String? controllerName,
    String? controllerId,
    Set<Permission>? requested,
    String? password,
    bool requireApproval = false,
    bool firstContact = false,
  }) {
    final n = ++_hostSeq;
    final demo = options.demoData;
    final demoController = _demoDevice == MockDemo.frontDesk
        ? MockDemo.macBook
        : MockDemo.frontDesk;
    final demoPerson = demoController == MockDemo.frontDesk ? MockDemo.leo : MockDemo.mia;
    final request = MockIncomingRequest._(
      this,
      controllerName: controllerName ?? demo?.personName(demoPerson) ?? 'Remote Laptop',
      controllerId:
          controllerId ??
          (demo == null ? 'laptop-${(0x7f3a + n).toRadixString(16)}' : demoController.id),
      fingerprint: '5be1 02a7 d94c 18f3 6a0e c7b2 93d5 e841',
      sas: '7B-3${n % 10}-E0',
      firstContact: firstContact && hostSecurity.fraudWarnings,
      requestedPermissions:
          requested ??
          const {Permission.view, Permission.input, Permission.clipboard, Permission.file},
      expiresAt: options.now().add(const Duration(seconds: 30)),
      onlineParticipants: List.unmodifiable(
        mockHostCollaboration.room.state.participants
            .where((person) => person.id != 0)
            .map(
              (person) => OnlineCollaborationParticipant(person.displayName, person.platform),
            ),
      ),
    );
    if (_hostServiceConnection.controllerOnly) {
      request._finish(false);
      return request;
    }
    final fixed = password != null && password == _fixedPassword;
    final oneTime = password != null && password == _otp && !fixed;
    if (password != null && !fixed && !oneTime) {
      request._finish(false);
      return request;
    }
    if (oneTime) _otp = _newOtp(_settings.otpLength);
    final direct = switch (_settings.approvalMode) {
      ApprovalMode.fixedPasswordDirect => fixed,
      ApprovalMode.passwordDirect => fixed || oneTime,
      ApprovalMode.alwaysConfirm => false,
    };
    if (direct && !requireApproval && !request.firstContact) {
      request._granted = Set.unmodifiable(
        request.requestedPermissions.intersection(_settings.defaultPermissions),
      );
      request._finish(true);
      _onApproved(request, approval: SessionApproval.automatic);
      return request;
    }
    if (options.animate) {
      request._expiry = Timer(const Duration(seconds: 30), () {
        if (request._approved == null) {
          request._expired = true;
          request._finish(false);
        }
      });
      _timers.add(request._expiry!);
    }
    _pendingApprovals.add(request);
    _incoming.add(request);
    return request;
  }

  /// The fine-grained grants a host approval of [approved] gives: `input`
  /// also brings privacy mode and `view` also brings chat.
  static Set<SessionPermission> sessionGrantsFor(
    Set<Permission> approved, {
    bool annotation = false,
  }) => {
    if (approved.contains(Permission.view)) ...[SessionPermission.view, SessionPermission.chat],
    if (approved.contains(Permission.input)) ...[
      SessionPermission.input,
      SessionPermission.privacy,
      if (annotation) SessionPermission.annotation,
    ],
    if (approved.contains(Permission.clipboard)) ...[
      SessionPermission.clipboardRead,
      SessionPermission.clipboardWrite,
    ],
    if (approved.contains(Permission.file)) ...[
      SessionPermission.fileRead,
      SessionPermission.fileWrite,
    ],
    if (approved.contains(Permission.audio)) SessionPermission.audio,
    if (approved.contains(Permission.voice)) SessionPermission.voice,
    if (approved.contains(Permission.restart)) SessionPermission.restart,
    if (approved.contains(Permission.terminal)) SessionPermission.terminal,
    if (approved.contains(Permission.tunnel)) SessionPermission.tunnel,
  };

  /// Adds a session in which somebody controls this machine, as if the user
  /// had approved an incoming request, and returns it. [sessionPermissions]
  /// defaults to what [sessionGrantsFor] derives from [permissions].
  ///
  /// [controllerId] defaults to a generated one; give the same text as
  /// [controllerName] (or an empty name) to see how the interface copes with
  /// a controller that has no distinct name. [maxPermissions] is what the
  /// host approved at the start when it is wider than what is on now.
  HostSessionInfo simulateHostSession({
    String controllerName = 'Remote Laptop',
    String? controllerId,
    Set<Permission> permissions = const {
      Permission.view,
      Permission.input,
      Permission.clipboard,
      Permission.file,
    },
    Set<SessionPermission>? sessionPermissions,
    Set<SessionPermission>? maxPermissions,
    DevicePlatform controllerPlatform = DevicePlatform.windows,
    LinkPath? path = LinkPath.direct,
    DirectRoute? directRoute,
    SessionApproval approval = SessionApproval.user,
    HostWorkspaceAdjustment? workspaceAdjustment,
  }) {
    final n = ++_hostSeq;
    final grants = Set<SessionPermission>.unmodifiable(
      sessionPermissions ??
          sessionGrantsFor(
            permissions,
            annotation: _annotationHost && _isDesktop(controllerPlatform),
          ),
    );
    final info = HostSessionInfo(
      sessionId: 'host-$n',
      controllerName: controllerName,
      controllerId: controllerId ?? 'laptop-${(0x7f3a + n).toRadixString(16)}',
      startedAt: DateTime.now(),
      permissions: Set.unmodifiable(permissions),
      sessionPermissions: grants,
      maxPermissions: Set.unmodifiable(maxPermissions ?? grants),
      controllerPlatform: controllerPlatform,
      path: path,
      directRoute: directRoute ?? options.directRoute,
      bytesSent: 64000,
      bytesReceived: 1800,
      approval: approval,
      workspaceAdjustment: workspaceAdjustment,
      annotation: _newAnnotation(grants),
    );
    _addHostSession(info);
    return info;
  }

  void _addHostSession(HostSessionInfo info) {
    mockHostCollaboration.attach(
      info.sessionId,
      info.controllerName,
      CollaborationPlatform.values.byName(info.controllerPlatform.name),
      info.sessionPermissions.contains(SessionPermission.input),
    );
    _hostSessions.add(info);
    _hostController.add(currentHostSessions);
    if (options.animate) {
      _hostTrafficTimer ??= Timer.periodic(const Duration(seconds: 2), (_) {
        for (var index = 0; index < _hostSessions.length; index++) {
          final session = _hostSessions[index];
          _hostSessions[index] = session.withTraffic(
            path: session.path,
            directRoute: session.directRoute,
            bytesSent: session.bytesSent + 850000,
            bytesReceived: session.bytesReceived + 3072,
          );
        }
        _hostController.add(currentHostSessions);
      });
      _startHostActivityDemo(info.sessionId);
    }
  }

  /// Simulates the local panel seeing a controller create or remove its display.
  void simulateHostVirtualDisplay(String sessionId, HostVirtualDisplay? display) {
    final index = _hostSessions.indexWhere((session) => session.sessionId == sessionId);
    if (index < 0) return;
    _hostSessions[index] = _hostSessions[index].withVirtualDisplay(display);
    _hostController.add(currentHostSessions);
  }

  @override
  Future<void> removeHostVirtualDisplay(String sessionId, int displayId) async {
    final session = _hostSessions.where((session) => session.sessionId == sessionId).firstOrNull;
    if (session?.virtualDisplay?.id != displayId) {
      throw const KdError(KdErrorCode.notFound, 'Virtual display is no longer active');
    }
    simulateHostVirtualDisplay(sessionId, null);
  }

  /// Simulates the host panel receiving the current matched display.
  void simulateHostMatchedDisplay(String sessionId, MatchedDisplay? display) {
    final index = _hostSessions.indexWhere((session) => session.sessionId == sessionId);
    if (index < 0) return;
    _hostSessions[index] = _hostSessions[index].withMatchedDisplay(display);
    _hostController.add(currentHostSessions);
  }

  @override
  Future<void> endHostMatchWindow(String sessionId) async {
    final session = _hostSessions.where((session) => session.sessionId == sessionId).firstOrNull;
    if (session == null) throw const KdError('closed', 'Host session no longer active');
    simulateHostMatchedDisplay(sessionId, null);
  }

  /// Simulates the host panel receiving the screen that shows one application.
  void simulateHostAppView(String sessionId, AppViewDisplay? display) {
    final index = _hostSessions.indexWhere((session) => session.sessionId == sessionId);
    if (index < 0) return;
    _hostSessions[index] = _hostSessions[index].withAppView(display);
    _hostController.add(currentHostSessions);
  }

  @override
  Future<void> endHostAppView(String sessionId) async {
    final session = _hostSessions.where((session) => session.sessionId == sessionId).firstOrNull;
    if (session == null) throw const KdError('closed', 'Host session no longer active');
    simulateHostAppView(sessionId, null);
  }

  /// Changes the remote match owner for an existing mock viewer session.
  void simulateMatchWindowOccupancy(String sessionId, int? participantId) {
    _sessions
        .where((session) => session.sessionId == sessionId)
        .firstOrNull
        ?.simulateMatchWindowOccupancy(participantId);
  }

  /// Simulates another participant taking over an existing mock viewer's match.
  void simulateMatchWindowTakenOver(String sessionId, int participantId) {
    _sessions
        .where((session) => session.sessionId == sessionId)
        .firstOrNull
        ?.simulateMatchWindowTakenOver(participantId);
  }

  bool get _annotationHost =>
      {DevicePlatform.macos, DevicePlatform.windows}.contains(options.platform);

  static bool _isDesktop(DevicePlatform platform) =>
      {DevicePlatform.macos, DevicePlatform.windows, DevicePlatform.linux}.contains(platform);

  AnnotationState? _newAnnotation(Set<SessionPermission> grants) =>
      _annotationHost && grants.contains(SessionPermission.annotation)
      ? const AnnotationState(supported: true, available: true, revision: 1)
      : null;

  /// Simulates a controller putting ink on the host panel's whiteboard.
  void simulateHostAnnotating(String sessionId) {
    final index = _hostSessions.indexWhere((session) => session.sessionId == sessionId);
    if (index < 0) return;
    final session = _hostSessions[index];
    final state = session.annotation;
    if (state == null || !state.available) return;
    _hostSessions[index] = session.withAnnotation(
      AnnotationState(supported: true, available: true, active: true, revision: state.revision),
    );
    _hostController.add(currentHostSessions);
  }

  @override
  Future<void> clearHostAnnotations() async => _resetHostAnnotations(close: false);

  @override
  Future<void> closeHostAnnotations() async => _resetHostAnnotations(close: true);

  void _resetHostAnnotations({required bool close}) {
    if (!_annotationHost) throw const KdError('unsupported', 'Annotation is unavailable');
    for (var i = 0; i < _hostSessions.length; i++) {
      final session = _hostSessions[i];
      final state = session.annotation;
      if (state == null) continue;
      _hostSessions[i] = session.withAnnotation(
        AnnotationState(
          supported: true,
          available: state.available && !close,
          closed: state.closed || close,
          revision: state.revision + 1,
        ),
      );
    }
    _hostController.add(currentHostSessions);
  }

  /// Updates the placement indicator for a simulated incoming session.
  void simulateWorkspaceAdjustment(
    String sessionId,
    HostWorkspaceAdjustment? adjustment,
  ) {
    final index = _hostSessions.indexWhere(
      (session) => session.sessionId == sessionId,
    );
    if (index < 0) return;
    _hostSessions[index] = _hostSessions[index].withWorkspaceAdjustment(
      adjustment,
    );
    _hostController.add(currentHostSessions);
  }

  /// Lets the controller of [sessionId] do something every now and then, so a
  /// preview shows the activity indicator without anybody triggering it.
  void _startHostActivityDemo(String sessionId) {
    const kinds = [
      HostActivityKind.input,
      HostActivityKind.input,
      HostActivityKind.clipboard,
      HostActivityKind.fileTransfer,
      HostActivityKind.terminal,
    ];
    late final Timer timer;
    timer = Timer.periodic(const Duration(milliseconds: 2500), (_) {
      if (_disposed || !_hostSessions.any((s) => s.sessionId == sessionId)) {
        timer.cancel();
        return;
      }
      simulateHostActivity(sessionId, kinds[_random.nextInt(kinds.length)]);
    });
    _timers.add(timer);
  }

  void _onApproved(MockIncomingRequest r, {SessionApproval approval = SessionApproval.user}) {
    final grants = Set<SessionPermission>.unmodifiable(
      sessionGrantsFor(r.granted, annotation: _annotationHost),
    );
    _addHostSession(
      HostSessionInfo(
        sessionId: 'host-${++_hostSeq}',
        controllerName: r.controllerName,
        controllerId: r.controllerId,
        startedAt: options.now(),
        permissions: r.granted,
        sessionPermissions: grants,
        maxPermissions: grants,
        annotation: _newAnnotation(grants),
        path: LinkPath.direct,
        directRoute: options.directRoute,
        bytesSent: 64000,
        bytesReceived: 1800,
        approval: approval,
      ),
    );
  }

  @override
  Stream<SystemPermissionStatus> get systemPermissions => _permissionController.stream;

  @override
  Future<SystemPermissionStatus> checkSystemPermissions() async => _permissions;

  @override
  Future<UnattendedStatus> unattendedStatus() async {
    final mac = options.platform == DevicePlatform.macos;
    final windows = options.platform == DevicePlatform.windows;
    final linux = options.platform == DevicePlatform.linux;
    // A Linux desktop has a background service only when its package installed one.
    final linuxInstalled = linux && (_maintenance?.hostServiceSupported ?? false);
    final service =
        _hostBackend == HostBackend.service ||
        _hostServiceConnection == HostServiceConnection.otherSession ||
        _hostServiceConnection == HostServiceConnection.readOnly;
    return UnattendedStatus(
      hasFixedPassword: hasFixedPassword,
      backgroundAvailable:
          mac ||
          linuxInstalled ||
          (windows &&
              (service ||
                  _serviceInstalled ||
                  _hostServiceConnection == HostServiceConnection.starting)),
      backgroundEnabled:
          (mac && (_settings.launchAtLogin || service)) || ((windows || linuxInstalled) && service),
      permissionsGranted: !mac || (_permissions.screenRecording && _permissions.accessibility),
      approvalMode: _settings.approvalMode,
      drmCapture: linux && service && _hostServiceConnection != HostServiceConnection.otherSession
          ? _drmCapture
          : null,
      readOnly: linux && _hostServiceConnection == HostServiceConnection.readOnly,
    );
  }

  @override
  Future<void> setDrmCapture(bool enabled) async {
    if (options.platform != DevicePlatform.linux) {
      throw const KdError(
        'unsupported',
        'DRM capture requires the Linux system service',
      );
    }
    _requireFullHostPanel();
    if (_hostServiceConnection != HostServiceConnection.attached) {
      throw const KdError('offline', 'The Linux service panel is unavailable');
    }
    _drmCapture = enabled;
  }

  /// The current permission state without a round trip.
  SystemPermissionStatus get currentSystemPermissions => _permissions;

  /// Replaces the permission state.
  void setSystemPermissions(SystemPermissionStatus status) {
    _permissions = status;
    if (!_permissionController.isClosed) _permissionController.add(status);
  }

  /// Flips one permission between granted and missing.
  void toggleSystemPermission(SystemPermission permission) {
    setSystemPermissions(_withPermission(permission, !_permissions.isGranted(permission)));
  }

  SystemPermissionStatus _withPermission(SystemPermission p, bool granted) =>
      SystemPermissionStatus(
        applicable: _permissions.applicable,
        screenRecording: p == SystemPermission.screenRecording
            ? granted
            : _permissions.screenRecording,
        accessibility: p == SystemPermission.accessibility ? granted : _permissions.accessibility,
      );

  @override
  Future<void> openSystemSettings(SystemPermission permission) async {
    lastOpenedSettingsPage = permission;
    if (options.animate && _permissions.applicable && !_permissions.isGranted(permission)) {
      _timers.add(
        Timer(const Duration(seconds: 2), () {
          if (!_disposed) setSystemPermissions(_withPermission(permission, true));
        }),
      );
    }
  }

  // Controller side --------------------------------------------------------

  final List<MockRemoteSession> _sessions = [];
  final StreamController<SessionStateKind> _stageController = StreamController.broadcast();
  KdError? _nextConnectError;
  int _sessionSeq = 0;
  late List<RecentConnection> _recents;
  final _aliases = <String, String>{};
  final StreamController<List<RecentConnection>> _recentsController = StreamController.broadcast();
  final Set<String> _trusted = {};

  /// Live sessions created by [connect].
  List<MockRemoteSession> get mockSessions => List.unmodifiable(_sessions);

  /// Progress of the latest [connect] call, for previews only.
  Stream<SessionStateKind> get connectingStage => _stageController.stream;

  /// Makes the next [connect] fail with [error] (after the first step).
  void failNextConnect(KdError error) => _nextConnectError = error;

  void _stage(SessionStateKind kind) {
    if (!_stageController.isClosed) _stageController.add(kind);
  }

  ({String name, DevicePlatform platform}) _peerInfo(String id) {
    for (final d in _directory) {
      if (d.id == id.toLowerCase()) return (name: d.name, platform: d.platform);
    }
    final l = id.toLowerCase();
    final platform = (l.contains('win') || l.contains('pc'))
        ? DevicePlatform.windows
        : (l.contains('mac') ? DevicePlatform.macos : DevicePlatform.linux);
    return (name: 'Remote $id', platform: platform);
  }

  (String, String)? _savedPasswordKey(String peerId) {
    final server = _settings.serverAddress.toLowerCase().replaceFirst(RegExp(r'/+$'), '');
    final peer = recentKey(peerId);
    if (server.isEmpty || !RegExp(r'^[a-z][a-z0-9_-]{1,31}$').hasMatch(peer)) return null;
    return (server, peer);
  }

  /// Seeds a working or stale saved password for a registered device on the current server.
  void simulateSavedPassword(String peerId, {bool valid = true}) {
    final key = _savedPasswordKey(peerId);
    if (key != null) _savedPasswords[key] = valid;
  }

  @override
  Future<bool> hasSavedPassword(String peerId) async =>
      _savedPasswords.containsKey(_savedPasswordKey(peerId));

  @override
  Future<void> forgetPassword(String peerId) async {
    _savedPasswords.remove(_savedPasswordKey(peerId));
  }

  Completer<void>? _approvalGate;

  /// Makes the next connection that needs the other side's approval wait until
  /// [grantApproval], so that a recording can show the other side answering.
  void holdNextApproval() => _approvalGate = Completer<void>();

  /// Lets the connection held by [holdNextApproval] go on.
  void grantApproval() {
    if (_approvalGate case final gate? when !gate.isCompleted) gate.complete();
  }

  @override
  Future<RemoteSession> connect(ConnectRequest request, {String viewerName = 'You'}) async {
    final id = request.peerId.trim();
    final key = id.toLowerCase();
    final savedKey = _savedPasswordKey(id);
    final step = options.stepDelay;
    void stage(SessionStateKind kind) {
      _stage(kind);
      request.onStage?.call(kind);
    }

    stage(SessionStateKind.connecting);
    await mockWait(step);
    final forced = _nextConnectError;
    if (forced != null) {
      _nextConnectError = null;
      throw forced;
    }
    switch (key) {
      case '' || 'notfound' || 'nf':
        throw const KdError(KdErrorCode.notFound, 'unknown device');
      case 'offline':
        throw const KdError(KdErrorCode.offline, 'device is offline');
      case 'server-unavailable':
        throw const KdError(KdErrorCode.serverUnavailable, 'configured server is unreachable');
      case 'pending-approval':
        throw const KdError(
          KdErrorCode.pendingApproval,
          'This device is pending approval. Ask your server administrator to approve it.',
        );
      case 'ratelimit':
        throw const KdError(KdErrorCode.rateLimited, 'too many attempts');
      case 'network':
        throw const KdError(KdErrorCode.network, 'network failure');
      case 'srvkey':
        throw const KdError(KdErrorCode.serverKeyMismatch, 'server key changed');
    }
    if (options.demoData != null &&
        _directory.any((device) => device.id == key && !device.online)) {
      throw const KdError(KdErrorCode.offline, 'device is offline');
    }

    stage(SessionStateKind.authenticating);
    await mockWait(step);
    if (key == 'keychanged' && !request.acceptNewPeerKey) {
      throw const KdError(KdErrorCode.peerKeyChanged, 'peer key differs from the one seen before');
    }
    final saved = request.password == null ? _savedPasswords[savedKey] : null;
    if (saved == false) {
      _savedPasswords.remove(savedKey);
      throw const KdError(KdErrorCode.savedPasswordRejected, 'saved password was rejected');
    }
    final fixed = request.password == peerPassword;
    final oneTime = request.password == peerOneTimePassword;
    if (key.startsWith('pw') && !fixed && !oneTime && saved != true) {
      throw KdError(
        KdErrorCode.wrongPassword,
        request.password == null ? 'password required' : 'wrong password',
      );
    }
    if ((saved != true && !fixed && !oneTime) || key == 'timeout' || key == 'reject') {
      stage(SessionStateKind.waitingApproval);
      if (key == 'timeout') {
        await mockWait(step * 6);
        throw const KdError(KdErrorCode.timeout, 'no answer');
      }
      if (_approvalGate case final gate? when !gate.isCompleted) {
        await gate.future;
        _approvalGate = null;
      } else {
        await mockWait(
          key == 'slow' && step != Duration.zero ? const Duration(seconds: 8) : step * 2,
        );
      }
      if (key == 'reject') throw const KdError(KdErrorCode.rejected, 'declined by the remote user');
    }

    final passwordSaved = request.rememberPassword && fixed && savedKey != null;
    if (passwordSaved) _savedPasswords[savedKey] = true;
    stage(SessionStateKind.connected);
    final info = _peerInfo(id);
    return _createViewer(
      id,
      info.name,
      info.platform,
      viewerName: viewerName == 'You'
          ? options.demoData?.personName(MockDemo.mia) ?? viewerName
          : viewerName,
      viewOnly: request.viewOnly,
      passwordSaved: passwordSaved,
      preferredVideoCodec: request.preferredVideoCodec,
    );
  }

  MockRemoteSession _createViewer(
    String id,
    String name,
    DevicePlatform platform, {
    String viewerName = 'You',
    bool viewOnly = false,
    bool passwordSaved = false,
    VideoCodec preferredVideoCodec = VideoCodec.auto,
  }) {
    final session = MockRemoteSession(
      options: options,
      sessionId: 'mock-${++_sessionSeq}',
      peerId: id,
      peerName: name,
      viewerName: viewerName,
      passwordSaved: passwordSaved,
      peerPlatform: platform,
      preferredVideoCodec: preferredVideoCodec,
      quality: _settings.defaultQuality,
      keyboardMode: _settings.keyboardMode,
      macShortcutMapping: _settings.macShortcutMapping,
      viewOnly: viewOnly,
      localFileSystem: _localFs,
      workspaceZoomPreferences: _workspaceZoom.putIfAbsent(recentKey(id), () => {}),
      random: _random,
    );
    session.configureSecondScreen(mockSecondScreen);
    _sessions.add(session);
    session.permissionChanges.listen((_) {
      _voice.grantsChanged(session.sessionId, hosted: false);
      if (!session.grantedPermissions.contains(SessionPermission.camera) &&
          _camera.sessionCamera(session.sessionId).state?.phase == CameraPhase.viewing) {
        _camera.revoked(session.sessionId, hosted: false);
      }
    });
    late StreamSubscription<SessionState> sub;
    sub = session.state.listen(
      (s) {
        if (s.isClosed) {
          _voice.ended(session.sessionId, hosted: false);
          _camera.ended(session.sessionId, hosted: false);
          _sessions.remove(session);
          unawaited(sub.cancel());
        }
      },
      onDone: () {
        _voice.ended(session.sessionId, hosted: false);
        _camera.ended(session.sessionId, hosted: false);
        _sessions.remove(session);
      },
    );
    _touchRecent(id, name, platform);
    return session;
  }

  void _touchRecent(String id, String name, DevicePlatform platform) {
    final key = recentKey(id);
    final pinned =
        _recents.where((entry) => recentKey(entry.peerId) == key).firstOrNull?.pinned ?? false;
    _recents = [
      RecentConnection(
        peerId: id,
        name: name,
        platform: platform,
        lastConnectedAt: options.now(),
        online: true,
        alias: _aliases[key] ?? '',
        pinned: pinned,
      ),
      ..._recents.where((r) => recentKey(r.peerId) != key),
    ]..sort(compareRecents);
    _recentsController.add(currentRecentConnections);
  }

  static String _normalize(String address) {
    var a = address.trim().toLowerCase();
    if (!a.contains('://')) a = 'https://$a';
    while (a.endsWith('/')) {
      a = a.substring(0, a.length - 1);
    }
    return a;
  }

  static String _fingerprintFor(String s) {
    var h = 0x811c9dc5;
    for (final c in s.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xFFFFFFFF;
    }
    final r = math.Random(h);
    final hex = List.generate(32, (_) => r.nextInt(16).toRadixString(16)).join();
    return [for (var i = 0; i < 32; i += 4) hex.substring(i, i + 4)].join(' ');
  }

  @override
  Future<ServerProbe> probeServer(String address) async {
    await mockWait(options.stepDelay);
    final lower = address.trim().toLowerCase();
    if (lower.isEmpty || lower.contains('unreachable')) {
      throw const KdError(KdErrorCode.network, 'cannot reach server');
    }
    if (lower.contains('badkey')) {
      throw const KdError(KdErrorCode.serverKeyMismatch, 'server key differs from the pinned one');
    }
    final normalized = _normalize(address);
    final isHttp = normalized.startsWith('http://');
    return ServerProbe(
      address: normalized,
      fingerprint: _fingerprintFor(normalized),
      isHttp: isHttp,
      isFirstUse: !_trusted.contains(normalized),
      isSelfSigned: !isHttp && options.selfSignedTls,
      serverName: Uri.tryParse(normalized)?.host,
    );
  }

  @override
  Future<void> trustServer(String address, String fingerprint) async {
    requireMockSettingsUnlocked();
    final normalized = _normalize(address);
    if (_fingerprintFor(normalized) != fingerprint) {
      throw const KdError(KdErrorCode.serverKeyMismatch, 'fingerprint does not match');
    }
    _trusted.add(normalized);
  }

  @override
  Stream<List<RecentConnection>> get recentConnections => _recentsController.stream;
  @override
  List<RecentConnection> get currentRecentConnections => List.unmodifiable(_recents);

  @override
  Future<void> removeRecentConnection(String peerId) async {
    _recents.removeWhere((r) => recentKey(r.peerId) == recentKey(peerId));
    _recentsController.add(currentRecentConnections);
  }

  @override
  Future<void> setRecentAlias(String peerId, String alias) async {
    final key = recentKey(peerId);
    if (key.isEmpty) throw const KdError(KdErrorCode.invalidArgument, 'Missing peer ID');
    final label = alias.trim();
    if (label.isEmpty) {
      _aliases.remove(key);
    } else {
      _aliases[key] = label;
    }
    final index = _recents.indexWhere((entry) => recentKey(entry.peerId) == key);
    if (index >= 0) _recents[index] = _recents[index].copyWith(alias: label);
    _recentsController.add(currentRecentConnections);
  }

  @override
  Future<void> setRecentPinned(String peerId, bool pinned) async {
    final index = _recents.indexWhere((entry) => recentKey(entry.peerId) == recentKey(peerId));
    if (index < 0) throw const KdError(KdErrorCode.notFound, 'Recent connection not found');
    _recents[index] = _recents[index].copyWith(pinned: pinned);
    _recents.sort(compareRecents);
    _recentsController.add(currentRecentConnections);
  }

  @override
  Future<List<ConnectCandidate>> resolveConnectTarget(String text) =>
      resolveTargets(text, _aliases, _recents, this);

  // QR codes ---------------------------------------------------------------

  /// Successful decisions from [approveWebLogin] / [rejectWebLogin], in order.
  final List<String> approvedWebLogins = [];
  final List<String> rejectedWebLogins = [];
  final _adminWebLogins = <String>{};

  @override
  Future<QrAction> resolveQr(String payload) async {
    await mockWait(options.stepDelay ~/ 3);
    final action = MockQr.resolve(payload, accountName: signedInAccount);
    if (action is QrWebLogin && action.isAdmin) {
      _adminWebLogins.add(action.requestId);
      _pendingAdminApprover(action.requestId);
    }
    return action;
  }

  AccountUser _pendingAdminApprover(String requestId) {
    final user = currentUser;
    if (user == null) throw const KdError(KdErrorCode.notSignedIn, 'no account');
    if (!user.isAdmin) throw const KdError('forbidden', 'An administrator account is required');
    if (approvedWebLogins.contains(requestId) || rejectedWebLogins.contains(requestId)) {
      throw const KdError(KdErrorCode.qrExpired, 'The login request has ended');
    }
    return user;
  }

  void _checkAdminDecision(String requestId) {
    if (_adminWebLogins.contains(requestId) && !_pendingAdminApprover(requestId).adminTrusted) {
      throw const KdError(
        KdErrorCode.qrApproverUntrusted,
        'Sign in with two-step verification or from an allowed network first',
      );
    }
  }

  @override
  Future<void> approveWebLogin(String requestId) async {
    await mockWait(options.stepDelay);
    if (signedInAccount == null) {
      throw const KdError(KdErrorCode.notSignedIn, 'no account');
    }
    _checkAdminDecision(requestId);
    if (requestId == 'slowfail') throw const KdError(KdErrorCode.network, 'network failure');
    approvedWebLogins.add(requestId);
    recordMockQrDecision(approved: true);
  }

  @override
  Future<void> rejectWebLogin(String requestId) async {
    _checkAdminDecision(requestId);
    rejectedWebLogins.add(requestId);
    recordMockQrDecision(approved: false);
  }

  @override
  Future<String> createConnectQr() async {
    if (_hostServiceConnection.controllerOnly) {
      throw const KdError('offline', 'The service control panel is unavailable in this session');
    }
    return MockQr.connectPayload(
      peerId: _registeredId ?? _deviceId,
      peerName: localDevice.name,
      platform: options.platform,
      password: _otp,
      serverAddress: _settings.serverAddress.isEmpty ? null : _settings.serverAddress,
    );
  }

  // Settings ---------------------------------------------------------------

  @override
  String get mockServerAddress => _settings.serverAddress;

  @override
  bool get usesDefaultServer =>
      options.defaultServer.isNotEmpty &&
      _settings.serverAddress.isNotEmpty &&
      _normalize(_settings.serverAddress) == _normalize(options.defaultServer);

  @override
  Future<AppSettings> loadSettings() async => _settings;

  @override
  Future<void> saveSettings(AppSettings settings) async {
    final old = _settings;
    if (old.approvalMode != settings.approvalMode &&
        hostSecurity.managed.contains('approvalMode')) {
      throw const KdError(KdErrorCode.managed, 'approvalMode');
    }
    if (protectedSettingsChanged(old, settings)) requireMockSettingsUnlocked();
    proxyUrl(settings.proxy);
    _settings = settings;
    if (old.otpLength != settings.otpLength) _otp = _newOtp(settings.otpLength);
    if (old.serverAddress != settings.serverAddress) {
      if (settings.serverAddress.isEmpty) {
        setServerStatus(const ServerStatus.offline());
      } else {
        final f = _goOnline();
        if (!options.animate) await f;
      }
    }
    if (old.proxy != settings.proxy && proxyApplyError != null) throw proxyApplyError!;
  }

  /// Makes the next proxy change fail the way a native client does when the new
  /// route cannot register yet: the settings are kept and the error is thrown.
  KdError? proxyApplyError;

  // Lifecycle --------------------------------------------------------------

  /// Closes sessions and cancels every timer. The client is unusable after.
  @override
  void applyMockHostPermissions(String id, Set<SessionPermission> permissions) {
    final index = _hostSessions.indexWhere((session) => session.sessionId == id);
    if (index < 0) throw const KdError('not_found', 'Host session ended');
    final old = _hostSessions[index];
    if (!old.maxPermissions.containsAll(permissions)) {
      throw const KdError(
        KdErrorCode.permissionDenied,
        'A session can only be narrowed within what was approved',
      );
    }
    final mapped = <Permission>{
      for (final permission in permissions)
        ...switch (permission) {
          SessionPermission.clipboardRead ||
          SessionPermission.clipboardWrite => {Permission.clipboard},
          SessionPermission.fileRead || SessionPermission.fileWrite => {Permission.file},
          SessionPermission.privacy ||
          SessionPermission.chat ||
          SessionPermission.annotation ||
          SessionPermission.camera => <Permission>{},
          _ => {Permission.values.byName(permission.name)},
        },
    };
    _hostSessions[index] = HostSessionInfo(
      sessionId: old.sessionId,
      controllerName: old.controllerName,
      controllerId: old.controllerId,
      startedAt: old.startedAt,
      permissions: mapped,
      sessionPermissions: Set.unmodifiable(permissions),
      maxPermissions: old.maxPermissions,
      controllerPlatform: old.controllerPlatform,
      path: old.path,
      directRoute: old.directRoute,
      bytesSent: old.bytesSent,
      bytesReceived: old.bytesReceived,
      approval: old.approval,
      workspaceAdjustment: old.workspaceAdjustment,
      virtualDisplay: permissions.contains(SessionPermission.input) ? old.virtualDisplay : null,
      matchedDisplay: permissions.containsAll({SessionPermission.view, SessionPermission.input})
          ? old.matchedDisplay
          : null,
      appView: permissions.containsAll({SessionPermission.view, SessionPermission.input})
          ? old.appView
          : null,
      annotation: switch (old.annotation) {
        final state?
            when !state.closed &&
                state.available != permissions.contains(SessionPermission.annotation) =>
          AnnotationState(
            supported: true,
            available: permissions.contains(SessionPermission.annotation),
            revision: state.revision + 1,
          ),
        _ => old.annotation,
      },
    );
    _hostController.add(currentHostSessions);
    _voice.grantsChanged(id, hosted: true);
    if (!permissions.contains(SessionPermission.camera)) _camera.revoked(id, hosted: true);
  }

  Future<void> dispose() async {
    await mockVirtualDisplayDriver.dispose();
    await mockSecondScreen.dispose();
    await mockCast.dispose();
    _disposed = true;
    await mockKvm.dispose();
    await _maintenance?.dispose();
    await mockGroupChat.dispose();
    _serverRetry?.cancel();
    _hostTrafficTimer?.cancel();
    disposeElevation();
    await cancelInstall();
    unawaited(_installProgress.close());
    unawaited(_installChanges.close());
    unawaited(_hostEnds.close());
    unawaited(_hostRejections.close());
    unawaited(_controlSwitchEvents.close());
    disposeHostSecurity();
    disposeAgentAccess();
    disposeAccount();
    disposeClientAssistance();
    unawaited(_fixedChanges.close());
    for (final request in List.of(_pendingApprovals)) {
      request.simulateWithdrawal();
    }
    for (final t in _timers) {
      t.cancel();
    }
    for (final s in List.of(_sessions)) {
      await s.close();
    }
    await _voice.dispose();
    mockHostCollaboration.room.dispose();
    await _camera.dispose();
    for (final chat in _hostChats.values) {
      chat.dispose();
    }
    _hostChats.clear();
    for (final c in <StreamController<Object?>>[
      _statusController,
      _incoming,
      _hostController,
      _hostBackendController,
      _serviceConnectionController,
      _hostServiceStatusController,
      _hostActivityController,
      _permissionController,
      _stageController,
      _recentsController,
    ]) {
      unawaited(c.close());
    }
  }
}
