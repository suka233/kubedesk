import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../api/session.dart';

/// Retains pending phone approvals and mirrors them to Android while the app is hidden.
class AndroidHostApprovals with WidgetsBindingObserver {
  AndroidHostApprovals(Stream<IncomingRequest> requests) {
    _background = _isBackground(_binding.lifecycleState);
    _binding.addObserver(this);
    _requests = requests.listen(_add);
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'opened') await _selectOpenedRequest();
    });
    unawaited(_selectOpenedRequest());
  }

  static const _channel = MethodChannel('kubedesk/host_approval_notifications');
  static final _processTag = DateTime.now().microsecondsSinceEpoch;
  static int _nextId = 0;

  final _binding = WidgetsBinding.instance;
  final _pending = <String, ({IncomingRequest request, Timer expiry})>{};
  final _current = ValueNotifier<IncomingRequest?>(null);
  late final StreamSubscription<IncomingRequest> _requests;
  late bool _background;

  /// The request the UI should present. Tapping a notification selects its request.
  ValueListenable<IncomingRequest?> get currentRequest => _current;

  static bool _isBackground(AppLifecycleState? state) => switch (state) {
    AppLifecycleState.hidden || AppLifecycleState.paused || AppLifecycleState.detached => true,
    _ => false,
  };

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final background = _isBackground(state);
    if (_background == background) return;
    _background = background;
    for (final entry in _pending.entries) {
      if (background) {
        _show(entry.key, entry.value.request);
      } else {
        _cancel(entry.key);
      }
    }
  }

  void _add(IncomingRequest request) {
    final remaining = request.expiresAt.difference(DateTime.now());
    if (remaining <= Duration.zero) return;
    final id = '$_processTag-${_nextId++}';
    _pending[id] = (request: request, expiry: Timer(remaining, () => _remove(id)));
    unawaited(request.closed.then((_) => _remove(id)));
    if (_background) _show(id, request);
    _current.value ??= request;
  }

  void _remove(String id) {
    final finished = _pending.remove(id);
    if (finished == null) return;
    finished.expiry.cancel();
    if (_background) _cancel(id);
    if (identical(_current.value, finished.request)) {
      _current.value = _pending.values.firstOrNull?.request;
    }
  }

  void _show(String id, IncomingRequest request) {
    unawaited(
      _invoke<void>('show', {
        'id': id,
        'name': request.controllerName.isEmpty ? request.controllerId : request.controllerName,
        'expiresAtMs': request.expiresAt.millisecondsSinceEpoch,
      }),
    );
  }

  void _cancel(String id) => unawaited(_invoke<void>('cancel', id));

  Future<void> _selectOpenedRequest() async {
    final id = await _invoke<String>('takeOpenedRequest');
    final request = _pending[id]?.request;
    if (request != null && request.expiresAt.isAfter(DateTime.now())) _current.value = request;
  }

  Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Stops watching the client and removes outstanding notifications.
  Future<void> dispose() async {
    _binding.removeObserver(this);
    _channel.setMethodCallHandler(null);
    final done = _requests.cancel();
    for (final entry in _pending.entries) {
      entry.value.expiry.cancel();
      if (_background) _cancel(entry.key);
    }
    _pending.clear();
    _current.dispose();
    await done;
  }
}
