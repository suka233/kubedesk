import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/services.dart';
import 'package:kd_texture/kd_texture.dart';

import '../api/cast.dart';
import '../api/client.dart';
import '../api/errors.dart';
import '../cast_state.dart';
import 'generated/api.dart' as rust;
import 'native_second_screen.dart';
import 'native_session.dart';

class NativeCast implements CastApi {
  NativeCast(this._hostSharing, this._proxy) {
    if (Platform.isIOS) {
      _broadcast.setMethodCallHandler((call) async {
        if (call.method == 'statusChanged') {
          _broadcastStatus(jsonDecode(call.arguments as String) as Map<String, dynamic>);
        }
      });
      unawaited(_restoreBroadcast());
    }
  }

  final bool Function() _hostSharing;
  final String? Function() _proxy;
  static const _broadcast = MethodChannel('com.usekube.kubedesk/broadcast');
  final _receiver = StreamController<CastReceiverState>.broadcast();
  final _offers = StreamController<CastOffer>.broadcast();
  final _sendUpdates = StreamController<List<CastSending>>.broadcast();
  final _active = <String, CastSendingController>{};
  final _broadcastTimestamps = <String, num>{};
  final _pending = <int, CastApproval>{};
  CastReceiverState _current = const CastReceiverState();
  int _sequence = 0;
  bool _projectionOwned = false;
  Future<void>? _projectionRequest;
  bool _disposed = false;
  bool _sendAllowed = true;
  String? _policyStoppedBroadcast;

  @override
  CastReceiverState get currentReceiverState => _current;
  @override
  Stream<CastReceiverState> get receiverState => castSnapshots(() => _current, _receiver.stream);
  @override
  Stream<CastOffer> get offers => _offers.stream;
  @override
  Stream<List<CastSending>> get sending => castSnapshots(() => currentSending, _sendUpdates.stream);

  @override
  List<CastSending> get currentSending => List.unmodifiable(_active.values);

  Future<dynamic> _call(String action, [Map<String, Object?> args = const {}]) async => jsonDecode(
    await nativeCall(
      () => rust.clientAssistance(
        payload: jsonEncode({
          'kind': 'cast',
          'cast': {'action': action, ...args},
        }),
      ),
    ),
  );

  void updateReceiver(Map<String, dynamic> data) {
    if (data['send_allowed'] case final bool allowed when allowed != _sendAllowed) {
      _sendAllowed = allowed;
      if (Platform.isIOS && !allowed) unawaited(_stopDisallowedBroadcast());
    }
    final receiving = data['receiving'] == true;
    _current = CastReceiverState(
      receiving: receiving,
      code: data['code'] as String?,
      qrPayload: data['qr_payload'] as String?,
      trustedDirect: data['trusted_direct'] == true,
      current: receiving ? _current.current : null,
    );
    if (!_disposed) _receiver.add(_current);
  }

  @override
  Future<void> setReceiving(bool on) async {
    final view = on ? secondScreenMetrics() : null;
    updateReceiver(
      await _call('receive', {
            'enabled': on,
            'screen': view == null
                ? null
                : {
                    'pixel_width': view.pixelWidth,
                    'pixel_height': view.pixelHeight,
                    'scale': view.scale,
                    'refresh_hz': view.refreshHz,
                    'touch': view.touch,
                  },
          })
          as Map<String, dynamic>,
    );
  }

  @override
  Future<void> setTrustedDirect(bool on) async =>
      updateReceiver(await _call('trusted_direct', {'enabled': on}) as Map<String, dynamic>);

  void incoming(NativeRemoteSession session, String source, bool allowControl) {
    _setCurrent(
      IncomingCast(
        sessionId: session.sessionId,
        fromId: session.peerId,
        fromName: session.peerName,
        sourceName: source,
        controlAllowed: allowControl,
        session: session,
      ),
    );
  }

  void closed(String id) {
    if (_current.current?.sessionId == id) _setCurrent(null);
  }

  void _setCurrent(IncomingCast? incoming) {
    _current = CastReceiverState(
      receiving: _current.receiving,
      code: _current.code,
      qrPayload: _current.qrPayload,
      trustedDirect: _current.trustedDirect,
      current: incoming,
    );
    if (!_disposed) _receiver.add(_current);
  }

  CastOffer offer(rust.IncomingInfo info, Map<String, dynamic> data) {
    final offer = CastApproval(
      fromId: info.controllerId,
      fromName: info.controllerName,
      sourceName: data['source_name'] as String,
      withAudio: data['with_audio'] == true,
      allowControl: data['allow_control'] == true,
      replacesCurrent: data['replaces_current'] == true,
      fingerprint: info.fingerprint,
      sas: info.sas,
      firstContact: info.firstContact,
      expiresAt: DateTime.fromMillisecondsSinceEpoch(info.expiresAtMs),
      decide: (allow) => nativeCall(
        () => rust.approve(
          requestId: info.requestId,
          allow: allow,
          permissions: allow ? ['view'] : [],
        ),
      ),
    );
    _pending[info.requestId] = offer;
    _offers.add(offer);
    return offer;
  }

  void offerClosed(int id) => _pending.remove(id)?.finish();

  @override
  Stream<List<CastTarget>> get targets async* {
    while (!_disposed) {
      try {
        final entries = await _call('targets') as List<dynamic>;
        yield entries.cast<Map<String, dynamic>>().map(_target).toList(growable: false);
      } on KdError {
        yield const [];
      }
      await Future<void>.delayed(const Duration(seconds: 5));
    }
  }

  static CastTarget _target(Map<String, dynamic> json) => CastTarget(
    id: json['id'] as String,
    name: json['name'] as String,
    platform: json['platform'] as String,
    reach: CastReach.values.byName(json['reach'] as String),
    acceptsCasts: json['accepts_casts'] == true,
    trusted: json['trusted'] == true,
    online: json['online'] as bool?,
    addresses: (json['addresses'] as List<dynamic>).cast<String>(),
    fingerprint: json['fingerprint'] as String?,
  );

  static Map<String, Object> _sourceJson(CastSource source) => {
    'kind': source.kind.name,
    'id': source.id,
    'name': source.name,
    'width': source.width,
    'height': source.height,
  };

  static CastSource _source(Map<String, dynamic> row) {
    final display = PlatformDispatcher.instance.views.firstOrNull?.display;
    return CastSource(
      kind: CastSourceKind.values.byName(row['kind'] as String),
      id: row['id'] as String,
      name: row['name'] as String,
      width: row['width'] == 0 ? display?.size.width.round() ?? 0 : row['width'] as int,
      height: row['height'] == 0 ? display?.size.height.round() ?? 0 : row['height'] as int,
    );
  }

  @override
  Future<List<CastSource>> sources() async {
    final rows = await _call('sources') as List<dynamic>;
    return rows.cast<Map<String, dynamic>>().map(_source).toList(growable: false);
  }

  @override
  ClientAttempt<CastSending> startCast(CastTarget target, CastOptions options, {String? code}) =>
      _start(target, options, {
        'target': nativeCastTarget(target),
        'code': code,
      });

  @override
  ClientAttempt<CastSending> startCastFromQr(String payload, CastOptions options) {
    final uri = Uri.tryParse(payload);
    final id = uri?.queryParameters['id'];
    if (uri == null || uri.scheme != 'kubedesk' || uri.host != 'cast' || id == null) {
      return ClientAttempt(Future.error(const KdError(KdErrorCode.castUnsupported)), () async {});
    }
    final target = CastTarget(
      id: id,
      name: id,
      platform: '',
      reach: uri.queryParameters.containsKey('address') ? CastReach.lan : CastReach.server,
      acceptsCasts: false,
      trusted: false,
    );
    return _start(target, options, {'qr': payload});
  }

  ClientAttempt<CastSending> _start(
    CastTarget target,
    CastOptions options,
    Map<String, Object?> destination,
  ) {
    final ios = Platform.isIOS;
    final id = ios ? _broadcastId() : 'cast-${++_sequence}';
    var cancelled = false;
    var dispatched = false;
    var prepared = false;
    Future<void> stop() async {
      cancelled = true;
      if (ios && prepared) {
        await _stopBroadcast(id);
      } else if (!ios && dispatched) {
        await _call('stop', {'id': id});
      } else {
        _finish(id, 'local');
      }
    }

    final cast = CastSendingController(id, target, options.source, stop);
    _active[id] = cast;
    _sendUpdates.add(currentSending);
    final result = () async {
      try {
        if (!_sendAllowed) throw const KdError(KdErrorCode.castPolicyDenied);
        if (Platform.isAndroid) {
          await (_projectionRequest ??= _enableProjection()).whenComplete(
            () => _projectionRequest = null,
          );
        }
        if (cancelled) throw const KdError(KdErrorCode.castRejected);
        dispatched = true;
        final data =
            await _call('start', {
                  'id': id,
                  ...destination,
                  'source': _sourceJson(options.source),
                  'with_audio': options.withAudio,
                  'allow_control': options.allowControl,
                  if (ios) 'proxy': _proxy(),
                })
                as Map<String, dynamic>;
        if (ios) {
          if (cancelled) throw const KdError(KdErrorCode.castRejected);
          if (!_sendAllowed || !_active.containsKey(id)) {
            throw const KdError(KdErrorCode.castPolicyDenied);
          }
          final record = await _broadcastCall('prepare', {
            'id': id,
            'configuration': data['broadcast'] as String,
            'metadata': jsonEncode({
              'target': nativeCastTarget(target),
              'source': _sourceJson(options.source),
            }),
          });
          if (record == null) throw const KdError(KdErrorCode.castUnreachable);
          prepared = true;
          if (cancelled || _disposed) {
            await _stopBroadcast(id);
            throw const KdError(KdErrorCode.castRejected);
          }
          if (!_sendAllowed || !_active.containsKey(id)) {
            await _stopDisallowedBroadcast(id);
            throw const KdError(KdErrorCode.castPolicyDenied);
          }
          _broadcastStatus(record);
        } else {
          cast.receiverScreen = _screen(data['screen'] as Map<String, dynamic>);
        }
        return cast;
      } on Object catch (error) {
        _finish(
          id,
          cancelled
              ? 'local'
              : error is KdError
              ? error.code
              : KdErrorCode.castUnreachable,
        );
        rethrow;
      }
    }();
    return ClientAttempt(result, stop);
  }

  static CastScreen _screen(Map<String, dynamic> screen) => CastScreen(
    pixelWidth: screen['pixel_width'] as int,
    pixelHeight: screen['pixel_height'] as int,
    scale: (screen['scale'] as num).toDouble(),
    refreshHz: (screen['refresh_hz'] as num).toDouble(),
    platform: screen['platform'] as String,
    touch: screen['touch'] == true,
  );

  String _broadcastId() {
    final random = Random.secure();
    return List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  Future<Map<String, dynamic>?> _broadcastCall(String method, [Map<String, Object?>? args]) async {
    try {
      final record = await _broadcast.invokeMethod<String>(method, args);
      return record == null ? null : jsonDecode(record) as Map<String, dynamic>;
    } on PlatformException catch (error) {
      throw KdError(error.code, error.message ?? '');
    } on MissingPluginException {
      throw const KdError(KdErrorCode.castUnsupported);
    }
  }

  Future<void> _stopBroadcast(String id) async {
    final record = await _broadcastCall('stop', {'id': id});
    if (record == null) {
      _finish(id, 'local');
    } else {
      _broadcastStatus(record);
    }
  }

  Future<void> _stopDisallowedBroadcast([String? id]) async {
    if (id == null && _active.isEmpty) await _restoreBroadcast();
    id ??= _active.keys.firstOrNull;
    if (id == null || _policyStoppedBroadcast == id) return;
    _policyStoppedBroadcast = id;
    try {
      await _stopBroadcast(id);
    } on KdError {
      if (_policyStoppedBroadcast == id) _policyStoppedBroadcast = null;
    }
  }

  Future<void> _restoreBroadcast() async {
    try {
      final record = await _broadcastCall('status');
      if (_disposed || record == null || _active.isNotEmpty) return;
      final snapshot = record['snapshot'] as Map<String, dynamic>;
      if (snapshot['phase'] == CastSendingPhase.ended.name) return;
      final id = record['id'] as String;
      final metadata = jsonDecode(record['metadata'] as String) as Map<String, dynamic>;
      _active[id] = CastSendingController(
        id,
        _target(metadata['target'] as Map<String, dynamic>),
        _source(metadata['source'] as Map<String, dynamic>),
        () => _stopBroadcast(id),
      );
      _broadcastStatus(record);
      _sendUpdates.add(currentSending);
    } on KdError {
      // The user can still receive a cast when the broadcast extension is unavailable.
    }
  }

  void _broadcastStatus(Map<String, dynamic> record) {
    final id = record['id'] as String;
    final cast = _active[id];
    if (cast == null) return;
    final updated = record['updatedAt'] as num;
    final previous = _broadcastTimestamps[id];
    if (previous != null && updated < previous) return;
    _broadcastTimestamps[id] = updated;
    final snapshot = record['snapshot'] as Map<String, dynamic>;
    final screen = snapshot['screen'] as Map<String, dynamic>?;
    if (screen != null) cast.receiverScreen = _screen(screen);
    if (snapshot['phase'] == CastSendingPhase.waitingApproval.name) {
      // The shared extension status carries the approval SAS in its existing string field.
      cast.update(CastSendingPhase.waitingApproval, sas: snapshot['reason'] as String?);
      return;
    }
    sendingEvent(id, snapshot);
  }

  Future<void> _enableProjection() async {
    if ((await KdTexture.permissions())['screenRecording'] == true) return;
    try {
      await KdTexture.openSettings('screenRecording');
      _projectionOwned = true;
    } on Object {
      throw const KdError(KdErrorCode.castRejected, 'Screen capture was declined');
    }
  }

  void sendingEvent(String id, Map<String, dynamic> data) {
    final phase = CastSendingPhase.values.byName(data['phase'] as String);
    if (phase == CastSendingPhase.ended) {
      _finish(id, data['reason'] as String?);
    } else {
      _active[id]?.update(phase, sas: data['sas'] as String?);
    }
  }

  void _finish(String id, String? reason) {
    _broadcastTimestamps.remove(id);
    if (_policyStoppedBroadcast == id) {
      _policyStoppedBroadcast = null;
      reason = KdErrorCode.castPolicyDenied;
    }
    final cast = _active.remove(id);
    cast?.update(CastSendingPhase.ended, reason: reason);
    if (cast != null && !_disposed) _sendUpdates.add(currentSending);
    if (_active.isEmpty && _projectionOwned) {
      _projectionOwned = false;
      if (!_hostSharing()) unawaited(KdTexture.stopProjection().catchError((Object _) {}));
    }
  }

  @override
  Future<void> stopSending() async {
    if (Platform.isIOS && _active.isEmpty) await _restoreBroadcast();
    for (final cast in List.of(_active.values)) {
      await cast.stop();
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    if (Platform.isIOS) _broadcast.setMethodCallHandler(null);
    for (final id in List.of(_active.keys)) {
      _finish(id, 'local');
    }
    for (final offer in _pending.values) {
      offer.finish();
    }
    _pending.clear();
    await Future.wait([_receiver.close(), _offers.close(), _sendUpdates.close()]);
  }
}

Map<String, Object?> nativeCastTarget(CastTarget target) => {
  'id': target.id,
  'name': target.name,
  'platform': target.platform,
  'reach': target.reach.name,
  'accepts_casts': target.acceptsCasts,
  'trusted': target.trusted,
  'online': target.online,
  'addresses': target.addresses,
  'fingerprint': target.fingerprint,
};
