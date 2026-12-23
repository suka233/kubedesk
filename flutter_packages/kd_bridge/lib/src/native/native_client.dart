import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:kd_texture/kd_texture.dart';

import '../../kd_bridge.dart';
import '../group_chat_store.dart';
import '../recent_targets.dart';
import 'android_host_approvals.dart';
import 'generated/api.dart' as rust;
import 'generated/frb_generated.dart';
import 'native_account.dart';
import 'native_annotation.dart';
import 'native_assistance.dart';
import 'native_camera.dart';
import 'native_cast.dart';
import 'native_chat.dart';
import 'native_collaboration.dart';
import 'native_elevation.dart';
import 'native_group_chat.dart';
import 'native_host_security.dart';
import 'native_kvm.dart';
import 'native_maintenance.dart';
import 'native_qr.dart';
import 'native_second_screen.dart';
import 'native_session.dart';
import 'native_store.dart';
import 'native_voice.dart';
import 'native_windows_install.dart';

/// Compatibility alias for native embedders.
typedef NativeAttempt<T> = ClientAttempt<T>;

/// Real SDK client. A single Flutter engine owns all sessions and textures.
class NativeKubeDeskClient
    implements
        KubeDeskClient,
        VirtualDisplayDriverAccess,
        DesktopMaintenanceClient,
        DefaultServerClient,
        PhoneHostClient,
        ClientAssistance,
        HostAgentAccess,
        HostPanel,
        HostAnnotationAccess,
        HostCollaborationProvider,
        HostGroupChatProvider,
        HostVirtualDisplayAccess,
        HostMatchWindowAccess,
        HostAppViewAccess,
        AccountService,
        HostSecurityAccess,
        VoiceClient,
        CameraClient,
        ConnectTargets,
        HostPlatformSupportAccess,
        ControlSwitchAccess {
  /// Enable [cursorFollow] when the desktop session view presents a local pointer.
  factory NativeKubeDeskClient({
    String? serverAddress,
    String? serverKey,
    bool cursorFollow = false,
  }) => Platform.isWindows
      ? _WindowsKubeDeskClient(
          cursorFollow,
          serverAddress: serverAddress,
          serverKey: serverKey,
        )
      : NativeKubeDeskClient._(
          cursorFollow,
          serverAddress: serverAddress,
          serverKey: serverKey,
        );

  NativeKubeDeskClient._(
    this._cursorFollow, {
    this.serverAddress,
    this.serverKey,
  });

  late final _hostCollaboration = NativeHostCollaboration(
    (request) => nativeCall(() => rust.clientAssistance(payload: jsonEncode(request))),
  );

  @override
  HostCollaborationAccess get hostCollaborationAccess => _hostCollaboration;

  final _groupChat = GroupChatStore(
    (text) => nativeCall(() => rust.hostGroupChatSend(text: text)),
    host: true,
  );

  @override
  GroupChatAccess get hostGroupChatAccess => _groupChat;

  final bool _cursorFollow;

  @override
  HostPlatformSupport get hostPlatformSupport => _hostPlatformSupport;
  HostPlatformSupport _hostPlatformSupport = const HostPlatformSupport.supported();

  late final NativeQr _qr;

  /// Optional deployment overrides. A configured server always requires a pin.
  final String? serverAddress;
  final String? serverKey;
  late NativeStore _store;
  Future<void> _settingsWrites = Future.value();
  late final NativeClientAssistance _assistance = NativeClientAssistance(
    store: _store,
    call: (payload) => rust.clientAssistance(payload: payload),
    connect: _connectAssistance,
  );
  late final NativeAccount _account = NativeAccount(
    call: (payload) => rust.accountCall(payload: payload),
    canClaimDevice: () => hostPlatformSupport.canHost,
    server: () => _store.settings.serverAddress.isEmpty
        ? ''
        : _normalize(_store.settings.serverAddress).toString(),
  );
  late final NativeHostSecurity _security = NativeHostSecurity(
    call: (payload) => nativeCall(() => rust.clientAssistance(payload: payload)),
  );
  late final _voice = NativeVoice(
    (payload) => nativeCall(() => rust.clientAssistance(payload: payload)),
  );
  late final _camera = NativeCamera(
    (payload) => nativeCall(() => rust.clientAssistance(payload: payload)),
  );
  @override
  CameraSession sessionCamera(String sessionId, {bool hosted = false}) =>
      _camera.sessionCamera(sessionId, hosted: hosted);
  @override
  Stream<IncomingCameraRequest> get incomingCameraRequests => _camera.incomingCameraRequests;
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
  @override
  HostSecuritySettings get hostSecurity => _security.hostSecurity;
  @override
  Stream<HostSecuritySettings> get hostSecurityChanges => _security.hostSecurityChanges;
  @override
  Future<void> setHostSecurity(HostSecuritySettings settings) =>
      _security.setHostSecurity(settings);
  @override
  bool get hasSettingsPin => _security.hasSettingsPin;
  @override
  bool get settingsLocked => _security.settingsLocked;
  @override
  DateTime? get settingsUnlockedUntil => _security.settingsUnlockedUntil;
  @override
  Stream<SettingsLockState> get settingsLockStateChanges => _security.settingsLockStateChanges;
  @override
  Stream<bool> get settingsLockChanges => _security.settingsLockChanges;
  @override
  Future<void> unlockSettings(String pin) => _security.unlockSettings(pin);
  @override
  void lockSettings() => _security.lockSettings();
  @override
  Future<void> setSettingsPin(String? pin) => _security.setSettingsPin(pin);
  @override
  Future<void> setDeviceId(String id) async {
    final registered = await _security.changeDeviceId(id);
    if (registered == null) return;
    _device = LocalDevice(
      id: registered,
      name: _device.name,
      fingerprint: _device.fingerprint,
      platform: _device.platform,
    );
    _setStatus(ServerStatus.online(registered));
  }

  Future<String> _hostSetting(String kind, [String text = '']) =>
      nativeCall(() => rust.clientAssistance(payload: jsonEncode({'kind': kind, 'text': text})));

  @override
  Future<void> setDeviceName(String name) async {
    final label = jsonDecode(await _hostSetting('set_device_name', name)) as String;
    _setDeviceName(label);
  }

  String? _dataDir;
  final _status = StreamController<ServerStatus>.broadcast();
  final _requests = StreamController<IncomingRequest>.broadcast();
  late final _kvm = NativeKvm(
    (payload) async {
      await nativeCall(
        () => rust.clientAssistance(payload: jsonEncode({'kind': 'kvm', 'text': payload})),
      );
    },
    _requests.add,
  );

  @override
  KvmApi get kvm => _kvm;

  final _incomingApprovals = <int, _NativeIncoming>{};
  late final NativeCast _cast = NativeCast(() => _sharing, () => proxyUrl(_store.settings.proxy));
  @override
  CastApi get cast => _cast;
  final _secondScreen = NativeSecondScreen();

  @override
  SecondScreenApi get secondScreen {
    _secondScreen.start();
    return _secondScreen;
  }

  @override
  VirtualDisplayDriverApi get virtualDisplayDriver {
    _secondScreen.start();
    return _secondScreen.driver;
  }

  AndroidHostApprovals? _androidHostApprovals;

  /// Android approval state, available after the client starts.
  AndroidHostApprovals? get androidHostApprovals => _androidHostApprovals;

  final _hosts = StreamController<List<HostSessionInfo>>.broadcast();
  final _permissions = StreamController<SystemPermissionStatus>.broadcast();
  SystemPermissionStatus? _lastPermissions;
  final _recent = StreamController<List<RecentConnection>>.broadcast();
  final _backendChanges = StreamController<HostBackend>.broadcast();
  final _serviceConnectionChanges = StreamController<HostServiceConnection>.broadcast();
  final _hostServiceStatusChanges = StreamController<WindowsHostStatus?>.broadcast();
  final _hostActivity = StreamController<HostActivity>.broadcast();
  final _hostEnds = StreamController<HostSessionEnd>.broadcast();
  final _hostRejections = StreamController<HostRejection>.broadcast();
  final _controlSwitchEvents = StreamController<ControlSwitchEvent>.broadcast();
  final _incomingSwitches = <(String, int)>{};
  @override
  Stream<ControlSwitchEvent> get controlSwitchEvents => _controlSwitchEvents.stream;

  Future<String> _switchCall(String kind, String sessionId, {int? id, bool? allow}) => nativeCall(
    () => rust.clientAssistance(
      payload: jsonEncode({
        'kind': kind,
        'session_id': sessionId,
        if (id != null) 'id': '$id',
        'allow': ?allow,
      }),
    ),
  );

  @override
  Future<ControlSwitchAvailability> controlSwitchAvailability(String sessionId) async {
    final code = jsonDecode(await _switchCall('control_switch_availability', sessionId)) as String?;
    return ControlSwitchAvailability(code == null ? null : ControlSwitchReason.fromCode(code));
  }

  @override
  Future<void> requestControlSwitch(String sessionId) async {
    await _switchCall('control_switch_request', sessionId);
  }

  @override
  Future<void> answerControlSwitch(String sessionId, int requestId, {required bool allow}) async {
    await _switchCall('control_switch_answer', sessionId, id: requestId, allow: allow);
  }

  @override
  Stream<HostSessionEnd> get hostSessionEnds => _hostEnds.stream;
  @override
  Stream<HostRejection> get hostRejections => _hostRejections.stream;
  final _hostChats = <String, NativeChat>{};
  ApprovalMode? _hostApprovalMode;
  DevicePlatform get _platform => Platform.isAndroid
      ? DevicePlatform.android
      : Platform.isIOS
      ? DevicePlatform.ios
      : Platform.isMacOS
      ? DevicePlatform.macos
      : Platform.isWindows
      ? DevicePlatform.windows
      : DevicePlatform.linux;
  final _fixed = StreamController<bool>.broadcast();
  final _sessions = <String, NativeRemoteSession>{};
  final _stages =
      <String, ({void Function(SessionStateKind)? stage, void Function(String)? sas})>{};
  final _earlyEvents = <String, List<rust.NativeEvent>>{};
  final _probed = <String, String>{};
  final _activeHosts = <HostSessionInfo>[];
  StreamSubscription<rust.NativeEvent>? _events;
  int _clientEventCount = 0;
  Future<void>? _accountRestore;
  ServerStatus _currentStatus = const ServerStatus.offline();
  LocalDevice _device = const LocalDevice(
    name: 'KubeDesk',
    fingerprint: '',
    platform: DevicePlatform.unknown,
  );
  String _otp = '';
  int _operation = 0;
  NativeDesktopMaintenance? _maintenance;
  Timer? _permissionTimer;
  bool _permissionPoll = false;
  bool _sharing = false;
  HostServiceConnection _serviceConnection = HostServiceConnection.notRunning;
  WindowsHostStatus? _hostServiceStatus;
  String? _controllerName;
  String _serviceServer = '';
  String _serviceServerKey = '';
  LocalDevice? _applicationDevice;
  final _hostPaths = <String, String>{};

  /// True while incoming-host controls belong to the installed local service.
  bool get serviceMode => _serviceMode;
  bool get _serviceMode => _serviceConnection == HostServiceConnection.attached;

  @override
  HostBackend get hostBackend => _serviceMode ? HostBackend.service : HostBackend.app;
  @override
  Stream<HostBackend> get hostBackendChanges => _backendChanges.stream;
  @override
  HostServiceConnection get hostServiceConnection => _serviceConnection;
  @override
  Stream<HostServiceConnection> get hostServiceConnectionChanges =>
      _serviceConnectionChanges.stream;
  @override
  WindowsHostStatus? get hostServiceStatus => _hostServiceStatus;
  @override
  Stream<WindowsHostStatus?> get hostServiceStatusChanges => _hostServiceStatusChanges.stream;
  @override
  Stream<HostActivity> get hostActivity => _hostActivity.stream;
  @override
  Future<void> clearHostAnnotations() async {
    await nativeCall(
      () => rust.clientAssistance(payload: jsonEncode({'kind': 'host_annotation_clear'})),
    );
  }

  @override
  Future<void> closeHostAnnotations() async {
    await nativeCall(
      () => rust.clientAssistance(payload: jsonEncode({'kind': 'host_annotation_close'})),
    );
  }

  @override
  Chat hostChat(String sessionId) {
    if (!_activeHosts.any((session) => session.sessionId == sessionId)) {
      throw const KdError('closed', 'The host session has ended');
    }
    return _hostChats.putIfAbsent(
      sessionId,
      () => NativeChat(
        (text) => nativeCall(() async {
          await rust.clientAssistance(
            payload: jsonEncode({
              'kind': 'host_chat',
              'session_id': sessionId,
              'text': text,
            }),
          );
        }),
      ),
    );
  }

  /// The application's separate controller identity, when service mode is active.
  @override
  LocalDevice? get applicationDevice => _applicationDevice;

  /// Transport paths reported by the service for the current incoming sessions.
  Map<String, String> get currentHostPaths => Map.unmodifiable(_hostPaths);

  @override
  bool get isScreenSharing => _sharing;

  @override
  Future<void> setScreenSharing(bool enabled) async {
    if (!Platform.isAndroid) {
      throw const KdError('unsupported', 'Phone sharing requires Android');
    }
    try {
      final info = await nativeCall(
        () => rust.setAndroidHost(enabled: enabled),
      );
      _sharing = enabled;
      _updateClient(info);
      if (!enabled) await KdTexture.stopProjection();
      await checkSystemPermissions();
    } catch (_) {
      if (enabled) await KdTexture.stopProjection();
      rethrow;
    }
  }

  @override
  DesktopMaintenance? get maintenance => _maintenance;

  /// Resolves the SDK's persistent platform data directory.
  static Future<void>? _initialization;
  static Future<void> _initialize() {
    if (KdRust.instance.initialized) return Future.value();
    return _initialization ??= () async {
      final libraryPath = await KdTexture.initialize();
      await KdRust.init(externalLibrary: ExternalLibrary.open(libraryPath));
    }();
  }

  static Future<String> defaultDataDir() async {
    await _initialize();
    return Platform.isAndroid || Platform.isIOS ? KdTexture.dataDirectory() : rust.defaultDataDir();
  }

  /// Writes a viewer IME diagnostic through the native log filter.
  static void logViewerIme(String message) {
    if (KdRust.instance.initialized) rust.logViewerIme(message: message);
  }

  /// Writes a Dart exception to the native diagnostic log once the bridge is ready.
  static void logDartError(String message) {
    if (KdRust.instance.initialized) rust.logDartError(message: message);
  }

  /// Writes remote app lifecycle metadata through the native log filter.
  static void logAppView(String message) {
    if (KdRust.instance.initialized) rust.logAppView(message: message);
  }

  /// Drains the native runtime's sessions before the desktop engine is destroyed.
  static Future<void> stopForExit() async {
    if (KdRust.instance.initialized) await nativeCall(rust.stop);
  }

  /// Connects update installation to the current desktop workspace.
  void configureDesktopUpdates({
    required Future<UpdatePresence> Function() presence,
    required Future<void> Function() quit,
  }) => _maintenance?.configureUpdateLifecycle(presence: presence, quit: quit);

  /// Hands off a verified update during normal desktop exit.
  Future<void> installUpdateOnExit() async => _maintenance?.installOnExit();

  /// Pauses automatic restarts before the workspace begins to quit.
  void beginDesktopExit() => _maintenance?.beginExit();

  /// Restores the macOS agent after the updated desktop has started.
  void restoreUpdateHelper() => _maintenance?.restoreHelperAfterLaunch();

  /// Emitted after a fixed verifier has actually been changed in the SDK.
  @override
  Stream<bool> get fixedPasswordChanges => _fixed.stream;

  @override
  Future<void> start({required String dataDir}) async {
    if (_dataDir != null) {
      throw StateError('The native client is already started');
    }
    await _initialize();
    _dataDir = dataDir;
    await nativeCall(() async => rust.prepareSettingsDirectory(path: dataDir));
    _store = NativeStore(Directory(dataDir));
    await _store.load();
    _qr = NativeQr(
      server: () => _normalize(_store.settings.serverAddress),
      fingerprint: () => rust.serverFingerprint(
        key: base64Decode(
          _store.pins[_normalize(_store.settings.serverAddress).toString()]!,
        ),
      ),
      device: () => localDevice,
      password: () => oneTimePassword,
      currentUser: () => _account.currentUser,
      probe: probeServer,
      call: _account.qrRequest,
    );
    if (serverAddress != null) {
      _store.settings = _store.settings.copyWith(serverAddress: serverAddress);
    }
    await loadSettings(localOnly: true);
    var key = serverKey;
    final embeddedServer = rust.defaultServer();
    if (key == null &&
        embeddedServer.isNotEmpty &&
        _normalize(_store.settings.serverAddress) == _normalize(embeddedServer)) {
      final embeddedKey = rust.defaultServerPublicKey();
      if (embeddedKey.isNotEmpty) key = embeddedKey;
    }
    if (key != null && _store.settings.serverAddress.isNotEmpty) {
      final bytes = base64Decode(key);
      rust.serverFingerprint(key: bytes);
      final address = _normalize(_store.settings.serverAddress).toString();
      final previous = _store.pins[address];
      if (previous != null && previous != key) {
        throw const KdError(
          'server_key_mismatch',
          'The deployment pin differs from the saved pin',
        );
      }
      _store.pins[address] = key;
    }
    final ready = Completer<void>();
    _events = rust.events().listen(
      (event) {
        if (event.kind == 'ready' && !ready.isCompleted) ready.complete();
        _event(event);
      },
      onError: (Object error) {
        if (!ready.isCompleted) ready.completeError(error);
        _setStatus(ServerStatus.error('network', '$error'));
      },
    );
    await ready.future.timeout(const Duration(seconds: 5));
    if (Platform.isLinux) {
      final support =
          jsonDecode(await _hostSetting('host_platform_support')) as Map<String, dynamic>;
      _hostPlatformSupport = HostPlatformSupport.fromJson(support);
    }
    if (Platform.isAndroid) {
      _androidHostApprovals = AndroidHostApprovals(
        incomingRequests.where((request) => request is! CastOffer),
      );
    }
    try {
      await _configure(_store.settings);
    } on KdError catch (error) {
      // Keep identity and offline hosting available while the settings UI can
      // repair an unreachable or untrusted server.
      final info = await nativeCall(
        () => rust.start(
          dataDir: '$dataDir/core',
          server: '',
          serverKey: null,
          approvalMode: _store.settings.approvalMode.name,
          otpLength: _store.settings.otpLength,
          permissions: _store.settings.defaultPermissions.map((p) => p.name).toList(),
          agentEnabled: _store.agentEnabled,
          lanDiscovery: _store.lanDiscovery,
          proxy: proxyUrl(_store.settings.proxy),
        ),
      );
      _updateClient(info);
      if (!_serviceMode) {
        _setStatus(ServerStatus.error(error.code, error.message));
      }
    }
    unawaited(_accountRestore = _restoreAccount());
    if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
      final createMaintenance = Platform.isLinux
          ? NativeLinuxDesktopMaintenance.new
          : NativeDesktopMaintenance.new;
      _maintenance = createMaintenance(
        dataDir: dataDir,
        store: _store,
        activeSessions: () => _sessions.length + _activeHosts.length + _stages.length,
        server: () {
          final address = _store.settings.serverAddress.isEmpty
              ? ''
              : _normalize(_store.settings.serverAddress).toString();
          return (address: address, pin: _store.pins[address] ?? '');
        },
        proxy: () => proxyUrl(_store.settings.proxy),
        hostDevice: () => localDevice,
        hasFixedPassword: () => hasFixedPassword,
        setFixedPassword: setFixedPassword,
        beginHostHandoff: () async {
          await _hostSetting('host_handoff_begin');
        },
        finishHostHandoff: () async {
          await _hostSetting('host_handoff_finish');
        },
        prepareToExit: () async {
          await nativeCall(rust.stop);
        },
        closeUpdateSessions: () async {
          await _hostSetting('close_update_sessions');
        },
        hostSetting: _hostSetting,
      );
      await _maintenance!.start();
    }
    try {
      await checkSystemPermissions();
    } catch (_) {
      _publishPermissions(const SystemPermissionStatus(applicable: true));
    }
    if (Platform.isMacOS || Platform.isAndroid) {
      _permissionTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
        if (_permissionPoll) return;
        _permissionPoll = true;
        try {
          await checkSystemPermissions();
        } catch (_) {
          _publishPermissions(const SystemPermissionStatus(applicable: true));
        } finally {
          _permissionPoll = false;
        }
      });
    }
  }

  Future<void> _restoreAccount() async {
    try {
      await _account.configure();
    } on KdError {
      // The account adapter can resume restoration when the server reconnects.
    }
  }

  Future<KdError?> _configure(AppSettings settings) async {
    final address = settings.serverAddress.isEmpty
        ? ''
        : _normalize(settings.serverAddress).toString();
    final pin = _store.pins[address];
    if (address.isNotEmpty && pin == null) {
      throw const KdError(
        'server_key_mismatch',
        'Probe and trust the server before connecting',
      );
    }
    final clientEventCount = _clientEventCount;
    final info = await nativeCall(
      () => rust.start(
        dataDir: '$_dataDir/core',
        server: address,
        serverKey: pin == null ? null : base64Decode(pin),
        approvalMode: settings.approvalMode.name,
        otpLength: settings.otpLength,
        permissions: settings.defaultPermissions.map((p) => p.name).toList(),
        agentEnabled: _store.agentEnabled,
        lanDiscovery: _store.lanDiscovery,
        proxy: proxyUrl(settings.proxy),
      ),
    );
    // A fast registration can publish its result before the local start reply.
    if (info.status != 'connecting' || clientEventCount == _clientEventCount) {
      _updateClient(info);
    }
    final error = info.startError;
    return error == null ? null : KdError(error.code, error.message);
  }

  void _setStatus(ServerStatus status) {
    final becameOnline = status.isOnline && !_currentStatus.isOnline;
    _currentStatus = status;
    _status.add(status);
    if (becameOnline) _account.serverOnline();
  }

  void _updateClient(rust.ClientInfo info) {
    final hasFixedPassword = !_serviceConnection.controllerOnly && info.hasFixedPassword;
    if (_store.hasFixedPassword != hasFixedPassword) {
      _store.hasFixedPassword = hasFixedPassword;
      _fixed.add(hasFixedPassword);
    }
    _otp = _serviceConnection.controllerOnly ? '' : info.oneTimePassword;
    if (Platform.isAndroid && _otp.isEmpty) _sharing = false;
    final device = LocalDevice(
      id: info.deviceId,
      name: _controllerName ?? _device.name,
      fingerprint: info.fingerprint,
      platform: _platform,
    );
    if (_serviceConnection.controllerOnly) {
      _applicationDevice = device;
    }
    _device = device;
    final error = info.startError;
    _setStatus(switch ((error, info.status, info.deviceId)) {
      (final error?, _, _) => ServerStatus.error(error.code, error.message),
      (_, 'online', final id?) => ServerStatus.online(id),
      (_, 'connecting', _) => ServerStatus.connecting(
        retryAt: info.retryAtMs == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(info.retryAtMs!, isUtc: true),
        retryReason: info.retryReason,
      ),
      _ => const ServerStatus.offline(),
    });
  }

  void _setDeviceName(String name) {
    if (name.isEmpty || name == _device.name) return;
    _device = LocalDevice(
      id: _device.id,
      name: name,
      fingerprint: _device.fingerprint,
      platform: _device.platform,
    );
    _setStatus(_currentStatus);
  }

  void _setHostServiceStatus(WindowsHostStatus? status) {
    if (_hostServiceStatus == status) return;
    _hostServiceStatus = status;
    _hostServiceStatusChanges.add(status);
  }

  void _receiveWindowsHostStatus(String text) {
    final value = jsonDecode(text) as Map<String, dynamic>?;
    if (value == null || _serviceConnection.access == HostServiceAccess.unavailable) {
      _setHostServiceStatus(null);
      return;
    }
    final host = value['host'] as Map<String, dynamic>;
    final sessions = host['sessions'] as List<dynamic>?;
    _setHostServiceStatus(
      WindowsHostStatus(
        deviceId: host['device_id'] as String?,
        deviceName: host['device_name'] as String,
        serverStatus: ServerStatusKind.values.byName(host['server_status'] as String),
        readOnlyReason: switch ((value['read_only'], host['panel_access'])) {
          (true, 'different_console_user') => HostServiceReadOnlyReason.differentConsoleUser,
          (true, 'vacant_console_needs_administrator') =>
            HostServiceReadOnlyReason.vacantConsoleNeedsAdministrator,
          (true, _) => HostServiceReadOnlyReason.fullPanelUnavailable,
          _ => null,
        },
        currentWindowsSessionId: host['current_session_id'] as int,
        windowsSessions: sessions == null
            ? null
            : List.unmodifiable(
                sessions.cast<Map<String, dynamic>>().map(
                  (session) => HostWindowsSession(
                    id: session['id'] as int,
                    kind: WindowsSessionKind.values.byName(session['kind'] as String),
                    username: session['username'] as String?,
                    selectable: session['selectable'] as bool,
                  ),
                ),
              ),
      ),
    );
  }

  void _event(rust.NativeEvent event) {
    switch (event.kind) {
      case 'kvm':
        _kvm.receive(event.text);
      case 'kvm_reset':
        _kvm.reset();
      case 'control_switch':
        unawaited(_receiveControlSwitch(event));
      case 'host_elevation':
        if (this case final _WindowsKubeDeskClient windows) {
          windows._elevation.receive(event.text);
        }
      case 'host_security':
        _security.receive(event.text);
      case 'device_name':
        _setDeviceName(event.text);
      case 'approval_mode':
        _hostApprovalMode = ApprovalMode.values.byName(event.text);
      case 'service_mode':
        final mode = jsonDecode(event.text) as Map<String, dynamic>;
        final previousBackend = hostBackend;
        final previousConnection = _serviceConnection;
        _serviceConnection = switch ((mode['enabled'], mode['reason'])) {
          (true, _) => HostServiceConnection.attached,
          (_, 'starting') => HostServiceConnection.starting,
          (_, 'other_session') => HostServiceConnection.otherSession,
          (_, 'read_only') => HostServiceConnection.readOnly,
          _ => HostServiceConnection.notRunning,
        };
        if (_serviceConnection.controllerOnly) {
          _otp = '';
          if (_store.hasFixedPassword) {
            _store.hasFixedPassword = false;
            _fixed.add(false);
          }
        }
        if (_serviceConnection.access == HostServiceAccess.unavailable) {
          _setHostServiceStatus(null);
        }
        if (previousBackend != hostBackend) _backendChanges.add(hostBackend);
        if (previousConnection != _serviceConnection) {
          _serviceConnectionChanges.add(_serviceConnection);
        }
        _controllerName = _serviceConnection.controllerOnly ? mode['app_name'] as String? : null;
        _serviceServer = mode['server'] as String? ?? '';
        final key = mode['server_key'] as List<dynamic>?;
        _serviceServerKey = key == null ? '' : base64Encode(key.cast<int>());
        _applicationDevice = _serviceMode
            ? LocalDevice(
                id: mode['app_device_id'] as String?,
                name: mode['app_name'] as String? ?? _device.name,
                fingerprint: mode['app_fingerprint'] as String,
                platform: _platform,
              )
            : null;
      case 'windows_host_status':
        _receiveWindowsHostStatus(event.text);
      case 'account_user' || 'account_device_claim':
        _account.receive(event);
      case 'agent_enabled' ||
          'agent_paused' ||
          'agent_confirmation' ||
          'agent_stopped' ||
          'agent_confirmation_closed' ||
          'agent_activity' ||
          'lan_discovery':
        _assistance.receive(event);
      case 'host_chat':
        if (_activeHosts.any((session) => session.sessionId == event.sessionId)) {
          (hostChat(event.sessionId) as NativeChat).receive(event.text);
        }
      case 'host_group_chat':
        final value = jsonDecode(event.text) as Map<String, dynamic>;
        _groupChat.receive(nativeGroupChatMessage(value['message'] as Map<String, dynamic>));
      case 'host_activity':
        if (_activeHosts.any(
          (session) => session.sessionId == event.sessionId,
        )) {
          final value = jsonDecode(event.text) as Map<String, dynamic>;
          _hostActivity.add(
            HostActivity(
              sessionId: event.sessionId,
              kind: HostActivityKind.values.byName(value['kind'] as String),
              at: DateTime.fromMillisecondsSinceEpoch(
                value['at_ms'] as int,
                isUtc: true,
              ),
            ),
          );
        }
      case 'host_reset':
        _hostCollaboration.receive('host_collaboration', '[]');
        _closeIncomingApprovals();
        _voice.resetHosted();
        _camera.resetHosted();
        for (final chat in _hostChats.values) {
          unawaited(chat.dispose());
        }
        _hostChats.clear();
        _groupChat.update(const GroupChatState());
        _activeHosts.clear();
        _maintenance?.notifyActiveSessionCountChanged();
        _hostPaths.clear();
        _hosts.add(currentHostSessions);
      case 'host_permissions':
      case 'host_traffic':
        final index = _activeHosts.indexWhere((session) => session.sessionId == event.sessionId);
        if (index >= 0) {
          final old = _activeHosts[index];
          final metadata = jsonDecode(event.text) as Map<String, dynamic>;
          if (metadata['path'] case final String path) {
            _hostPaths[event.sessionId] = path;
          }
          _activeHosts[index] = event.kind == 'host_permissions'
              ? nativeHostUpdated(event, old, metadata)
              : old.withTraffic(
                  path: nativeLinkPath(metadata['path']),
                  directRoute: nativeDirectRoute(metadata['direct_route']),
                  bytesSent: metadata['bytes_sent'] as int? ?? old.bytesSent,
                  bytesReceived: metadata['bytes_received'] as int? ?? old.bytesReceived,
                );
          _hosts.add(currentHostSessions);
        }
      case 'host_annotation':
        final index = _activeHosts.indexWhere(
          (session) => session.sessionId == event.sessionId,
        );
        if (index >= 0) {
          _activeHosts[index] = _activeHosts[index].withAnnotation(
            nativeAnnotationState(jsonDecode(event.text)),
          );
          _hosts.add(currentHostSessions);
        }
      case 'host_workspace':
        final index = _activeHosts.indexWhere(
          (session) => session.sessionId == event.sessionId,
        );
        if (index >= 0) {
          final metadata = jsonDecode(event.text) as Map<String, dynamic>;
          _activeHosts[index] = _activeHosts[index].withWorkspaceAdjustment(
            nativeWorkspaceAdjustment(metadata['workspace_adjustment']),
          );
          _hosts.add(currentHostSessions);
        }
      case 'host_virtual_display':
        final index = _activeHosts.indexWhere((session) => session.sessionId == event.sessionId);
        if (index >= 0) {
          _activeHosts[index] = _activeHosts[index].withVirtualDisplay(
            nativeHostVirtualDisplay(jsonDecode(event.text)),
          );
          _hosts.add(currentHostSessions);
        }
      case 'host_match_window':
        final index = _activeHosts.indexWhere((session) => session.sessionId == event.sessionId);
        if (index >= 0) {
          _activeHosts[index] = _activeHosts[index].withMatchedDisplay(
            nativeMatchedDisplay(jsonDecode(event.text)),
          );
          _hosts.add(currentHostSessions);
        }
      case 'host_app_view':
        final index = _activeHosts.indexWhere((session) => session.sessionId == event.sessionId);
        if (index >= 0) {
          _activeHosts[index] = _activeHosts[index].withAppView(
            nativeAppViewDisplay(jsonDecode(event.text)),
          );
          _hosts.add(currentHostSessions);
        }
      case 'client':
        _clientEventCount++;
        _updateClient(event.client!);
      case 'connecting':
        _setStatus(const ServerStatus.connecting());
      case 'authenticating':
        _secondScreen.stage(event.operationId, SessionStateKind.authenticating, event.text);
        final callbacks = _stages[event.operationId];
        callbacks?.stage?.call(SessionStateKind.authenticating);
        if (event.text.isNotEmpty) callbacks?.sas?.call(event.text);
      case 'waitingApproval':
        _secondScreen.stage(event.operationId, SessionStateKind.waitingApproval, event.text);
        _stages[event.operationId]?.stage?.call(SessionStateKind.waitingApproval);
      case 'incoming':
        final request = _NativeIncoming(event.incoming!);
        _incomingApprovals[request.info.requestId] = request;
        _requests.add(request);
      case 'cast_receiver':
        _cast.updateReceiver(jsonDecode(event.text) as Map<String, dynamic>);
      case 'cast_offer':
        _requests.add(_cast.offer(event.incoming!, jsonDecode(event.text) as Map<String, dynamic>));
      case 'cast_sending':
        _cast.sendingEvent(event.operationId, jsonDecode(event.text) as Map<String, dynamic>);
      case 'second_screen_session':
        _secondScreen.receive(jsonDecode(event.text) as Map<String, dynamic>);
      case 'second_screen_incoming':
        final info = event.session!;
        final metadata = jsonDecode(event.text) as Map<String, dynamic>;
        final session = NativeRemoteSession(
          info,
          viewOnly: !info.inputAllowed,
          keyboardMode: _store.settings.keyboardMode,
          supportsPen: metadata['supports_pen'] == true,
        );
        _sessions[session.sessionId] = session;
        _maintenance?.notifyActiveSessionCountChanged();
        _secondScreen.receive(metadata, session);
      case 'cast_incoming':
        final info = event.session!;
        final metadata = jsonDecode(event.text) as Map<String, dynamic>;
        final session = NativeRemoteSession(
          info,
          viewOnly: !info.inputAllowed,
          keyboardMode: _store.settings.keyboardMode,
        );
        _sessions[session.sessionId] = session;
        _maintenance?.notifyActiveSessionCountChanged();
        _cast.incoming(
          session,
          metadata['source_name'] as String,
          metadata['control_allowed'] == true,
        );
      case 'incoming_closed':
        final id = int.parse(event.text);
        _incomingApprovals.remove(id)?.finish();
        _cast.offerClosed(id);
      case 'host_collaboration' || 'host_collaboration_notice':
        _hostCollaboration.receive(event.kind, event.text);
      case 'host_started':
        final metadata = jsonDecode(event.text) as Map<String, dynamic>;
        if (metadata['path'] case final String path) {
          _hostPaths[event.sessionId] = path;
        }
        _activeHosts.add(nativeHostStarted(event));
        _maintenance?.notifyActiveSessionCountChanged();
        _hosts.add(currentHostSessions);
      case 'host_ended':
        _voice.ended(event.sessionId, hosted: true);
        _camera.ended(event.sessionId, hosted: true);
        final (:reason, :by) = nativeEndReason(event.text);
        _hostEnds.add(
          HostSessionEnd(
            sessionId: event.sessionId,
            reason: _hostEndReason(reason),
            disconnectedBy: by,
          ),
        );
        unawaited(_hostChats.remove(event.sessionId)?.dispose());
        _hostPaths.remove(event.sessionId);
        final index = _activeHosts.indexWhere(
          (session) => session.sessionId == event.sessionId,
        );
        if (index >= 0) _activeHosts.removeAt(index);
        _maintenance?.notifyActiveSessionCountChanged();
        _hosts.add(currentHostSessions);
      case 'host_rejection':
        final rejection = jsonDecode(event.text) as Map<String, dynamic>;
        _hostRejections.add(
          HostRejection(
            code: rejection['code'] as String,
            at: DateTime.fromMillisecondsSinceEpoch(rejection['at_ms'] as int, isUtc: true),
            sourceAddress: rejection['source_address'] as String?,
          ),
        );
      case 'host_error':
        // Host diagnostics do not change the registration state.
        break;
      case 'voice_state' || 'host_voice_state':
        _voice.receive(event.sessionId, hosted: event.kind == 'host_voice_state', json: event.text);
      case 'camera_state' || 'host_camera_state':
        _camera.receive(
          event.sessionId,
          hosted: event.kind == 'host_camera_state',
          json: event.text,
        );
      case 'health' ||
          'game_mode' ||
          'second_screen_companion' ||
          'stats' ||
          'first_frame' ||
          'app_stage_frame' ||
          'chat' ||
          'closed' ||
          'displays' ||
          'display_textures' ||
          'display_failed' ||
          'display_recovered' ||
          'match_window' ||
          'app_view' ||
          'app_view_windows' ||
          'app_view_drag' ||
          'app_view_notification' ||
          'app_view_badge' ||
          'app_view_caret' ||
          'app_view_files' ||
          'jobs' ||
          'clipboard' ||
          'clipboard_state' ||
          'cursor' ||
          'input_source' ||
          'windows_sessions' ||
          'permissions' ||
          'terminal' ||
          'forward' ||
          'feature_error' ||
          'workspace_target':
      case 'assistance' ||
          'session_elevation' ||
          'session_permissions' ||
          'session_annotation' ||
          'session_ink' ||
          'group_chat_state' ||
          'group_chat_message' ||
          'collaboration_state' ||
          'collaboration_holder_position' ||
          'collaboration_pointer' ||
          'collaboration_signal' ||
          'collaboration_notice' ||
          'reconnecting' ||
          'reconnect_approval' ||
          'reconnect_authenticating' ||
          'reconnected':
        final session = _sessions[event.sessionId];
        if (session != null) {
          session.handleEvent(event);
          if (event.kind == 'closed') {
            _cast.closed(event.sessionId);
            _voice.ended(event.sessionId, hosted: false);
            _camera.ended(event.sessionId, hosted: false);
            _sessions.remove(event.sessionId);
            _maintenance?.notifyActiveSessionCountChanged();
            unawaited(session.disposeStreams());
          }
        } else if ((_stages.isNotEmpty || _incomingSwitches.isNotEmpty) &&
            event.kind != 'collaboration_pointer') {
          final pending = _earlyEvents[event.sessionId] ??= [];
          if (event.kind == 'collaboration_holder_position') {
            pending.removeWhere((prior) => prior.kind == event.kind);
          }
          pending.add(event);
        }
    }
  }

  Future<void> _receiveControlSwitch(rust.NativeEvent native) async {
    final value = jsonDecode(native.text) as Map<String, dynamic>;
    final phase = ControlSwitchPhase.values.byName(value['state'] as String);
    final sessionId = native.sessionId;
    final requestId = value['request_id'] as int;
    final key = (sessionId, requestId);
    if (phase == ControlSwitchPhase.incoming) _incomingSwitches.add(key);
    if (phase == ControlSwitchPhase.completed || phase == ControlSwitchPhase.failed) {
      _incomingSwitches.remove(key);
    }
    final info = native.session;
    final session = info == null ? null : await _registerSession(info, viewOnly: false);
    if (_controlSwitchEvents.isClosed) return;
    if (info != null) {
      unawaited(_rememberSession(info, info.peerId).catchError((Object _) {}));
    }
    final code = value['reason'] as String?;
    final expires = value['expires_at_ms'] as int?;
    _controlSwitchEvents.add(
      ControlSwitchEvent(
        sessionId: sessionId,
        requestId: requestId,
        phase: phase,
        peerId: value['peer_id'] as String?,
        peerName: value['peer_name'] as String?,
        expiresAt: expires == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(expires, isUtc: true),
        reason: code == null ? null : ControlSwitchReason.fromCode(code),
        newSessionId: value['new_session_id'] as String?,
        newSession: session,
      ),
    );
    if (_stages.isEmpty && _incomingSwitches.isEmpty) _earlyEvents.clear();
  }

  @override
  Stream<ServerStatus> get serverStatus => _status.stream;
  @override
  ServerStatus get currentServerStatus => _currentStatus;

  @override
  Future<void> reconnectServer() => nativeCall(rust.reconnectServer);
  @override
  LocalDevice get localDevice => _serviceConnection.controllerOnly
      ? LocalDevice(name: _controllerName ?? _device.name, fingerprint: '', platform: _platform)
      : _device;
  @override
  String get oneTimePassword => _serviceConnection.controllerOnly ? '' : _otp;
  @override
  bool get hasFixedPassword => !_serviceConnection.controllerOnly && _store.hasFixedPassword;
  @override
  Future<String> refreshOneTimePassword() async => _otp = await nativeCall(rust.refreshPassword);

  @override
  Future<QrAction> resolveQr(String payload) => _qr.resolve(payload);

  @override
  Future<void> approveWebLogin(String requestId) => _qr.respond(requestId, true);

  @override
  Future<void> rejectWebLogin(String requestId) => _qr.respond(requestId, false);

  @override
  Future<String> createConnectQr() {
    if (_serviceConnection.controllerOnly) {
      throw const KdError('offline', 'The service control panel is unavailable in this session');
    }
    if (_serviceMode &&
        (_serviceServer.isEmpty ||
            _store.settings.serverAddress.isEmpty ||
            _normalize(_serviceServer) != _normalize(_store.settings.serverAddress) ||
            _serviceServerKey.isEmpty ||
            _store.pins[_normalize(_serviceServer).toString()] != _serviceServerKey)) {
      throw const KdError(
        'unsupported',
        'Use the service server before sharing this host',
      );
    }
    return _qr.create();
  }

  @override
  Future<void> setFixedPassword(String? password) async {
    await _security.checkUnlocked();
    await nativeCall(() => rust.setFixedPassword(password: password));
    final changed = _store.hasFixedPassword != (password != null);
    _store.hasFixedPassword = password != null;
    if (changed) _fixed.add(hasFixedPassword);
  }

  @override
  Stream<IncomingRequest> get incomingRequests => _requests.stream;
  @override
  Stream<List<HostSessionInfo>> get hostSessions => _hosts.stream;
  @override
  List<HostSessionInfo> get currentHostSessions => List.unmodifiable(_activeHosts);
  @override
  Future<void> disconnectHostSession(String sessionId) =>
      nativeCall(() => rust.disconnectHost(sessionId: sessionId));
  @override
  Stream<SystemPermissionStatus> get systemPermissions => _permissions.stream;
  @override
  Future<SystemPermissionStatus> checkSystemPermissions() async {
    final status = await _readSystemPermissions();
    _publishPermissions(status);
    return status;
  }

  Future<SystemPermissionStatus> _readSystemPermissions() async {
    final value = await KdTexture.permissions();
    return SystemPermissionStatus(
      applicable: value['applicable']!,
      screenRecording: value['screenRecording']!,
      accessibility: value['accessibility']!,
    );
  }

  void _publishPermissions(SystemPermissionStatus status) {
    final previous = _lastPermissions;
    if (previous != null &&
        previous.applicable == status.applicable &&
        previous.screenRecording == status.screenRecording &&
        previous.accessibility == status.accessibility) {
      return;
    }
    _lastPermissions = status;
    _permissions.add(status);
  }

  @override
  Future<void> openSystemSettings(SystemPermission permission) =>
      KdTexture.openSettings(permission.name);

  @override
  Future<UnattendedStatus> unattendedStatus() async {
    var available = Platform.isMacOS;
    var enabled = _serviceMode;
    var granted = true;
    bool? drmCapture;
    var readOnly = false;
    if (Platform.isWindows || Platform.isLinux) {
      final state = jsonDecode(await _hostSetting('background_status')) as Map<String, dynamic>;
      available = state['available'] as bool;
      enabled = state['enabled'] as bool;
      granted = state['permissionsGranted'] as bool? ?? (!Platform.isLinux || !enabled);
      drmCapture = state['drmCapture'] as bool?;
      readOnly = state['readOnly'] as bool? ?? false;
    }
    if (Platform.isMacOS) {
      try {
        final maintenance = _maintenance;
        enabled =
            _serviceMode && maintenance != null && (await maintenance.hostServiceStatus()).enabled;
        final permissions = enabled
            ? await maintenance.helperPermissions()
            : await _readSystemPermissions();
        granted = permissions.screenRecording && permissions.accessibility;
      } on Exception {
        enabled = false;
        granted = false;
      }
    }
    return UnattendedStatus(
      hasFixedPassword: hasFixedPassword,
      backgroundAvailable: available,
      backgroundEnabled: enabled,
      permissionsGranted: granted,
      approvalMode: _hostApprovalMode ?? _store.settings.approvalMode,
      drmCapture: drmCapture,
      readOnly: readOnly,
    );
  }

  @override
  Future<void> setDrmCapture(bool enabled) async {
    if (!Platform.isLinux) {
      throw const KdError(
        'unsupported',
        'DRM capture requires the Linux system service',
      );
    }
    await _hostSetting('set_drm_capture', enabled.toString());
  }

  @override
  Future<RemoteSession> connect(ConnectRequest request) => beginConnect(request).result;

  @override
  Future<bool> hasSavedPassword(String peerId) =>
      nativeCall(() => rust.hasSavedPassword(peerId: peerId.trim()));

  @override
  Future<void> forgetPassword(String peerId) =>
      nativeCall(() => rust.forgetPassword(peerId: peerId.trim()));

  /// Cancels the actual SDK future, including its authentication and transport.
  @override
  NativeAttempt<RemoteSession> beginConnect(ConnectRequest request) {
    if (_maintenance?.currentUpdate.phase == UpdatePhase.installing) {
      return NativeAttempt(
        Future.error(const KdError('busy', 'An update is being installed')),
        () async {},
      );
    }
    final operation = 'connect-${++_operation}';
    _stages[operation] = (stage: request.onStage, sas: request.onSas);
    _maintenance?.notifyActiveSessionCountChanged();
    request.onStage?.call(SessionStateKind.connecting);
    final result = () async {
      try {
        final info = await nativeCall(
          () => rust.connect(
            operationId: operation,
            peerId: request.peerId,
            password: request.password,
            rememberPassword: request.rememberPassword,
            path: request.path.name,
            viewOnly: request.viewOnly,
            acceptNewKey: request.acceptNewPeerKey,
            connectCode: request.connectCode,
            cursorFollow: _cursorFollow,
            preferredVideoCodec: request.preferredVideoCodec == VideoCodec.auto
                ? null
                : request.preferredVideoCodec.name,
            deferDisplaySelection: request.deferDisplaySelection,
            tunnelOnly: request.tunnelOnly,
          ),
        );
        final session = await _acceptSession(
          info,
          viewOnly: request.viewOnly,
          recentId: request.peerId,
          deferDisplaySelection: request.deferDisplaySelection,
        );
        request.onStage?.call(SessionStateKind.connected);
        return session;
      } finally {
        _stages.remove(operation);
        _maintenance?.notifyActiveSessionCountChanged();
        if (_stages.isEmpty && _incomingSwitches.isEmpty) _earlyEvents.clear();
      }
    }();
    return NativeAttempt(
      result,
      () => nativeCall(() => rust.cancelConnect(operationId: operation)),
    );
  }

  @override
  NativeAttempt<RemoteSession> beginConnectLan(LanDevice device, ConnectRequest request) =>
      _beginConnectAssistance(nativeLanConnectPayload(device, request), request);

  @override
  NativeAttempt<RemoteSession> beginConnectGuest(String url, ConnectRequest request) =>
      _beginConnectAssistance(nativeGuestConnectPayload(url, request), request);

  Future<RemoteSession> _connectAssistance(Map<String, Object?> payload) =>
      _beginConnectAssistance(payload).result;

  NativeAttempt<RemoteSession> _beginConnectAssistance(
    Map<String, Object?> payload, [
    ConnectRequest? request,
  ]) {
    if (_maintenance?.currentUpdate.phase == UpdatePhase.installing) {
      return NativeAttempt(
        Future.error(const KdError('busy', 'An update is being installed')),
        () async {},
      );
    }
    final operation = 'connect-${++_operation}';
    _stages[operation] = (stage: request?.onStage, sas: request?.onSas);
    _maintenance?.notifyActiveSessionCountChanged();
    request?.onStage?.call(SessionStateKind.connecting);
    final result = () async {
      try {
        final info = await nativeCall(
          () => rust.connectAssistance(
            operationId: operation,
            payload: jsonEncode({...payload, if (_cursorFollow) 'cursor_follow': true}),
          ),
        );
        final session = await _acceptSession(
          info,
          viewOnly: payload['view_only'] == true,
          recentId: info.peerId,
        );
        request?.onStage?.call(SessionStateKind.connected);
        return session;
      } finally {
        _stages.remove(operation);
        _maintenance?.notifyActiveSessionCountChanged();
        if (_stages.isEmpty && _incomingSwitches.isEmpty) _earlyEvents.clear();
      }
    }();
    return NativeAttempt(
      result,
      () => nativeCall(() => rust.cancelConnect(operationId: operation)),
    );
  }

  Future<NativeRemoteSession> _acceptSession(
    rust.SessionInfo info, {
    required bool viewOnly,
    required String recentId,
    bool deferDisplaySelection = false,
  }) async {
    final session = await _registerSession(
      info,
      viewOnly: viewOnly,
      deferDisplaySelection: deferDisplaySelection,
    );
    await session.refreshWindowsSessions();
    await _rememberSession(info, recentId);
    return session;
  }

  Future<NativeRemoteSession> _registerSession(
    rust.SessionInfo info, {
    required bool viewOnly,
    bool deferDisplaySelection = false,
  }) async {
    final session = NativeRemoteSession(
      info,
      viewOnly: viewOnly,
      deferDisplaySelection: deferDisplaySelection,
      keyboardMode: _store.settings.keyboardMode,
    );
    _sessions[session.sessionId] = session;
    _maintenance?.notifyActiveSessionCountChanged();
    for (final event in _earlyEvents.remove(session.sessionId) ?? <rust.NativeEvent>[]) {
      session.handleEvent(event);
    }
    if (session.currentState.isClosed) {
      _sessions.remove(session.sessionId);
      _maintenance?.notifyActiveSessionCountChanged();
      unawaited(session.disposeStreams());
    } else {
      if (!_store.settings.macShortcutMapping && session.macShortcutMapping) {
        try {
          await session.setMacShortcutMapping(false);
        } on KdError {
          // Keep the core's reported value if the preference could not be applied.
        }
      }
      unawaited(session.refreshElevation());
    }
    return session;
  }

  Future<void> _rememberSession(rust.SessionInfo info, String recentId) async {
    final key = recentKey(recentId);
    final previous = _store.recent.where((entry) => recentKey(entry.peerId) == key).firstOrNull;
    _store.recent.removeWhere((entry) => recentKey(entry.peerId) == key);
    _store.recent.add(
      RecentConnection(
        peerId: recentId,
        name: info.peerName,
        platform:
            DevicePlatform.fromName(info.peerPlatform) ??
            previous?.platform ??
            DevicePlatform.unknown,
        lastConnectedAt: DateTime.now(),
        alias: _store.aliases[key] ?? '',
        pinned: previous?.pinned ?? false,
      ),
    );
    _store.recent.sort(compareRecents);
    var unpinned = 0;
    _store.recent.removeWhere((entry) => !entry.pinned && ++unpinned > 50);
    await _saveRecents();
  }

  @override
  Future<void> setHostPermissions(
    String sessionId,
    Set<SessionPermission> permissions,
  ) => _assistance.setHostPermissions(sessionId, permissions);

  @override
  Future<void> removeHostVirtualDisplay(String sessionId, int displayId) async {
    await nativeCall(
      () => rust.clientAssistance(
        payload: jsonEncode({
          'kind': 'host_virtual_display_remove',
          'session_id': sessionId,
          'id': '$displayId',
        }),
      ),
    );
  }

  @override
  Future<void> endHostMatchWindow(String sessionId) async {
    await nativeCall(
      () => rust.clientAssistance(
        payload: jsonEncode({'kind': 'host_match_window_end', 'session_id': sessionId}),
      ),
    );
  }

  @override
  Future<void> endHostAppView(String sessionId) async {
    await nativeCall(
      () => rust.clientAssistance(
        payload: jsonEncode({'kind': 'host_app_view_end', 'session_id': sessionId}),
      ),
    );
  }

  @override
  Future<void> setLanDiscovery(bool enabled) => _assistance.setLanDiscovery(enabled);
  @override
  Future<List<LanDevice>> discoverLan() => _assistance.discoverLan();
  @override
  bool get lanDiscoveryEnabled => _store.lanDiscovery;
  @override
  Stream<bool> get lanDiscoveryChanges => _assistance.lanDiscoveryChanges;
  @override
  Stream<String> get agentConfirmationsClosed => _assistance.agentConfirmationsClosed;
  @override
  Future<RemoteSession> connectLan(
    LanDevice device, {
    String? password,
    bool viewOnly = false,
    bool acceptNewPeerKey = false,
  }) => _assistance.connectLan(
    device,
    password: password,
    viewOnly: viewOnly,
    acceptNewPeerKey: acceptNewPeerKey,
  );
  @override
  Future<void> wake(String deviceId) => _assistance.wake(deviceId);
  @override
  Future<GuestShare> createGuestShare({
    required Set<SessionPermission> permissions,
    Duration ttl = const Duration(minutes: 5),
  }) => _assistance.createGuestShare(permissions: permissions, ttl: ttl);
  @override
  Future<RemoteSession> connectGuest(
    String url, {
    String? password,
    bool acceptNewPeerKey = false,
  }) => _assistance.connectGuest(
    url,
    password: password,
    acceptNewPeerKey: acceptNewPeerKey,
  );
  @override
  bool get agentEnabled => _assistance.agentEnabled;
  @override
  Stream<bool> get agentEnabledChanges => _assistance.agentEnabledChanges;
  @override
  Future<void> setAgentEnabled(bool enabled) async {
    await _security.checkUnlocked();
    await _assistance.setAgentEnabled(enabled);
  }

  @override
  Stream<AgentConfirmation> get agentConfirmations => _assistance.agentConfirmations;
  @override
  Future<void> answerAgentConfirmation(String id, {required bool allow}) =>
      _assistance.answerAgentConfirmation(id, allow: allow);
  @override
  bool get agentPaused => _assistance.agentPaused;
  @override
  Stream<bool> get agentPausedChanges => _assistance.agentPausedChanges;
  @override
  List<AgentActivity> get currentAgentActivity => _assistance.currentAgentActivity;
  @override
  Stream<List<AgentActivity>> get agentActivity => _assistance.agentActivity;

  @override
  AccountUser? get currentUser => _account.currentUser;
  @override
  bool get restoring => _account.restoring;
  @override
  Stream<AccountUser?> get userChanges => _account.userChanges;
  @override
  Future<AccountUser> signIn({
    required String username,
    required String password,
    String? totp,
    String? captchaId,
    String? captchaAnswer,
    bool claimThisDevice = true,
  }) => _account.signIn(
    username: username,
    password: password,
    totp: totp,
    captchaId: captchaId,
    captchaAnswer: captchaAnswer,
    claimThisDevice: claimThisDevice,
  );
  @override
  Future<AccountQrChallenge> startQrSignIn() => _account.startQrSignIn();
  @override
  Future<AccountUser?> pollQrSignIn(String id, {bool claimThisDevice = true}) =>
      _account.pollQrSignIn(id, claimThisDevice: claimThisDevice);
  @override
  Future<AccountCaptcha> loginCaptcha() => _account.loginCaptcha();
  @override
  Future<List<AccountLoginRecord>> recentLogins({int? limit}) =>
      _account.recentLogins(limit: limit);
  @override
  Future<AccountTotpSetup> totpSetup() => _account.totpSetup();
  @override
  Future<AccountUser> totpEnable(String code) => _account.totpEnable(code);
  @override
  Future<AccountUser> totpDisable(String code) => _account.totpDisable(code);
  @override
  Future<void> signOut() => _account.signOut();
  @override
  DeviceClaimResult? get lastDeviceClaimResult => _account.lastDeviceClaimResult;
  @override
  Stream<DeviceClaimResult> get deviceClaimResults => _account.deviceClaimResults;
  @override
  Future<DeviceClaimResult> claimThisDevice() => _account.claimThisDevice();
  @override
  Future<void> releaseDevice(String deviceId) => _account.releaseDevice(deviceId);
  @override
  Future<List<AccountDevice>> devices() => _account.devices();
  @override
  Future<List<AddressBook>> addressBooks() => _account.addressBooks();
  @override
  Future<AddressBook> createAddressBook(String name) => _account.createAddressBook(name);
  @override
  Future<void> deleteAddressBook(String bookId) => _account.deleteAddressBook(bookId);
  @override
  Future<List<AddressBookEntry>> entries(String bookId) => _account.entries(bookId);
  @override
  Future<AddressBookEntry> addEntry(
    String bookId, {
    required String deviceId,
    String? alias,
    List<String> tags = const [],
    String? note,
  }) => _account.addEntry(
    bookId,
    deviceId: deviceId,
    alias: alias,
    tags: tags,
    note: note,
  );
  @override
  Future<AddressBookEntry> updateEntry(
    String bookId,
    String entryId, {
    String? alias,
    List<String>? tags,
    String? note,
  }) => _account.updateEntry(
    bookId,
    entryId,
    alias: alias,
    tags: tags,
    note: note,
  );
  @override
  Future<void> removeEntry(String bookId, String entryId) => _account.removeEntry(bookId, entryId);

  static Uri _normalize(String address) {
    final uri = Uri.parse(
      address.contains('://') ? address : 'https://$address',
    );
    if (!{'https', 'http'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.port == 0) {
      throw const KdError('network', 'Invalid server address');
    }
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
    );
  }

  @override
  bool get usesDefaultServer {
    final embedded = rust.defaultServer();
    final current = _store.settings.serverAddress;
    // The saved address was parsed when the client started or the setting was saved.
    return embedded.isNotEmpty && current.isNotEmpty && _normalize(current) == _normalize(embedded);
  }

  @override
  Future<ServerProbe> probeServer(String address) => beginProbe(address).result;

  /// Cancels discovery without persisting a pin.
  @override
  NativeAttempt<ServerProbe> beginProbe(String address) {
    final probe = rust.createDiscoveryProbe();
    final proxy = proxyUrl(_store.settings.proxy);
    final result = () async {
      final discovery = await nativeCall(
        () => probe.fetch(address: address, proxy: proxy),
      );
      final uri = _normalize(discovery.address);
      final encoded = discovery.serverKey;
      final fingerprint = rust.serverFingerprint(key: base64Decode(encoded));
      final normalized = uri.toString();
      final trusted = _store.pins[normalized];
      if (trusted != null && trusted != encoded) {
        throw const KdError(
          KdErrorCode.serverKeyMismatch,
          'The server identity differs from the saved pin',
        );
      }
      _probed[normalized] = encoded;
      return ServerProbe(
        address: normalized,
        fingerprint: fingerprint,
        isHttp: uri.scheme == 'http',
        isFirstUse: trusted == null,
        isSelfSigned: discovery.selfSignedTls,
      );
    }();
    return NativeAttempt(result, () async => probe.cancel());
  }

  @override
  Future<void> trustServer(String address, String fingerprint) async {
    await _security.checkUnlocked();
    final normalized = _normalize(address).toString();
    final encoded = _probed[normalized];
    if (encoded == null || rust.serverFingerprint(key: base64Decode(encoded)) != fingerprint) {
      throw const KdError(
        'server_key_mismatch',
        'The confirmed fingerprint does not match the probe',
      );
    }
    if (_store.pins[normalized] != null && _store.pins[normalized] != encoded) {
      throw const KdError('server_key_mismatch', 'The server identity changed');
    }
    _store.pins[normalized] = encoded;
    await _store.save();
  }

  @override
  Stream<List<RecentConnection>> get recentConnections => _recent.stream;
  @override
  List<RecentConnection> get currentRecentConnections => List.unmodifiable(_store.recent);
  @override
  Future<void> removeRecentConnection(String peerId) async {
    _store.recent.removeWhere((entry) => recentKey(entry.peerId) == recentKey(peerId));
    await _saveRecents();
  }

  Future<void> _saveRecents() async {
    await _store.save();
    _recent.add(currentRecentConnections);
  }

  @override
  Future<void> setRecentAlias(String peerId, String alias) async {
    final key = recentKey(peerId);
    if (key.isEmpty) throw const KdError(KdErrorCode.invalidArgument, 'Missing peer ID');
    final label = alias.trim();
    if (label.isEmpty) {
      _store.aliases.remove(key);
    } else {
      _store.aliases[key] = label;
    }
    final index = _store.recent.indexWhere((entry) => recentKey(entry.peerId) == key);
    if (index >= 0) _store.recent[index] = _store.recent[index].copyWith(alias: label);
    await _saveRecents();
  }

  @override
  Future<void> setRecentPinned(String peerId, bool pinned) async {
    final index = _store.recent.indexWhere((entry) => recentKey(entry.peerId) == recentKey(peerId));
    if (index < 0) throw const KdError(KdErrorCode.notFound, 'Recent connection not found');
    _store.recent[index] = _store.recent[index].copyWith(pinned: pinned);
    _store.recent.sort(compareRecents);
    await _saveRecents();
  }

  @override
  Future<List<ConnectCandidate>> resolveConnectTarget(String text) =>
      resolveTargets(text, _store.aliases, _store.recent, _account);

  @override
  Future<AppSettings> loadSettings({bool localOnly = false}) async {
    if (_store.settings.serverAddress.isEmpty) {
      _store.settings = _store.settings.copyWith(
        serverAddress: rust.defaultServer(),
      );
    }
    if (!localOnly && Platform.isMacOS && _maintenance != null) {
      final previous = _store.settings;
      try {
        final state = await _maintenance!.hostServiceStatus();
        if (identical(previous, _store.settings)) {
          _store.settings = previous.copyWith(
            launchAtLogin: state.enabled && state.registration != 'notRegistered',
          );
        }
      } catch (_) {
        /* Keep saved preferences while the helper is unavailable. */
      }
    }
    return _store.settings.copyWith(approvalMode: _hostApprovalMode);
  }

  @override
  Future<void> saveSettings(AppSettings settings) {
    final pending = _settingsWrites.then((_) => _saveSettings(settings));
    _settingsWrites = pending.catchError((Object _) {});
    return pending;
  }

  Future<void> _saveSettings(AppSettings settings) async {
    final old = _store.settings.copyWith(approvalMode: _hostApprovalMode);
    final approvalChanged = old.approvalMode != settings.approvalMode;
    if (approvalChanged && hostSecurity.managed.contains('approvalMode')) {
      throw const KdError(KdErrorCode.managed, 'approvalMode');
    }
    if (protectedSettingsChanged(old, settings)) {
      await _security.checkUnlocked();
    }
    final proxy = proxyUrl(settings.proxy);
    final proxyChanged = old.proxy != settings.proxy;
    if (Platform.isMacOS && old.launchAtLogin && old.serverAddress != settings.serverAddress) {
      throw const KdError(
        'busy',
        'Disable the host service before changing its server',
      );
    }
    if (approvalChanged) {
      await _hostSetting('set_approval_mode', settings.approvalMode.name);
      _hostApprovalMode = settings.approvalMode;
    }
    if (Platform.isMacOS && _maintenance != null && old.launchAtLogin != settings.launchAtLogin) {
      final result = await _maintenance!.setHostServiceEnabled(
        settings.launchAtLogin,
        proxyOverride: () => proxy,
      );
      if (!result.applied) {
        if (result.error case final KdError error when error.code == KdErrorCode.settingsLocked) {
          throw error;
        }
        throw HostServiceChangeException(result);
      }
    }
    KdError? registrationError;
    if (proxyChanged ||
        (proxy != null && _currentStatus.kind == ServerStatusKind.error) ||
        old.serverAddress != settings.serverAddress ||
        old.otpLength != settings.otpLength ||
        old.defaultPermissions.difference(settings.defaultPermissions).isNotEmpty ||
        settings.defaultPermissions.difference(old.defaultPermissions).isNotEmpty) {
      await _accountRestore;
      registrationError = await _configure(settings);
    }
    _store.settings = settings;
    await _store.save();
    if (Platform.isMacOS &&
        proxyChanged &&
        old.launchAtLogin &&
        settings.launchAtLogin &&
        _maintenance != null) {
      try {
        await _maintenance!.setHostServiceProxy(proxy);
      } on KdError catch (error) {
        registrationError ??= error;
      }
    }
    if (proxyChanged || old.serverAddress != settings.serverAddress) {
      try {
        await _account.configure(refresh: proxyChanged);
      } on KdError {
        if (registrationError == null) rethrow;
      }
    }
    if (registrationError != null) throw registrationError;
  }

  /// Graceful process lifecycle hook for native integration tests and embedders.
  Future<void> dispose() async {
    await _androidHostApprovals?.dispose();
    _androidHostApprovals = null;
    if (Platform.isAndroid) await KdTexture.stopProjection();
    _permissionTimer?.cancel();
    while (_permissionPoll) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await _maintenance?.dispose();
    await nativeCall(rust.stop);
    for (final session in List.of(_sessions.values)) {
      await session.disposeStreams();
    }
    await _events?.cancel();
    await _secondScreen.dispose();
    await _cast.dispose();
    _closeIncomingApprovals();
    await _kvm.dispose();
    await _voice.dispose();
    await _camera.dispose();
    await _security.dispose();
    await _assistance.dispose();
    await _accountRestore;
    await _account.dispose();
    for (final chat in _hostChats.values) {
      await chat.dispose();
    }
    _hostChats.clear();
    await Future.wait([
      _status.close(),
      _groupChat.dispose(),
      _requests.close(),
      _hosts.close(),
      _permissions.close(),
      _recent.close(),
      _fixed.close(),
      _backendChanges.close(),
      _serviceConnectionChanges.close(),
      _hostServiceStatusChanges.close(),
      _hostActivity.close(),
      _hostEnds.close(),
      _hostCollaboration.dispose(),
      _hostRejections.close(),
      _controlSwitchEvents.close(),
    ]);
  }

  void _closeIncomingApprovals() {
    for (final request in _incomingApprovals.values) {
      request.finish();
    }
    _incomingApprovals.clear();
  }
}

String _hostEndReason(String reason) => switch (reason) {
  'Closed(Normal)' || HostSessionEndReason.normal => HostSessionEndReason.normal,
  'Closed(ProtocolError)' ||
  HostSessionEndReason.protocolError => HostSessionEndReason.protocolError,
  'Closed(AuthFailed)' || HostSessionEndReason.authFailed => HostSessionEndReason.authFailed,
  'Closed(PermissionDenied)' ||
  HostSessionEndReason.permissionDenied => HostSessionEndReason.permissionDenied,
  'Closed(IdleTimeout)' || HostSessionEndReason.idleTimeout => HostSessionEndReason.idleTimeout,
  'Closed(InternalError)' ||
  HostSessionEndReason.internalError => HostSessionEndReason.internalError,
  'Closed(DisconnectedByHost)' ||
  HostSessionEndReason.disconnectedByHost => HostSessionEndReason.disconnectedByHost,
  HostSessionEndReason.disconnectedByParticipant => HostSessionEndReason.disconnectedByParticipant,
  'Closed(HostShutdown)' || HostSessionEndReason.hostShutdown => HostSessionEndReason.hostShutdown,
  'Closed(EndedByPolicy)' ||
  HostSessionEndReason.endedByPolicy => HostSessionEndReason.endedByPolicy,
  HostSessionEndReason.network => HostSessionEndReason.network,
  _ when reason.startsWith('Disconnected(') => HostSessionEndReason.network,
  _ => HostSessionEndReason.unknown,
};

class _WindowsKubeDeskClient extends NativeKubeDeskClient
    implements WindowsInstallAccess, WindowsElevationAccess {
  _WindowsKubeDeskClient(
    super._cursorFollow, {
    super.serverAddress,
    super.serverKey,
  }) : super._();

  late final _installation = NativeWindowsInstall(
    beginHostHandoff: () async =>
        jsonDecode(
              await _hostSetting('windows_install_begin', proxyUrl(_store.settings.proxy) ?? ''),
            )
            as String?,
    finishHostHandoff: () async {
      await _hostSetting('windows_install_finish');
    },
    prepareToExit: () async {
      try {
        await nativeCall(rust.stop);
      } finally {
        exit(0);
      }
    },
    requireIdle: () {
      if (_sessions.isNotEmpty || _activeHosts.isNotEmpty || _stages.isNotEmpty) {
        throw const KdError('busy', 'End active sessions before changing setup');
      }
    },
  );

  @override
  Future<void> start({required String dataDir}) async {
    await super.start(dataDir: dataDir);
    await _installation.initialize(await _hostSetting('windows_install_brand'));
    await _secondScreen.driver.refresh();
  }

  @override
  bool get installAvailable => _installation.installAvailable;

  @override
  WindowsInstallState get installState => _installation.installState;

  @override
  Stream<WindowsInstallState> get installStateChanges => _installation.installStateChanges;

  @override
  Stream<InstallProgress> get installProgress => _installation.installProgress;

  @override
  Future<void> install({
    required bool desktopShortcut,
    required bool service,
  }) => _installation.install(desktopShortcut: desktopShortcut, service: service);

  @override
  Future<bool> cancelInstall() => _installation.cancelInstall();

  @override
  Future<void> uninstall() => _installation.uninstall();

  @override
  Future<void> relaunchInstalled() => _installation.relaunchInstalled();

  final _elevation = NativeElevation();

  @override
  ElevationState get hostElevationState => _elevation.state;

  @override
  Stream<ElevationState> get hostElevationChanges => _elevation.changes.stream;

  @override
  Future<void> answerElevation(String requestId, {required bool allow}) async {
    await nativeCall(
      () => rust.clientAssistance(
        payload: jsonEncode({
          'kind': 'host_elevation_answer',
          'id': requestId,
          'allow': allow,
        }),
      ),
    );
  }

  @override
  Future<void> endElevation() async {
    await _hostSetting('host_elevation_end');
  }

  @override
  Future<void> dispose() async {
    await _installation.dispose();
    await super.dispose();
    await _elevation.changes.close();
  }
}

class _NativeIncoming implements IncomingRequest, IncomingCollaborationAccess {
  _NativeIncoming(this.info);
  final rust.IncomingInfo info;
  final _closed = Completer<void>();
  @override
  Future<void> get closed => _closed.future;
  void finish() => _closed.complete();

  @override
  String get controllerName => info.controllerName;
  @override
  List<OnlineCollaborationParticipant> get onlineParticipants => List.unmodifiable(
    info.onlineParticipants.map(
      (row) => OnlineCollaborationParticipant(row.displayName, collaborationPlatform(row.platform)),
    ),
  );
  @override
  String get controllerId => info.controllerId;
  @override
  String get fingerprint => info.fingerprint;
  @override
  String get sas => info.sas;
  @override
  bool get firstContact => info.firstContact;
  @override
  Set<Permission> get requestedPermissions =>
      info.permissions.map(Permission.values.byName).toSet();
  @override
  DateTime get expiresAt => DateTime.fromMillisecondsSinceEpoch(info.expiresAtMs);
  @override
  Future<void> approve(Set<Permission> granted) async {
    if (_closed.isCompleted) throw const KdError(KdErrorCode.timeout);
    await nativeCall(
      () => rust.approve(
        requestId: info.requestId,
        allow: true,
        permissions: granted.map((p) => p.name).toList(),
      ),
    );
  }

  @override
  Future<void> reject() async {
    if (_closed.isCompleted) return;
    await nativeCall(
      () => rust.approve(requestId: info.requestId, allow: false, permissions: []),
    );
  }
}
