import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../kd_bridge.dart';
import '../update_check_schedule.dart';
import 'native_store.dart';
import 'native_updater.dart';

/// Owns the signed update workflow and the host handoff to the login item.
class NativeDesktopMaintenance
    implements DesktopMaintenance, AutomaticUpdateSettings, InstallerOffers {
  NativeDesktopMaintenance({
    required this.dataDir,
    required this._store,
    required this.activeSessions,
    required this.server,
    required this.proxy,
    required this.hostDevice,
    required this.hasFixedPassword,
    required this.setFixedPassword,
    required this.beginHostHandoff,
    required this.finishHostHandoff,
    required this.prepareToExit,
    this.hostSetting,
  });
  final String dataDir;
  final NativeStore _store;
  final int Function() activeSessions;
  final ({String address, String pin}) Function() server;
  final String? Function() proxy;
  final LocalDevice Function() hostDevice;
  final bool Function() hasFixedPassword;
  final Future<void> Function(String password) setFixedPassword;
  final Future<void> Function() beginHostHandoff;
  final Future<void> Function() finishHostHandoff;
  final Future<void> Function() prepareToExit;
  final Future<String> Function(String kind)? hostSetting;
  static const _channel = MethodChannel('kubedesk/maintenance');
  static const _installerOfferChannel = MethodChannel('kubedesk/installer-offers');
  static const _sessionsBusy = KdError('busy', 'End active sessions before updating');
  final _supportsInstallerOffers = defaultTargetPlatform == TargetPlatform.windows;
  final _updates = StreamController<UpdateStatus>.broadcast();
  final _autoCheckChanges = StreamController<bool>.broadcast();
  final _installerOfferChanges = StreamController<InstallerOffer?>.broadcast();
  final _pendingInstallerOfferFailures = <KdError>[];
  late final _installerOfferFailures = StreamController<KdError>.broadcast(
    onListen: _publishPendingInstallerOfferFailures,
  );
  late final _autoChecks = UpdateCheckSchedule(checkForUpdates);
  Future<void> _offerOperations = Future.value();
  NativeUpdater? _updater;
  Future<void>? _updaterSetup;
  Future<void>? _helperSetup;
  Future<void>? _helperStart;
  bool _disposed = false;
  bool _updatesEnabled = false;
  bool _checking = false;
  bool _installing = false;
  bool _checkAfterOperation = false;
  Map<String, dynamic> _brand = {};
  String _version = '';
  String _verifiedDownloadUrl = '';
  UpdateStatus _current = const UpdateStatus(phase: UpdatePhase.disabled);
  InstallerOffer? _currentInstallerOffer;
  InstallOutcome? _installOutcome;

  Future<void> start() {
    if (Platform.isMacOS) {
      unawaited(
        _helperSetup = _restoreConfiguredHelper().whenComplete(() {
          _helperSetup = null;
        }),
      );
    }
    return _updaterSetup = _startUpdater();
  }

  Future<void> _startUpdater() async {
    try {
      final updater = NativeUpdater();
      _updater = updater;
      final config = await updater.initialize();
      _brand = config['brand'] as Map<String, dynamic>;
      _version = config['version'] as String;
      _updatesEnabled = config['enabled'] == true;
      _publish(
        UpdateStatus(phase: _updatesEnabled ? UpdatePhase.idle : UpdatePhase.disabled),
      );
      if (_supportsInstallerOffers) await _startInstallerOffers(updater);
      _refreshAutoChecks();
    } catch (error) {
      _publish(UpdateStatus(phase: UpdatePhase.failed, error: '$error'));
    }
  }

  Future<void> _startInstallerOffers(NativeUpdater updater) async {
    try {
      final response = await updater.request(NativeUpdater.takeInstallOutcomeOperation);
      if (response['outcome'] case final Map<String, dynamic> outcome) {
        _installOutcome = InstallOutcome(
          succeeded: outcome['succeeded'] as bool,
          version: outcome['version'] as String,
          cancelled: outcome['cancelled'] as bool,
          error: outcome['error'] as String,
        );
      }
    } on KdError catch (error) {
      debugPrint('Unable to read the previous install outcome. $error');
    }
    if (_disposed) return;
    _installerOfferChannel.setMethodCallHandler((call) async {
      if (call.method == 'pending') await _runOfferOperation(_takePendingInstallerOffers);
    });
    await _runOfferOperation(_takePendingInstallerOffers);
  }

  Future<void> _takePendingInstallerOffers() async {
    final List<String>? paths;
    try {
      paths = await _installerOfferChannel.invokeListMethod<String>('takePending');
    } on MissingPluginException {
      return;
    }
    for (final path in paths ?? const <String>[]) {
      if (_disposed) return;
      try {
        final offer = await _updater!.request(
          NativeUpdater.receiveInstallerOfferOperation,
          installerPath: path,
        );
        _publishInstallerOffer(
          InstallerOffer(
            kind: InstallerOfferKind.values.byName(offer['kind'] as String),
            version: offer['version'] as String,
            installedVersion: offer['installed_version'] as String,
            fileName: offer['file_name'] as String,
          ),
        );
      } on KdError catch (error) {
        if (_disposed) return;
        if (_installerOfferFailures.hasListener) {
          _installerOfferFailures.add(error);
        } else {
          _pendingInstallerOfferFailures.add(error);
        }
      }
    }
  }

  void _publishPendingInstallerOfferFailures() {
    for (final error in _pendingInstallerOfferFailures) {
      _installerOfferFailures.add(error);
    }
    _pendingInstallerOfferFailures.clear();
  }

  Future<void> _runOfferOperation(Future<void> Function() operation) {
    final next = _offerOperations.then((_) async {
      if (!_disposed) await operation();
    });
    _offerOperations = next.catchError((Object _) {});
    return next;
  }

  void _publishInstallerOffer(InstallerOffer? offer) {
    _currentInstallerOffer = offer;
    if (!_disposed) _installerOfferChanges.add(offer);
  }

  @override
  InstallerOffer? get currentInstallerOffer => _currentInstallerOffer;

  @override
  Stream<InstallerOffer?> get installerOfferChanges => _installerOfferChanges.stream;

  @override
  Stream<KdError> get installerOfferFailures => _installerOfferFailures.stream;

  @override
  Future<void> installOffer() async {
    if (!_supportsInstallerOffers) throw const KdError('unsupported');
    final offer = _currentInstallerOffer;
    if (offer == null) return;
    await _runOfferOperation(() async {
      if (!identical(offer, _currentInstallerOffer)) return;
      await _handoffInstall(NativeUpdater.installInstallerOfferOperation);
    });
  }

  @override
  Future<void> dismissOffer() async {
    if (!_supportsInstallerOffers) throw const KdError('unsupported');
    final offer = _currentInstallerOffer;
    if (offer == null) return;
    await _runOfferOperation(() async {
      if (!identical(offer, _currentInstallerOffer)) return;
      await _updater!.request(NativeUpdater.dismissInstallerOfferOperation);
      _publishInstallerOffer(null);
    });
  }

  @override
  InstallOutcome? takeInstallOutcome() {
    final outcome = _installOutcome;
    _installOutcome = null;
    return outcome;
  }

  Future<void> _restoreConfiguredHelper() async {
    final config = File('$dataDir/agent/agent.json');
    try {
      if (await config.exists()) {
        if (jsonDecode(await config.readAsString()) case {'enabled': true}) {
          await _startConfiguredHelper();
          if (!_disposed) await finishHostHandoff();
        }
      }
    } on Exception {
      // A running login item can reconnect through the service panel later.
    }
  }

  @override
  String get productName => _brand['product_name'] as String? ?? '';
  @override
  String get applicationId => _brand['application_id'] as String? ?? '';
  @override
  String get version => _version;
  @override
  bool get hostServiceSupported => Platform.isMacOS;
  @override
  UpdateStatus get currentUpdate => _current;
  @override
  Stream<UpdateStatus> get updates => _updates.stream;

  @override
  bool get autoCheckForUpdates => _store.autoCheckForUpdates;

  @override
  Stream<bool> get autoCheckForUpdatesChanges => _autoCheckChanges.stream;

  @override
  Future<void> setAutoCheckForUpdates(bool enabled) async {
    if (_disposed) throw StateError('Desktop maintenance is disposed');
    if (enabled != autoCheckForUpdates) {
      _store.autoCheckForUpdates = enabled;
      _refreshAutoChecks();
      _autoCheckChanges.add(enabled);
    }
    // A repeated value can retry a failed write without changing the schedule.
    await _store.save();
  }

  void _refreshAutoChecks() {
    if (_disposed || !_updatesEnabled || !autoCheckForUpdates) {
      _autoChecks.stop();
      _checkAfterOperation = false;
      return;
    }
    // A check in progress already covers this request. Let downloads and installs finish first.
    _checkAfterOperation = _installing || _current.busy && _current.phase != UpdatePhase.checking;
    _autoChecks.start();
  }

  void _publish(UpdateStatus value) {
    _current = value;
    if (_disposed) return;
    _updates.add(value);
    _runDeferredCheck();
  }

  void _runDeferredCheck() {
    if (_checkAfterOperation && !_current.busy && !_installing) {
      _checkAfterOperation = false;
      unawaited(checkForUpdates());
    }
  }

  @override
  Future<void> checkForUpdates() async {
    if (_disposed || !_updatesEnabled || _checking || _current.busy || _installing) {
      return;
    }
    _checking = true;
    _publish(const UpdateStatus(phase: UpdatePhase.checking));
    try {
      final response = await _updater!.request(1, proxy: proxy());
      final available = response['available'] as Map<String, dynamic>?;
      final channel = available?['channel'] as Map<String, dynamic>?;
      final manual = this is ManualUpdateDownload;
      if (manual) {
        final platforms = channel?['platforms'] as Map<String, dynamic>?;
        final artifact = platforms?[available?['platform']] as Map<String, dynamic>?;
        _verifiedDownloadUrl = artifact?['url'] as String? ?? '';
      }
      _publish(
        channel == null
            ? const UpdateStatus(phase: UpdatePhase.idle)
            : UpdateStatus(
                phase: !manual && response['downloaded'] == true
                    ? UpdatePhase.ready
                    : UpdatePhase.available,
                version: channel['version'] as String,
                notes: channel['notes'] as String,
              ),
      );
    } catch (error) {
      _publish(UpdateStatus(phase: UpdatePhase.failed, error: '$error'));
    } finally {
      _checking = false;
    }
  }

  @override
  Future<void> downloadUpdate() async {
    if (_disposed || _installing || _current.phase != UpdatePhase.available) return;
    final previous = _current;
    _publish(
      UpdateStatus(
        phase: UpdatePhase.downloading,
        version: previous.version,
        notes: previous.notes,
      ),
    );
    try {
      await _updater!.request(2, proxy: proxy());
      _publish(
        UpdateStatus(phase: UpdatePhase.ready, version: previous.version, notes: previous.notes),
      );
    } catch (error) {
      _publish(UpdateStatus(phase: UpdatePhase.failed, error: '$error'));
    }
  }

  @override
  Future<void> installUpdate() async {
    if (_disposed || _current.phase != UpdatePhase.ready) return;
    await _handoffInstall(NativeUpdater.installUpdateOperation, update: _current);
  }

  Future<void> _handoffInstall(int operation, {UpdateStatus? update}) async {
    if (_installing || activeSessions() != 0) throw _sessionsBusy;
    _installing = true;
    if (update != null) {
      _publish(
        UpdateStatus(phase: UpdatePhase.installing, version: update.version, notes: update.notes),
      );
    }
    final macUpdate = update != null && Platform.isMacOS;
    var locked = false;
    try {
      locked = await _updater!.lockSessions(true);
      if (!locked) throw _sessionsBusy;
      if (macUpdate) {
        await _rpc('prepareUpdate');
        await _rpc('shutdownForUpdate');
        _helperStart = null;
      }
      final sessions = activeSessions();
      if (sessions != 0) throw _sessionsBusy;
      await _updater!.request(operation, activeSessions: sessions);
      if (update == null) _publishInstallerOffer(null);
      await prepareToExit();
      exit(0);
    } catch (error) {
      if (locked) await _updater!.lockSessions(false);
      if (update != null) _publish(UpdateStatus(phase: UpdatePhase.failed, error: '$error'));
      if (macUpdate) {
        try {
          await _ensureHelper();
        } catch (_) {
          /* Surface the original installation error. */
        }
      }
      rethrow;
    } finally {
      _installing = false;
      _runDeferredCheck();
    }
  }

  Future<void> _ensureHelper({bool forUpdate = false}) {
    // A stale UI poll must not relaunch a helper already stopped for replacement.
    if (_current.phase == UpdatePhase.installing && !forUpdate) {
      return Future.error(const KdError('busy', 'An update is being installed'));
    }
    return _helperStart ??= () async {
      try {
        await _channel.invokeMethod<void>('startHelper', {'dataDir': '$dataDir/agent'});
        for (var attempt = 0; attempt < 40; attempt++) {
          if (await File('$dataDir/agent/control.sock').exists()) return;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        throw const KdError('agent', 'The host helper did not start');
      } catch (_) {
        _helperStart = null;
        rethrow;
      }
    }();
  }

  Future<Map<String, dynamic>> _rpc(String method, [Map<String, dynamic> params = const {}]) async {
    final forUpdate = method == 'prepareUpdate' || method == 'shutdownForUpdate';
    if (_current.phase == UpdatePhase.installing && !forUpdate) {
      throw const KdError('busy', 'An update is being installed');
    }
    Future<Socket> connect() => Socket.connect(
      InternetAddress('$dataDir/agent/control.sock', type: InternetAddressType.unix),
      0,
      timeout: const Duration(seconds: 3),
    );
    late final Socket socket;
    try {
      socket = await connect();
    } on SocketException {
      _helperStart = null;
      await _ensureHelper(forUpdate: forUpdate);
      socket = await connect();
    }
    try {
      socket.write('${jsonEncode({'method': method, ...params})}\n');
      await socket.flush();
      final line = await socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 30));
      final response = jsonDecode(line) as Map<String, dynamic>;
      if (response['ok'] != true) throw KdError('agent', response['error'] as String);
      return response['state'] as Map<String, dynamic>? ?? {};
    } finally {
      socket.destroy();
    }
  }

  Future<void> _startConfiguredHelper() async {
    final state = await _rpc('status');
    if (state['sharedHostState'] == true) return;
    await _rpc('prepareUpdate');
    await _rpc('shutdownForUpdate');
    _helperStart = null;
    final socket = File('$dataDir/agent/control.sock');
    for (var attempt = 0; attempt < 40; attempt++) {
      if (!await socket.exists()) {
        await _ensureHelper();
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    throw const KdError('busy', 'The previous host helper is still running');
  }

  @override
  Future<SystemPermissionStatus> helperPermissions() async {
    final state = (await _rpc('status'))['permissions'] as Map<String, dynamic>;
    return SystemPermissionStatus(
      applicable: true,
      screenRecording: state['screenRecording'] as bool,
      accessibility: state['accessibility'] as bool,
    );
  }

  @override
  Future<void> openHelperSettings(SystemPermission permission) async {
    await _rpc(permission.name);
  }

  @override
  Future<HostServiceStatus> hostServiceStatus() async {
    final registration = await _channel.invokeMapMethod<String, dynamic>('serviceStatus');
    await _helperSetup;
    final state = await _rpc('status');
    return HostServiceStatus(
      registration: registration!['status'] as String,
      enabled: state['enabled'] as bool,
      hasPassword: state['enabled'] == true ? state['hasPassword'] as bool : hasFixedPassword(),
      deviceId: (state['deviceId'] as String?) ?? hostDevice().id ?? '',
      sessions: state['sessions'] as int,
      error: state['error'] as String? ?? '',
    );
  }

  @override
  Future<void> setHostServicePassword(String password) => setFixedPassword(password);

  Future<void> setHostServiceProxy(String? url) async {
    await _helperSetup;
    final state = await _rpc('setProxy', {'proxy': url});
    final error = state['error'] as String? ?? '';
    if (error.isNotEmpty) throw KdError(KdErrorCode.network, error);
  }

  @override
  Future<void> setHostServiceEnabled(
    bool enabled, {
    String? Function()? proxyOverride,
  }) async {
    await _helperSetup;
    if (enabled) {
      await _startConfiguredHelper();
      final state = await _rpc('status');
      if (state['enabled'] == true) {
        await _channel.invokeMethod<void>('registerService');
        await finishHostHandoff();
        return;
      }
      final config = server();
      await _rpc('configure', {
        'server': config.address,
        'serverKey': config.pin,
        'proxy': (proxyOverride ?? proxy)(),
      });
      await beginHostHandoff();
      try {
        await _channel.invokeMethod<void>('registerService');
        await _rpc('enable');
      } catch (_) {
        await _channel.invokeMethod<void>('unregisterService');
        rethrow;
      } finally {
        await finishHostHandoff();
      }
    } else {
      await _rpc('disable');
      try {
        await _channel.invokeMethod<void>('unregisterService');
      } finally {
        await finishHostHandoff();
      }
    }
  }

  @override
  Future<void> uninstallHostService() async {
    await _helperSetup;
    await _rpc('disable');
    try {
      await _rpc('stop');
      _helperStart = null;
      await _channel.invokeMethod<void>('unregisterService');
    } finally {
      await finishHostHandoff();
    }
  }

  @override
  Future<void> openLoginSettings() => _channel.invokeMethod<void>('openLoginSettings');

  Future<void> dispose() async {
    _disposed = true;
    if (_supportsInstallerOffers) _installerOfferChannel.setMethodCallHandler(null);
    _autoChecks.stop();
    await _helperSetup;
    await _updaterSetup;
    await _offerOperations;
    // An in-flight request owns the native pointer until it returns.
    while (_current.busy || _installing) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    await _updater?.dispose();
    await Future.wait([
      _updates.close(),
      _autoCheckChanges.close(),
      _installerOfferChanges.close(),
      _installerOfferFailures.close(),
    ]);
  }
}

/// Opens authenticated package links in the Linux desktop browser.
class NativeLinuxDesktopMaintenance extends NativeDesktopMaintenance
    implements ManualUpdateDownload {
  NativeLinuxDesktopMaintenance({
    required super.dataDir,
    required super.store,
    required super.activeSessions,
    required super.server,
    required super.proxy,
    required super.hostDevice,
    required super.hasFixedPassword,
    required super.setFixedPassword,
    required super.beginHostHandoff,
    required super.finishHostHandoff,
    required super.prepareToExit,
    super.hostSetting,
  });

  bool _serviceAvailable = false;

  @override
  bool get hostServiceSupported => _serviceAvailable;

  @override
  Future<void> start() async {
    await super.start();
    if (hostSetting != null) await hostServiceStatus();
  }

  Future<Map<String, dynamic>> _serviceState() async {
    final query = hostSetting;
    if (query == null) return {};
    final state = jsonDecode(await query('background_status')) as Map<String, dynamic>;
    _serviceAvailable = state['available'] == true;
    return state;
  }

  @override
  Future<HostServiceStatus> hostServiceStatus() async {
    final state = await _serviceState();
    return HostServiceStatus(
      registration: _serviceAvailable ? 'registered' : 'notRegistered',
      enabled: state['enabled'] == true,
      hasPassword: state['hasPassword'] == true,
      deviceId: state['deviceId'] as String? ?? '',
      sessions: state['sessions'] as int? ?? 0,
      error: state['error'] as String? ?? '',
      readOnly: state['readOnly'] == true,
    );
  }

  @override
  Future<SystemPermissionStatus> helperPermissions() async {
    final state = await _serviceState();
    final granted = state['permissionsGranted'] == true;
    return SystemPermissionStatus(
      applicable: state.containsKey('permissionsGranted'),
      screenRecording: granted,
      accessibility: granted,
    );
  }

  @override
  Future<void> setHostServiceEnabled(bool enabled, {String? Function()? proxyOverride}) =>
      _systemServiceSettings();

  @override
  Future<void> uninstallHostService() => _systemServiceSettings();

  @override
  Future<void> openLoginSettings() => _systemServiceSettings();

  @override
  Future<void> openHelperSettings(SystemPermission permission) => _systemServiceSettings();

  Future<void> _systemServiceSettings() async =>
      throw const KdError('unsupported', 'Manage the installed service with systemd');

  @override
  String get updateDownloadUrl =>
      currentUpdate.phase == UpdatePhase.available ? _verifiedDownloadUrl : '';

  @override
  Future<void> openUpdateDownload() async {
    final url = updateDownloadUrl;
    if (url.isEmpty) return;
    await NativeDesktopMaintenance._channel.invokeMethod<void>('openUrl', url);
  }

  @override
  Future<void> downloadUpdate() async {}

  @override
  Future<void> installUpdate() async {}
}
