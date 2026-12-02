import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../../kd_bridge.dart';

class _SetupOperation {
  _SetupOperation({required this.installing});

  final bool installing;
  final result = Completer<void>();
  bool launchRequested = false;
  bool started = false;
  bool cancelled = false;
  Future<bool>? cancellation;
}

/// Coordinates the Windows runner and the local host during setup.
class NativeWindowsInstall implements WindowsInstallAccess {
  NativeWindowsInstall({
    required this.beginHostHandoff,
    required this.finishHostHandoff,
    required this.prepareToExit,
    required this.requireIdle,
    this.channel = const MethodChannel('kubedesk/install'),
    this.pollInterval = const Duration(milliseconds: 150),
    this.inspectInterval = const Duration(seconds: 2),
    this.elevationTimeout = const Duration(minutes: 2),
    this.setupTimeout = const Duration(minutes: 5),
  });

  final Future<String?> Function() beginHostHandoff;
  final Future<void> Function() finishHostHandoff;
  final Future<void> Function() prepareToExit;
  final void Function() requireIdle;
  final MethodChannel channel;
  final Duration pollInterval;
  final Duration inspectInterval;
  final Duration elevationTimeout;
  final Duration setupTimeout;

  final _progress = StreamController<InstallProgress>.broadcast();
  late final _changes = StreamController<WindowsInstallState>.broadcast(
    onListen: () => _watch = Timer.periodic(
      inspectInterval,
      (_) => unawaited(_inspectWhileIdle()),
    ),
    onCancel: () => _watch?.cancel(),
  );
  Timer? _watch;
  var _applicationId = '';
  var _installed = false;
  var _available = false;
  var _disposed = false;
  var _inspecting = false;
  var _generation = 0;
  var _lastState = WindowsInstallState.portable;
  _SetupOperation? _operation;

  Future<void> initialize(String applicationId) async {
    _applicationId = applicationId;
    await _inspect();
  }

  @override
  bool get installAvailable => _available;

  @override
  WindowsInstallState get installState => _operation != null
      ? WindowsInstallState.installing
      : _installed
      ? WindowsInstallState.installed
      : WindowsInstallState.portable;

  @override
  Stream<WindowsInstallState> get installStateChanges => _changes.stream;

  @override
  Stream<InstallProgress> get installProgress => _progress.stream;

  void _publishState() {
    final next = installState;
    if (_lastState == next || _disposed) return;
    _lastState = next;
    _changes.add(next);
  }

  Future<void> _inspect() async {
    final generation = _generation;
    try {
      final state = await _call<Map<Object?, Object?>>('inspect');
      if (_disposed || generation != _generation || state == null) return;
      _installed = state['installed'] == true;
      _available = state['available'] == true;
    } on KdError catch (error) {
      if (error.code != 'launcher_missing') rethrow;
      if (generation == _generation) _available = false;
    }
    _publishState();
  }

  Future<void> _inspectWhileIdle() async {
    if (_disposed || _operation != null || _inspecting || _applicationId.isEmpty) return;
    _inspecting = true;
    try {
      await _inspect();
    } on KdError {
      // Keep the last snapshot if the runner is temporarily unavailable.
    } finally {
      _inspecting = false;
    }
  }

  Future<T?> _call<T>(
    String method, [
    Map<String, Object?> extra = const {},
  ]) async {
    try {
      return await channel.invokeMethod<T>(method, {
        'applicationId': _applicationId,
        ...extra,
      });
    } on PlatformException catch (error) {
      if (error.code == 'install_failed' || error.code == 'uninstall_failed') {
        throw _failure(error.code, error.message ?? '', error.details);
      }
      throw KdError(error.code, error.message ?? '');
    } on MissingPluginException {
      throw const KdError(
        'launcher_missing',
        'The Windows installer is unavailable in this app',
      );
    }
  }

  static KdError _failure(String code, String diagnostic, Object? reason) => KdError.withReason(
    code,
    reason is String && InstallFailureReason.values.contains(reason)
        ? reason
        : InstallFailureReason.unknown,
    diagnostic,
  );

  _SetupOperation _begin({bool installing = false}) {
    if (_disposed || _applicationId.isEmpty) {
      throw const KdError('offline', 'Start the client before changing setup');
    }
    if (_operation != null) {
      throw const KdError('busy', 'An installation operation is in progress');
    }
    if (installing && !_available) {
      throw const KdError(
        'launcher_missing',
        'Start the app from the Windows launcher to install it',
      );
    }
    requireIdle();
    _generation++;
    final operation = _operation = _SetupOperation(installing: installing);
    _publishState();
    return operation;
  }

  // An elevated operation can outlive the caller's deadline. Keep tracking it
  // until it settles so a retry cannot overlap setup or the host handoff.
  Future<void> _run(_SetupOperation operation, Future<void> Function() work) {
    unawaited(_complete(operation, work));
    return operation.result.future;
  }

  Future<void> _complete(
    _SetupOperation operation,
    Future<void> Function() work,
  ) async {
    try {
      await work();
      if (operation.installing && !_disposed) _progress.add(InstallProgress.done);
      if (!operation.result.isCompleted) operation.result.complete();
    } catch (error, stack) {
      if (!operation.result.isCompleted) operation.result.completeError(error, stack);
    } finally {
      _operation = null;
      _publishState();
    }
  }

  void _checkCancelled(_SetupOperation operation) {
    if (_disposed || operation.cancelled) {
      throw const KdError(KdErrorCode.cancelled);
    }
  }

  @override
  Future<void> install({
    required bool desktopShortcut,
    required bool service,
  }) async {
    final operation = _begin(installing: true);
    return _run(operation, () async {
      _progress.add(InstallProgress.elevating);
      try {
        final migration = service ? await beginHostHandoff() : null;
        _checkCancelled(operation);
        operation.launchRequested = true;
        await _call<bool>('install', {
          'desktopShortcut': desktopShortcut,
          'service': service,
          'migration': migration,
        });
        await _wait(operation);
        _installed = true;
      } catch (_) {
        if (!_disposed) {
          if (service) {
            try {
              await finishHostHandoff();
            } on KdError {
              // Preserve the setup failure.
            }
          }
          await _inspectAfterFailure();
        }
        rethrow;
      }
      if (_disposed) return;
      if (service) await finishHostHandoff();
      await _call<void>('cleanCache');
    });
  }

  @override
  Future<bool> cancelInstall() async {
    final operation = _operation;
    if (operation == null || !operation.installing || operation.started) return false;
    return operation.cancellation ??= _cancel(operation);
  }

  Future<bool> _cancel(_SetupOperation operation) async {
    if (operation.launchRequested && await _call<bool>('cancelInstall') != true) return false;
    operation.cancelled = true;
    return true;
  }

  @override
  Future<void> uninstall() async {
    final operation = _begin();
    return _run(operation, () async {
      try {
        final exitApp = await _call<bool>('uninstall') ?? false;
        await _wait(operation, exitApp: exitApp);
        _installed = false;
        if (exitApp) await prepareToExit();
      } catch (_) {
        if (!_disposed) await _inspectAfterFailure();
        rethrow;
      }
    });
  }

  Future<void> _inspectAfterFailure() async {
    try {
      await _inspect();
    } on KdError {
      // Preserve the operation's original error.
    }
  }

  @override
  Future<void> relaunchInstalled() async {
    final operation = _begin();
    return _run(operation, () async {
      await _call<void>('relaunch');
      await prepareToExit();
    });
  }

  Future<void> _wait(_SetupOperation operation, {bool exitApp = false}) async {
    final emitted = <InstallProgress>{};
    final elapsed = Stopwatch()..start();
    final failure = operation.installing ? 'install_failed' : 'uninstall_failed';
    while (true) {
      _checkCancelled(operation);
      final limit = operation.started ? setupTimeout : elevationTimeout;
      if (!operation.result.isCompleted && elapsed.elapsed >= limit) {
        final error = KdError(
          KdErrorCode.timeout,
          operation.started ? 'Windows setup is still running' : 'Windows elevation timed out',
        );
        if (!operation.started && operation.installing && await cancelInstall()) {
          throw error;
        }
        operation.result.completeError(error);
      }

      final update = await _call<Map<Object?, Object?>>('poll') ?? const {};
      _checkCancelled(operation);
      final lines = const LineSplitter().convert(
        update['status'] as String? ?? '',
      );
      final exitCode = update['exitCode'] as int?;
      final winError = update['winError'] as int?;
      if (winError == 1223 || exitCode == 1223) {
        throw const KdError(KdErrorCode.cancelled);
      }
      if (winError != null) {
        throw _failure(
          failure,
          'Unable to start Windows setup (Windows $winError)',
          null,
        );
      }
      if (!operation.started &&
          (update['started'] == true || exitCode != null || lines.isNotEmpty)) {
        operation.started = true;
        elapsed.reset();
      }

      String? reason;
      String? diagnostic;
      for (final line in lines) {
        if (line.startsWith('reason:')) reason = line.substring('reason:'.length);
        if (line.startsWith('error:')) diagnostic = line.substring('error:'.length);
        if (operation.installing) {
          final phase = switch (line) {
            'copying' => InstallProgress.copying,
            'service' => InstallProgress.service,
            _ => null,
          };
          if (phase != null && emitted.add(phase)) _progress.add(phase);
        }
      }
      if (diagnostic != null && (!operation.installing || exitCode != null)) {
        throw _failure(failure, diagnostic, reason);
      }
      if (exitCode != null && exitCode != 0) {
        throw _failure(failure, 'Setup exited with $exitCode', null);
      }
      if (operation.installing && exitCode == 0) {
        if (!lines.contains('done')) {
          throw _failure(failure, 'Setup did not report completion', null);
        }
        return;
      }
      // The NSIS uninstaller normally moves to a temporary executable, so the
      // original process exit does not tell us when file removal has finished.
      if (!operation.installing &&
          (lines.contains('done') || (exitApp && lines.contains('ready')))) {
        return;
      }
      await Future<void>.delayed(pollInterval);
    }
  }

  Future<void> dispose() async {
    _watch?.cancel();
    try {
      await cancelInstall();
    } on KdError {
      // Closing the runner also closes any ungranted installation event.
    }
    _disposed = true;
    await Future.wait([_progress.close(), _changes.close()]);
  }
}
