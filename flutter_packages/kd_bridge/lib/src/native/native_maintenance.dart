import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../kd_bridge.dart';
import '../update_check_schedule.dart';
import 'native_store.dart';
import 'native_updater.dart';

/// Owns the signed update workflow and the host handoff to the login item.
class NativeDesktopMaintenance implements DesktopMaintenance, AutomaticUpdateSettings {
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
  static const _channel = MethodChannel('kubedesk/maintenance');
  final _updates = StreamController<UpdateStatus>.broadcast();
  final _autoCheckChanges = StreamController<bool>.broadcast();
  late final _autoChecks = UpdateCheckSchedule(checkForUpdates);
  NativeUpdater? _updater;
  Future<void>? _updaterSetup;
  Future<void>? _helperSetup;
  Future<void>? _helperStart;
  bool _disposed = false;
  bool _updatesEnabled = false;
  bool _checking = false;
  bool _checkAfterOperation = false;
  Map<String, dynamic> _brand = {};
  String _version = '';
  String _verifiedDownloadUrl = '';
  UpdateStatus _current = const UpdateStatus(phase: UpdatePhase.disabled);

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
      _refreshAutoChecks();
    } catch (error) {
      _publish(UpdateStatus(phase: UpdatePhase.failed, error: '$error'));
    }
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
    _checkAfterOperation = _current.busy && _current.phase != UpdatePhase.checking;
    _autoChecks.start();
  }

  void _publish(UpdateStatus value) {
    _current = value;
    if (_disposed) return;
    _updates.add(value);
    if (_checkAfterOperation && !value.busy) {
      _checkAfterOperation = false;
      unawaited(checkForUpdates());
    }
  }

  @override
  Future<void> checkForUpdates() async {
    if (_disposed || !_updatesEnabled || _checking || _current.busy) {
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
    if (_disposed || _current.phase != UpdatePhase.available) return;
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
    if (activeSessions() != 0) throw const KdError('busy', 'End active sessions before updating');
    final previous = _current;
    _publish(
      UpdateStatus(phase: UpdatePhase.installing, version: previous.version, notes: previous.notes),
    );
    var locked = false;
    try {
      locked = await _updater!.lockSessions(true);
      if (!locked) throw const KdError('busy', 'End active sessions before updating');
      if (Platform.isMacOS) {
        await _rpc('prepareUpdate');
        await _rpc('shutdownForUpdate');
        _helperStart = null;
      }
      if (activeSessions() != 0) throw const KdError('busy', 'End active sessions before updating');
      await _updater!.request(3, activeSessions: activeSessions());
      await prepareToExit();
      exit(0);
    } catch (error) {
      if (locked) await _updater!.lockSessions(false);
      _publish(UpdateStatus(phase: UpdatePhase.failed, error: '$error'));
      if (Platform.isMacOS) {
        try {
          await _ensureHelper();
        } catch (_) {
          /* Surface the original installation error. */
        }
      }
      rethrow;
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
    _autoChecks.stop();
    await _helperSetup;
    await _updaterSetup;
    // An in-flight request owns the native pointer until it returns.
    while (_current.busy) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    await _updater?.dispose();
    await Future.wait([_updates.close(), _autoCheckChanges.close()]);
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
  });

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
