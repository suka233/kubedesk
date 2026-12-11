import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../kd_bridge.dart';
import '../update_check_schedule.dart';
import 'native_store.dart';
import 'native_updater.dart';

typedef UpdatePresence = ({bool visible, bool mainOpen, bool hasTray, Duration idle});
typedef _SessionActivity = ({int active, Duration idle, bool known});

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
    this.closeUpdateSessions,
    this.hostSetting,
  }) : _lastActiveSessionCount = activeSessions();
  final String dataDir;
  final NativeStore _store;
  final int Function() activeSessions;
  int _lastActiveSessionCount;
  final ({String address, String pin}) Function() server;
  final String? Function() proxy;
  final LocalDevice Function() hostDevice;
  final bool Function() hasFixedPassword;
  final Future<void> Function(String password) setFixedPassword;
  final Future<void> Function() beginHostHandoff;
  final Future<void> Function() finishHostHandoff;
  final Future<void> Function() prepareToExit;
  final Future<void> Function()? closeUpdateSessions;
  Future<UpdatePresence> Function()? _presence;
  Future<void> Function()? _quitAfterUpdate;
  final Future<String> Function(String kind)? hostSetting;
  static const _channel = MethodChannel('kubedesk/maintenance');
  static const _installerOfferChannel = MethodChannel('kubedesk/installer-offers');
  static const _sessionsBusy = KdError('busy', 'End active sessions before updating');
  final _supportsInstallerOffers = defaultTargetPlatform == TargetPlatform.windows;
  final _updates = StreamController<UpdateStatus>.broadcast();
  final _activeSessionCountChanges = StreamController<int>.broadcast();
  final _autoCheckChanges = StreamController<bool>.broadcast();
  final _autoInstallChanges = StreamController<bool>.broadcast();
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
  Future<void>? _checkWork;
  Future<void>? _downloadWork;
  Future<void>? _installWork;
  Timer? _progressTimer;
  Timer? _retryTimer;
  Timer? _sessionTimer;
  Timer? _quietTimer;
  bool _samplingProgress = false;
  bool _polling = false;
  bool _waitedQuiet = false;
  bool _leaving = false;
  int _downloadFailures = 0;

  static const _sessionQuiet = Duration(seconds: 3);
  static const _idleInstallDelay = Duration(minutes: 10);
  bool _installing = false;
  bool _checkAfterOperation = false;
  Map<String, dynamic> _brand = {};
  String _version = '';
  String _verifiedDownloadUrl = '';
  UpdateStatus _current = const UpdateStatus(phase: UpdatePhase.disabled);
  InstallerOffer? _currentInstallerOffer;
  InstallOutcome? _installOutcome;

  /// Connects the updater to the desktop window lifecycle after startup.
  void configureUpdateLifecycle({
    required Future<UpdatePresence> Function() presence,
    required Future<void> Function() quit,
  }) {
    _presence = presence;
    _quitAfterUpdate = quit;
  }

  Future<void> start() {
    if (Platform.isMacOS && !Platform.environment.containsKey('KD_UPDATE_READY_FILE')) {
      restoreHelperAfterLaunch();
    }
    return _updaterSetup = _startUpdater();
  }

  /// Restores the configured login item after a replacement reaches the desktop.
  void restoreHelperAfterLaunch() {
    if (Platform.isMacOS && _helperSetup == null && !_disposed) {
      unawaited(
        _helperSetup = _restoreConfiguredHelper().whenComplete(() {
          _helperSetup = null;
        }),
      );
    }
  }

  Future<void> _startUpdater() async {
    try {
      final updater = NativeUpdater();
      _updater = updater;
      final config = await updater.initialize();
      _brand = config['brand'] as Map<String, dynamic>;
      _version = config['version'] as String;
      _updatesEnabled = config['enabled'] == true;
      await _recordRunVersion();
      _setPhase(_updatesEnabled ? UpdatePhase.idle : UpdatePhase.disabled);
      if (_supportsInstallerOffers || Platform.isMacOS) await _readInstallOutcome(updater);
      if (_supportsInstallerOffers) await _startInstallerOffers();
      _refreshAutoChecks(startup: true);
    } catch (error) {
      _setPhase(UpdatePhase.failed, failure: error);
    }
  }

  Future<void> _recordRunVersion() async {
    final previous = _store.lastRunVersion;
    // Keep an upgrade pending even if its first launch could not fetch the notes.
    if (previous == _version) return;
    // A version change is a new release to read about; without a record, data left by
    // an earlier version tells an upgrade from a fresh installation.
    final upgraded = previous != null || _store.hadInstallationData;
    _store.lastRunVersion = _version;
    _store.upgradeNotesPending = upgraded;
    if (previous == null && !upgraded) _store.dismissedReleaseNotes.add(_version);
    await _saveUpdateMetadata();
  }

  Future<void> _readInstallOutcome(NativeUpdater updater) async {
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
  }

  Future<void> _startInstallerOffers() async {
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
      await _handoffInstallerOffer();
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
    try {
      if (await _configuredHelperEnabled()) {
        await _startConfiguredHelper();
        if (!_disposed) await finishHostHandoff();
      }
    } on Exception {
      // A running login item can reconnect through the service panel later.
    }
  }

  Future<bool> _configuredHelperEnabled() async {
    final config = File('$dataDir/agent/agent.json');
    if (!await config.exists()) return false;
    return switch (jsonDecode(await config.readAsString())) {
      {'enabled': true} => true,
      _ => false,
    };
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
  int get activeSessionCount => activeSessions();

  @override
  Stream<int> get activeSessionCountChanges => _activeSessionCountChanges.stream;

  /// Publishes the count after the client changes its session or connection lists.
  void notifyActiveSessionCountChanged() {
    final count = activeSessionCount;
    if (_disposed || count == _lastActiveSessionCount) return;
    _lastActiveSessionCount = count;
    _activeSessionCountChanges.add(count);
  }

  @override
  WhatsNew? get whatsNew {
    if (!_store.upgradeNotesPending || _store.dismissedReleaseNotes.contains(_version)) return null;
    final notes = _store.updateReleaseNotes[_version];
    return notes == null ? null : WhatsNew(version: _version, notes: notes);
  }

  @override
  Future<void> dismissWhatsNew() async {
    if (whatsNew == null && !_store.dismissedReleaseNotes.contains(_version)) return;
    _store.upgradeNotesPending = false;
    _store.dismissedReleaseNotes.add(_version);
    _store.updateReleaseNotes.remove(_version);
    await _store.save();
  }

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

  @override
  bool get autoInstallWhenIdle => _store.autoInstallWhenIdle;

  @override
  Stream<bool> get autoInstallWhenIdleChanges => _autoInstallChanges.stream;

  @override
  Future<void> setAutoInstallWhenIdle(bool enabled) async {
    if (_disposed) throw StateError('Desktop maintenance is disposed');
    if (enabled != autoInstallWhenIdle) {
      _store.autoInstallWhenIdle = enabled;
      _autoInstallChanges.add(enabled);
    }
    await _store.save();
  }

  void _refreshAutoChecks({bool startup = false}) {
    if (_disposed || !_updatesEnabled || !autoCheckForUpdates) {
      _autoChecks.stop();
      _checkAfterOperation = false;
      return;
    }
    _checkAfterOperation = _downloadWork != null || _installing;
    _autoChecks.start(initialCheck: startup ? () => _checkForUpdates(startup: true) : null);
  }

  bool get _waiting => _current.phase == UpdatePhase.waitingForSessions;
  bool get _ready => _current.phase == UpdatePhase.ready || _waiting;

  void _publish(UpdateStatus value) {
    _current = value;
    if (_disposed) return;
    _updates.add(value);
    if (_ready && !_leaving) {
      _sessionTimer ??= Timer.periodic(const Duration(seconds: 1), (_) => unawaited(_poll()));
    } else {
      _sessionTimer?.cancel();
      _sessionTimer = null;
      _resetQuiet();
    }
  }

  void _setPhase(
    UpdatePhase phase, {
    UpdateStatus? release,
    Object? failure,
    double? progress,
    int sessions = 0,
  }) {
    final version = release ?? _current;
    _publish(
      UpdateStatus(
        phase: phase,
        version: version.version,
        notes: version.notes,
        error: failure is KdError ? failure.message : failure?.toString() ?? '',
        errorKind: failure == null ? null : _updateErrorKind(failure),
        lastCheckedAt: _store.lastCheckedAt,
        progress: progress,
        activeSessions: sessions,
      ),
    );
  }

  void _runDeferredCheck() {
    if (_checkAfterOperation && _checkWork == null && _downloadWork == null && !_installing) {
      _checkAfterOperation = false;
      unawaited(checkForUpdates());
    }
  }

  @override
  Future<void> checkForUpdates() => _checkForUpdates();

  Future<void> _checkForUpdates({bool startup = false}) {
    if (_disposed || _leaving || !_updatesEnabled || _installing || _waiting) {
      return Future.value();
    }
    if (_downloadWork != null) return Future.value();
    return _checkWork ??= _check(startup: startup).whenComplete(() {
      _checkWork = null;
      _runDeferredCheck();
    });
  }

  Future<void> _check({required bool startup}) async {
    _retryTimer?.cancel();
    _retryTimer = null;
    final previous = _current;
    _publish(UpdateStatus(phase: UpdatePhase.checking, lastCheckedAt: _store.lastCheckedAt));
    try {
      final response = await _updater!.request(NativeUpdater.checkOperation, proxy: proxy());
      _store.lastCheckedAt = DateTime.now().toUtc();
      if (response['currentNotes'] case final String notes
          when startup && _store.upgradeNotesPending && whatsNew == null) {
        _rememberReleaseNotes(_version, notes);
      }
      await _saveUpdateMetadata();
      if (_disposed || _leaving) return;
      final available = response['available'] as Map<String, dynamic>?;
      final channel = available?['channel'] as Map<String, dynamic>?;
      if (channel == null) {
        _verifiedDownloadUrl = '';
        _setPhase(UpdatePhase.idle);
        return;
      }
      final release = UpdateStatus(
        phase: UpdatePhase.available,
        version: channel['version'] as String,
        notes: channel['notes'] as String,
        lastCheckedAt: _store.lastCheckedAt,
      );
      if (this is ManualUpdateDownload) {
        final platforms = channel['platforms'] as Map<String, dynamic>?;
        final artifact = platforms?[available?['platform']] as Map<String, dynamic>?;
        _verifiedDownloadUrl = artifact?['url'] as String? ?? '';
        _publish(release);
      } else if (response['downloaded'] == true) {
        _setPhase(UpdatePhase.ready, release: release, sessions: activeSessions());
      } else {
        _downloadFailures = 0;
        await _startDownload(release);
      }
    } catch (error) {
      if (previous.phase == UpdatePhase.ready) {
        _setPhase(UpdatePhase.ready, release: previous, sessions: previous.activeSessions);
        debugPrint('Could not refresh the ready update ($error)');
      } else {
        _setPhase(UpdatePhase.failed, failure: error);
      }
    }
  }

  void _rememberReleaseNotes(String version, String notes) {
    if (notes.trim().isNotEmpty && !_store.dismissedReleaseNotes.contains(version)) {
      _store.updateReleaseNotes[version] = notes;
    }
  }

  Future<void> _saveUpdateMetadata() async {
    try {
      await _store.save();
    } on FileSystemException catch (error) {
      debugPrint('Could not save update metadata ($error)');
    }
  }

  Future<void> _startDownload(UpdateStatus release) =>
      _downloadWork ??= _download(release).whenComplete(() {
        _downloadWork = null;
        _runDeferredCheck();
      });

  Future<void> _download(UpdateStatus release) async {
    _setPhase(UpdatePhase.downloading, release: release, progress: 0);
    _progressTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      unawaited(_sampleProgress());
    });
    try {
      await _updater!.request(NativeUpdater.downloadOperation, proxy: proxy());
      if (_leaving || _disposed) return;
      _setPhase(UpdatePhase.ready, sessions: activeSessions());
    } catch (error) {
      if (_leaving || _disposed) return;
      _setPhase(UpdatePhase.failed, failure: error);
      final delay = Duration(seconds: math.min(5 << math.min(_downloadFailures++, 6), 300));
      _retryTimer = Timer(delay, () {
        _retryTimer = null;
        if (!_disposed && !_leaving) unawaited(_startDownload(release));
      });
    } finally {
      _progressTimer?.cancel();
      _progressTimer = null;
    }
  }

  Future<void> _sampleProgress() async {
    if (_samplingProgress || _disposed || _leaving) return;
    final download = _downloadWork;
    _samplingProgress = true;
    try {
      final snapshot = await _updater!.request(NativeUpdater.downloadProgressOperation);
      final progress = (snapshot['progress'] as num?)?.toDouble();
      if (identical(download, _downloadWork) &&
          _current.phase == UpdatePhase.downloading &&
          progress != null &&
          _current.progress != progress) {
        _setPhase(UpdatePhase.downloading, progress: progress);
      }
    } on Object catch (error) {
      debugPrint('Could not read update progress ($error)');
    } finally {
      _samplingProgress = false;
    }
  }

  Future<_SessionActivity> _activity() async {
    try {
      final local = await _updater!.request(NativeUpdater.sessionActivityOperation);
      final service = Platform.isWindows
          ? await _updater!.request(NativeUpdater.serviceActivityOperation)
          : Platform.isMacOS
          ? await _optionalMacUpdateRpc('updateActivity')
          : null;
      final active = (local['active'] as int) + (service?['active'] as int? ?? 0);
      final idle = local['idleMillis'] as int;
      return (
        active: math.max(active, activeSessions()),
        idle: Duration(milliseconds: math.min(idle, service?['idleMillis'] as int? ?? idle)),
        known: true,
      );
    } on Object {
      return (active: activeSessions(), idle: Duration.zero, known: false);
    }
  }

  void _resetQuiet() {
    _quietTimer?.cancel();
    _quietTimer = null;
    _waitedQuiet = false;
  }

  Future<void> _poll() async {
    if (_polling || !_ready || _installing || _disposed || _leaving) return;
    _polling = true;
    try {
      final activity = await _activity();
      if (!_ready || _installing || _disposed || _leaving) return;
      if (_current.activeSessions != activity.active) {
        _setPhase(_current.phase, sessions: activity.active);
      }
      if (_waiting) {
        if (activity.active != 0 || !activity.known) {
          _resetQuiet();
        } else if (!_waitedQuiet) {
          _quietTimer ??= Timer(_sessionQuiet, () {
            _quietTimer = null;
            _waitedQuiet = true;
            unawaited(_poll());
          });
        } else if (activity.idle >= _sessionQuiet) {
          await _startInstall(quiet: true);
        }
      } else if (autoInstallWhenIdle &&
          activity.known &&
          activity.active == 0 &&
          activity.idle >= _idleInstallDelay) {
        final presence = await _presence?.call();
        if (presence != null &&
            !presence.visible &&
            presence.hasTray &&
            presence.idle >= _idleInstallDelay &&
            autoInstallWhenIdle &&
            _current.phase == UpdatePhase.ready &&
            !_leaving) {
          await _startInstall(quiet: true, automatic: true);
        }
      }
    } on Object catch (error) {
      debugPrint('Could not finish the pending update ($error)');
    } finally {
      _polling = false;
    }
  }

  @override
  Future<void> restartToUpdate({bool force = false}) async {
    if (!_ready || _installing || _disposed || _leaving || _waiting && !force) return;
    if (!force) {
      final activity = await _activity();
      if (_current.phase != UpdatePhase.ready || _leaving || _disposed) return;
      if (activity.active != 0) {
        _setPhase(UpdatePhase.waitingForSessions, sessions: activity.active);
        return;
      }
    }
    await _startInstall(force: force);
  }

  @override
  Future<void> cancelPendingUpdate() async {
    if (!_waiting) return;
    _resetQuiet();
    _setPhase(UpdatePhase.ready, sessions: _current.activeSessions);
  }

  /// Hands off a ready update after the desktop's normal session shutdown.
  Future<void> installOnExit() async {
    beginExit();
    final installing = _installWork;
    await installing;
    if (_ready) {
      await _startInstall(force: true, onExit: true);
    } else if (_downloadWork != null) {
      await _updater!.request(NativeUpdater.cancelDownloadOperation);
      await _downloadWork;
    }
  }

  /// Stops scheduling restarts while normal desktop shutdown drains sessions.
  void beginExit() {
    _leaving = true;
    _retryTimer?.cancel();
    _sessionTimer?.cancel();
    _resetQuiet();
  }

  Future<void> _startInstall({
    bool force = false,
    bool quiet = false,
    bool automatic = false,
    bool onExit = false,
  }) {
    if (!_ready || _installing || _disposed || _leaving && !onExit) return Future.value();
    return _installWork ??=
        _install(
          force: force,
          quiet: quiet,
          automatic: automatic,
          onExit: onExit,
        ).whenComplete(() {
          _installWork = null;
          _runDeferredCheck();
        });
  }

  Future<void> _install({
    required bool force,
    required bool quiet,
    required bool automatic,
    required bool onExit,
  }) async {
    final previous = _current;
    _installing = true;
    _setPhase(UpdatePhase.installing);
    final updater = _updater!;
    var locked = false;
    var stoppedHelper = false;
    var handedOff = false;
    try {
      locked = force
          ? (await updater.request(NativeUpdater.lockForForcedUpdateOperation))['locked'] == true
          : quiet
          ? (await updater.request(NativeUpdater.lockAfterSessionsOperation))['locked'] == true
          : await updater.lockSessions(true);
      if (!locked) throw _sessionsBusy;
      if (force && !onExit) {
        await closeUpdateSessions?.call().timeout(const Duration(seconds: 10));
        await _drainLocalSessions(updater);
      }
      if (Platform.isMacOS) {
        await _helperSetup;
        final options = {
          'force': force,
          'requireQuiet': quiet,
        };
        var state = await _optionalMacUpdateRpc('prepareBundleUpdate', options);
        if (state == null && await _configuredHelperEnabled()) {
          await _ensureHelper(forUpdate: true);
          state = await _rpc('prepareBundleUpdate', options);
        }
        if (state?['busy'] == true) throw _sessionsBusy;
        stoppedHelper = state != null;
        if (stoppedHelper) {
          _helperStart = null;
          await _waitForHelperExit();
        }
      }
      if (previous.notes.trim().isNotEmpty) {
        _rememberReleaseNotes(previous.version, previous.notes);
        await _saveUpdateMetadata();
      }
      final presence = onExit ? null : await _presence?.call();
      if (_leaving && !onExit) {
        _publish(previous);
        return;
      }
      if (automatic &&
          (!autoInstallWhenIdle ||
              presence == null ||
              presence.visible ||
              !presence.hasTray ||
              presence.idle < _idleInstallDelay)) {
        _setPhase(UpdatePhase.ready);
        return;
      }
      final tray = presence?.mainOpen == false;
      final operation = onExit
          ? NativeUpdater.installOnExitOperation
          : switch ((force, quiet, tray)) {
              (true, _, true) => NativeUpdater.forceRestartInTrayOperation,
              (true, _, false) => NativeUpdater.forceRestartOperation,
              (false, true, true) => NativeUpdater.restartInTrayAfterSessionsOperation,
              (false, true, false) => NativeUpdater.restartAfterSessionsOperation,
              (false, false, true) => NativeUpdater.restartInTrayOperation,
              (false, false, false) => NativeUpdater.installUpdateOperation,
            };
      await updater.request(operation);
      handedOff = true;
      if (!onExit) {
        final quit = _quitAfterUpdate;
        if (quit != null) {
          unawaited(quit());
        } else {
          await prepareToExit();
          exit(0);
        }
      }
    } catch (error) {
      if (error is KdError && error.code == _sessionsBusy.code && !force) {
        _setPhase(
          automatic ? UpdatePhase.ready : UpdatePhase.waitingForSessions,
          sessions: math.max(previous.activeSessions, activeSessions()),
        );
      } else {
        _setPhase(UpdatePhase.failed, failure: error);
        rethrow;
      }
    } finally {
      if (!handedOff) {
        if (locked) await updater.lockSessions(false);
        if (stoppedHelper) await _restoreConfiguredHelper();
      }
      _installing = false;
    }
  }

  Future<void> _drainLocalSessions(NativeUpdater updater) async {
    for (var attempt = 0; attempt < 100; attempt++) {
      final activity = await updater.request(NativeUpdater.sessionActivityOperation);
      if (activity['active'] == 0) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    throw _sessionsBusy;
  }

  Future<void> _handoffInstallerOffer() async {
    if (_installing || activeSessions() != 0) throw _sessionsBusy;
    _installing = true;
    var locked = false;
    try {
      locked = await _updater!.lockSessions(true);
      if (!locked || activeSessions() != 0) throw _sessionsBusy;
      await _updater!.request(NativeUpdater.installInstallerOfferOperation);
      _publishInstallerOffer(null);
      await prepareToExit();
      exit(0);
    } catch (_) {
      if (locked) await _updater!.lockSessions(false);
      rethrow;
    } finally {
      _installing = false;
      _runDeferredCheck();
    }
  }

  Future<Map<String, dynamic>?> _optionalMacUpdateRpc(
    String method, [
    Map<String, dynamic> params = const {},
  ]) async {
    try {
      return await _rpc(method, params, false);
    } on SocketException catch (error) {
      if (error.osError?.errorCode case 2 || 61) return null;
      rethrow;
    }
  }

  Future<void> _waitForHelperExit() async {
    for (var attempt = 0; attempt < 40; attempt++) {
      try {
        final socket = await _connectMacHelper();
        socket.destroy();
      } on SocketException catch (error) {
        if (error.osError?.errorCode case 2 || 61) return;
        rethrow;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    throw const KdError('agent', 'The host helper did not exit for the update');
  }

  Future<Socket> _connectMacHelper() => Socket.connect(
    InternetAddress('$dataDir/agent/control.sock', type: InternetAddressType.unix),
    0,
    timeout: const Duration(seconds: 3),
  );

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

  Future<Map<String, dynamic>> _rpc(
    String method, [
    Map<String, dynamic> params = const {},
    bool startIfMissing = true,
  ]) async {
    final forUpdate = const {
      'prepareUpdate',
      'shutdownForUpdate',
      'prepareBundleUpdate',
      'updateActivity',
    }.contains(method);
    if (_current.phase == UpdatePhase.installing && !forUpdate) {
      throw const KdError('busy', 'An update is being installed');
    }
    late final Socket socket;
    try {
      socket = await _connectMacHelper();
    } on SocketException {
      if (!startIfMissing) rethrow;
      _helperStart = null;
      await _ensureHelper(forUpdate: forUpdate);
      socket = await _connectMacHelper();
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
  Future<HostServiceChangeResult> setHostServiceEnabled(
    bool enabled, {
    String? Function()? proxyOverride,
  }) async {
    try {
      await _helperSetup;
      if (!enabled) {
        await _rpc('disable');
        await _finishHostChange(() => _channel.invokeMethod<void>('unregisterService'));
        return const HostServiceChangeResult.disabled();
      }

      await _startConfiguredHelper();
      final alreadyEnabled = (await _rpc('status'))['enabled'] == true;
      if (!alreadyEnabled) {
        final config = server();
        if (config.address.isEmpty || config.pin.isEmpty) {
          return const HostServiceChangeResult.requiresTrustedServer();
        }
        await _rpc('configure', {
          'server': config.address,
          'serverKey': config.pin,
          'proxy': (proxyOverride ?? proxy)(),
        });
        await beginHostHandoff();
      }

      return await _finishHostChange(() async {
        final registration = await _channel.invokeMapMethod<String, dynamic>('registerService');
        final status = registration?['status'];
        if (status == 'requiresApproval') {
          return HostServiceChangeResult.requiresApproval(openLoginSettings);
        }
        if (status != 'enabled') {
          throw KdError('agent', 'macOS did not register the background service ($status)');
        }
        if (!alreadyEnabled) {
          try {
            await _rpc('enable');
          } on Exception {
            try {
              await _channel.invokeMethod<void>('unregisterService');
            } on Exception {
              // Keep the Agent's enable error if unregistering also fails.
            }
            rethrow;
          }
        }
        return const HostServiceChangeResult.enabled();
      });
    } on Exception catch (error) {
      return HostServiceChangeResult.failed(error);
    }
  }

  Future<T> _finishHostChange<T>(Future<T> Function() change) async {
    final T result;
    try {
      result = await change();
    } catch (_) {
      try {
        await finishHostHandoff();
      } on Exception {
        // Keep the original service error if resuming the desktop host fails.
      }
      rethrow;
    }
    await finishHostHandoff();
    return result;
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
    _progressTimer?.cancel();
    _retryTimer?.cancel();
    _sessionTimer?.cancel();
    _resetQuiet();
    if (_downloadWork != null) await _updater!.request(NativeUpdater.cancelDownloadOperation);
    await _helperSetup;
    await _updaterSetup;
    await _offerOperations;
    await _checkWork;
    await _downloadWork;
    await _installWork;
    await _updater?.dispose();
    await Future.wait([
      _updates.close(),
      _activeSessionCountChanges.close(),
      _autoCheckChanges.close(),
      _autoInstallChanges.close(),
      _installerOfferChanges.close(),
      _installerOfferFailures.close(),
    ]);
  }
}

UpdateErrorKind _updateErrorKind(Object error) => switch (error) {
  KdError(:final code) => switch (code) {
    'update_network' => UpdateErrorKind.network,
    'update_verification' => UpdateErrorKind.verification,
    'update_disk' => UpdateErrorKind.disk,
    'update_denied' || KdErrorCode.permissionDenied => UpdateErrorKind.denied,
    'update_service_unavailable' || 'agent' => UpdateErrorKind.serviceUnavailable,
    _ => UpdateErrorKind.other,
  },
  PlatformException(code: 'agent' || 'unavailable') ||
  SocketException() => UpdateErrorKind.serviceUnavailable,
  _ => UpdateErrorKind.other,
};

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
    super.closeUpdateSessions,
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
  Future<HostServiceChangeResult> setHostServiceEnabled(
    bool enabled, {
    String? Function()? proxyOverride,
  }) => _systemServiceSettings();

  @override
  Future<void> uninstallHostService() => _systemServiceSettings();

  @override
  Future<void> openLoginSettings() => _systemServiceSettings();

  @override
  Future<void> openHelperSettings(SystemPermission permission) => _systemServiceSettings();

  Future<T> _systemServiceSettings<T>() async =>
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
}
