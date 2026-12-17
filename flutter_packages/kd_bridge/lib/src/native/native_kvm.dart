import 'dart:async';
import 'dart:convert';

import '../api/kvm.dart';
import '../api/session.dart';

const _initial = KvmState(
  enabled: false,
  role: KvmRole.idle,
  members: [],
  captureSupported: false,
  permission: KvmPermission.notApplicable,
  secureInputActive: false,
  releaseHotkey: 'Ctrl+Alt+Shift+Esc',
  requireModifier: false,
);

class NativeKvm implements KvmApi {
  NativeKvm(this._call, this._incoming);

  final Future<void> Function(String) _call;
  final void Function(IncomingRequest) _incoming;
  final _states = StreamController<KvmState>.broadcast();
  final _candidates = StreamController<List<KvmCandidate>>.broadcast();
  final _invites = StreamController<KvmInvite>.broadcast();
  final _pending = <int, Completer<void>>{};
  KvmState _state = _initial;
  List<KvmCandidate> _devices = const [];

  @override
  KvmState get current => _state;
  @override
  Stream<KvmState> get state => _withInitial(_states.stream, () => _state);
  @override
  Stream<List<KvmCandidate>> get candidates => _withInitial(_candidates.stream, () => _devices);
  @override
  Stream<KvmInvite> get invites => _invites.stream;

  static Stream<T> _withInitial<T>(Stream<T> source, T Function() initial) =>
      Stream.multi((controller) {
        final subscription = source.listen(
          controller.add,
          onDone: controller.close,
        );
        controller.onCancel = subscription.cancel;
        controller.add(initial());
      }, isBroadcast: true);

  void receive(String text) {
    final snapshot = jsonDecode(text) as Map<String, dynamic>;
    _state = KvmState(
      enabled: snapshot['enabled'] as bool,
      role: KvmRole.values.byName(snapshot['role'] as String),
      peerId: snapshot['peerId'] as String?,
      members: _list(snapshot['members'], _member),
      captureSupported: snapshot['captureSupported'] as bool,
      permission: KvmPermission.values.byName(snapshot['permission'] as String),
      secureInputActive: snapshot['secureInputActive'] as bool,
      releaseHotkey: snapshot['releaseHotkey'] as String,
      requireModifier: snapshot['requireModifier'] as bool,
      translatedKeys: snapshot['translatedKeys'] as bool? ?? false,
    );
    _states.add(_state);
    _devices = _list(
      snapshot['candidates'],
      (row) => KvmCandidate(
        deviceId: row['deviceId'] as String,
        name: row['name'] as String,
        platform: row['platform'] as String,
        sameAccount: row['sameAccount'] as bool,
      ),
    );
    _candidates.add(_devices);
    final rows = (snapshot['invites'] as List<dynamic>).cast<Map<String, dynamic>>();
    final active = rows.map((row) => row['id'] as int).toSet();
    for (final id in _pending.keys.toList()) {
      if (!active.contains(id)) _close(id);
    }
    for (final row in rows) {
      final id = row['id'] as int;
      if (_pending.containsKey(id)) continue;
      final closed = _pending[id] = Completer<void>();
      final invite = KvmInvite(
        fromId: row['fromId'] as String,
        fromName: row['fromName'] as String,
        platform: row['platform'] as String,
        accept: () => _operation('answer', {'id': id, 'accept': true}),
        reject: () => _operation('answer', {'id': id, 'accept': false}),
      );
      final request = KvmIncomingRequest(
        invite,
        fingerprint: row['fingerprint'] as String,
        sas: row['sas'] as String,
        expiresAt: DateTime.fromMillisecondsSinceEpoch(
          row['expiresAtMs'] as int,
        ),
        closed: closed.future,
      );
      _incoming(request);
      _invites.add(invite);
    }
  }

  static List<T> _list<T>(
    Object? value,
    T Function(Map<String, dynamic>) convert,
  ) => List.unmodifiable(
    (value as List<dynamic>).cast<Map<String, dynamic>>().map(convert),
  );

  static KvmMember _member(Map<String, dynamic> row) => KvmMember(
    deviceId: row['deviceId'] as String,
    name: row['name'] as String,
    platform: row['platform'] as String,
    online: row['online'] as bool,
    direct: row['direct'] as bool,
    swapCtrlCommand: row['swapCtrlCommand'] as bool,
    screens: _list(
      row['screens'],
      (screen) => KvmScreen(
        deviceId: screen['deviceId'] as String,
        displayId: screen['displayId'] as String,
        width: screen['width'] as int,
        height: screen['height'] as int,
        x: (screen['x'] as num).toDouble(),
        y: (screen['y'] as num).toDouble(),
      ),
    ),
  );

  void _close(int id) => _pending.remove(id)?.complete();

  void reset() {
    for (final id in _pending.keys.toList()) {
      _close(id);
    }
    _states.add(_state = _initial);
    _candidates.add(_devices = const []);
  }

  Future<void> dispose() async {
    reset();
    await Future.wait([_states.close(), _candidates.close(), _invites.close()]);
  }

  Future<void> _operation(
    String kind, [
    Map<String, Object?> fields = const {},
  ]) => _call(jsonEncode({'kind': kind, ...fields}));

  @override
  Future<void> setEnabled(bool on) => _operation('setEnabled', {'on': on});
  @override
  Future<void> invite(String deviceId) => _operation('invite', {'deviceId': deviceId});
  @override
  Future<void> leaveGroup() => _operation('leaveGroup');
  @override
  Future<void> removeMember(String deviceId) => _operation('removeMember', {'deviceId': deviceId});
  @override
  Future<void> setLayout(List<KvmScreen> screens) => _operation('setLayout', {
    'screens': [
      for (final screen in screens)
        {
          'deviceId': screen.deviceId,
          'displayId': screen.displayId,
          'width': screen.width,
          'height': screen.height,
          'x': screen.x,
          'y': screen.y,
        },
    ],
  });
  @override
  Future<void> setSwapCtrlCommand(String deviceId, bool on) =>
      _operation('setSwapCtrlCommand', {'deviceId': deviceId, 'on': on});
  @override
  Future<void> setReleaseHotkey(String hotkey) =>
      _operation('setReleaseHotkey', {'hotkey': hotkey});
  @override
  Future<void> setRequireModifier(bool on) => _operation('setRequireModifier', {'on': on});
  @override
  Future<void> setTranslatedKeys(bool on) => _operation('setTranslatedKeys', {'on': on});
  @override
  Future<void> switchTo(String? deviceId) => _operation('switchTo', {'deviceId': deviceId});
}
