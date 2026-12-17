import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:kd_texture/kd_texture.dart';

import '../api/cast.dart';
import '../api/client.dart';
import '../api/errors.dart';
import '../cast_state.dart';
import 'generated/api.dart' as rust;
import 'native_session.dart';

class NativeCast implements CastApi {
  NativeCast(this._hostSharing);

  final bool Function() _hostSharing;
  final _receiver = StreamController<CastReceiverState>.broadcast();
  final _offers = StreamController<CastOffer>.broadcast();
  final _sendUpdates = StreamController<List<CastSending>>.broadcast();
  final _active = <String, CastSendingController>{};
  final _pending = <int, CastApproval>{};
  CastReceiverState _current = const CastReceiverState();
  int _sequence = 0;
  bool _projectionOwned = false;
  Future<void>? _projectionRequest;
  bool _disposed = false;

  @override
  CastReceiverState get currentReceiverState => _current;
  @override
  Stream<CastReceiverState> get receiverState => castSnapshots(() => _current, _receiver.stream);
  @override
  Stream<CastOffer> get offers => _offers.stream;
  @override
  Stream<List<CastSending>> get sending => castSnapshots(_sending, _sendUpdates.stream);

  List<CastSending> _sending() => List.unmodifiable(_active.values);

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
    Map<String, Object>? screen;
    if (on) {
      final display = PlatformDispatcher.instance.views.firstOrNull?.display;
      if (display == null || display.size.isEmpty) {
        throw const KdError(KdErrorCode.castUnsupported, 'No receiving screen is available');
      }
      screen = {
        'pixel_width': display.size.width.round(),
        'pixel_height': display.size.height.round(),
        'scale': display.devicePixelRatio,
        'refresh_hz': display.refreshRate,
        'touch': Platform.isIOS || Platform.isAndroid,
      };
    }
    updateReceiver(await _call('receive', {'screen': screen}) as Map<String, dynamic>);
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

  @override
  Future<List<CastSource>> sources() async {
    final rows = await _call('sources') as List<dynamic>;
    return rows
        .cast<Map<String, dynamic>>()
        .map((row) {
          final display = PlatformDispatcher.instance.views.firstOrNull?.display;
          return CastSource(
            kind: CastSourceKind.values.byName(row['kind'] as String),
            id: row['id'] as String,
            name: row['name'] as String,
            width: row['width'] == 0 ? display?.size.width.round() ?? 0 : row['width'] as int,
            height: row['height'] == 0 ? display?.size.height.round() ?? 0 : row['height'] as int,
          );
        })
        .toList(growable: false);
  }

  @override
  ClientAttempt<CastSending> startCast(CastTarget target, CastOptions options, {String? code}) =>
      _start(target, options, {
        'target': {
          'id': target.id,
          'name': target.name,
          'platform': target.platform,
          'reach': target.reach.name,
          'accepts_casts': target.acceptsCasts,
          'trusted': target.trusted,
          'online': target.online,
          'addresses': target.addresses,
          'fingerprint': target.fingerprint,
        },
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
    if (Platform.isIOS) {
      return ClientAttempt(
        Future.error(
          const KdError(KdErrorCode.castUnsupported, 'Sending a cast requires screen capture'),
        ),
        () async {},
      );
    }
    final id = 'cast-${++_sequence}';
    var cancelled = false;
    var dispatched = false;
    Future<void> stop() async {
      cancelled = true;
      if (dispatched) {
        await _call('stop', {'id': id});
      } else {
        _finish(id, 'local');
      }
    }

    final cast = CastSendingController(id, target, options.source, stop);
    _active[id] = cast;
    _sendUpdates.add(_sending());
    final result = () async {
      try {
        if (Platform.isAndroid) {
          await (_projectionRequest ??= _enableProjection()).whenComplete(
            () => _projectionRequest = null,
          );
        }
        if (cancelled) throw const KdError(KdErrorCode.castRejected);
        dispatched = true;
        final source = options.source;
        final data =
            await _call('start', {
                  'id': id,
                  ...destination,
                  'source': {
                    'kind': source.kind.name,
                    'id': source.id,
                    'name': source.name,
                    'width': source.width,
                    'height': source.height,
                  },
                  'with_audio': options.withAudio,
                  'allow_control': options.allowControl,
                })
                as Map<String, dynamic>;
        final screen = data['screen'] as Map<String, dynamic>;
        cast.receiverScreen = CastScreen(
          pixelWidth: screen['pixel_width'] as int,
          pixelHeight: screen['pixel_height'] as int,
          scale: (screen['scale'] as num).toDouble(),
          refreshHz: (screen['refresh_hz'] as num).toDouble(),
          platform: screen['platform'] as String,
          touch: screen['touch'] == true,
        );
        return cast;
      } on Object catch (error) {
        _finish(id, error is KdError ? error.code : KdErrorCode.castUnreachable);
        rethrow;
      }
    }();
    return ClientAttempt(result, stop);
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
      _active[id]?.update(phase);
    }
  }

  void _finish(String id, String? reason) {
    final cast = _active.remove(id);
    cast?.update(CastSendingPhase.ended, reason: reason);
    if (cast != null && !_disposed) _sendUpdates.add(_sending());
    if (_active.isEmpty && _projectionOwned) {
      _projectionOwned = false;
      if (!_hostSharing()) unawaited(KdTexture.stopProjection().catchError((Object _) {}));
    }
  }

  @override
  Future<void> stopSending() async {
    for (final cast in List.of(_active.values)) {
      await cast.stop();
    }
  }

  Future<void> dispose() async {
    _disposed = true;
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
