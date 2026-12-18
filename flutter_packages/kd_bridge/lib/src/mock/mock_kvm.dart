import 'dart:async';

import '../api/errors.dart';
import '../api/kvm.dart';
import '../api/session.dart';

/// Keyboard and mouse sharing state for the nearby devices mock.
class MockKvm implements KvmApi {
  MockKvm(this.localId, String name, String platform, this._incoming)
    : _supported = platform == 'macos' || platform == 'windows',
      _permission = platform == 'macos' ? KvmPermission.granted : KvmPermission.notApplicable {
    _members.addAll([
      _member(localId, name, platform, 0, 2560, 1440),
      _member('studio-pc', 'Studio PC', 'windows', 2560, 1920, 1080),
      _member('studio-linux', 'Studio Linux', 'linux', -1920, 1920, 1080),
    ]);
  }

  final String localId;
  final void Function(IncomingRequest) _incoming;
  final bool _supported;
  final _members = <KvmMember>[];
  final _devices = <KvmCandidate>[
    const KvmCandidate(
      deviceId: 'side-desk',
      name: 'Side Desk',
      platform: 'macos',
      sameAccount: true,
    ),
    const KvmCandidate(
      deviceId: 'guest-laptop',
      name: 'Guest Laptop',
      platform: 'windows',
      sameAccount: false,
    ),
  ];
  final _states = StreamController<KvmState>.broadcast();
  final _candidates = StreamController<List<KvmCandidate>>.broadcast();
  final _invites = StreamController<KvmInvite>.broadcast();
  final _pending = <String, Completer<void>>{};
  KvmPermission _permission;
  bool _enabled = true;
  bool _secure = false;
  bool _requireModifier = false;
  bool _translated = false;
  bool _allowed = true;
  String _releaseKey = 'Ctrl+Alt+Shift+Esc';
  KvmRole _role = KvmRole.idle;
  String? _peer;

  static KvmMember _member(
    String id,
    String name,
    String platform,
    double x,
    int w,
    int h,
  ) => KvmMember(
    deviceId: id,
    name: name,
    platform: platform,
    online: true,
    direct: true,
    swapCtrlCommand: false,
    screens: [
      KvmScreen(deviceId: id, displayId: '1', width: w, height: h, x: x, y: 0),
    ],
  );

  static KvmMember _copy(
    KvmMember member, {
    List<KvmScreen>? screens,
    bool? direct,
    bool? swapped,
  }) => KvmMember(
    deviceId: member.deviceId,
    name: member.name,
    platform: member.platform,
    online: member.online,
    direct: direct ?? member.direct,
    swapCtrlCommand: swapped ?? member.swapCtrlCommand,
    screens: screens ?? member.screens,
  );

  @override
  KvmState get current => KvmState(
    enabled: _enabled && _allowed,
    role: _role,
    peerId: _peer,
    members: List.unmodifiable(_members),
    captureSupported: _supported,
    permission: _permission,
    secureInputActive: _secure,
    releaseHotkey: _releaseKey,
    requireModifier: _requireModifier,
    translatedKeys: _translated,
  );

  @override
  Stream<KvmState> get state => _initial(_states.stream, () => current);

  List<KvmCandidate> get _available => List.unmodifiable(
    _devices.where(
      (candidate) => _members.every((member) => member.deviceId != candidate.deviceId),
    ),
  );

  @override
  Stream<List<KvmCandidate>> get candidates => _initial(_candidates.stream, () => _available);
  @override
  Stream<KvmInvite> get invites => _invites.stream;

  static Stream<T> _initial<T>(Stream<T> updates, T Function() initial) =>
      Stream.multi((controller) {
        controller.onCancel = updates.listen(controller.add, onDone: controller.close).cancel;
        controller.add(initial());
      }, isBroadcast: true);

  void _publish() {
    _states.add(current);
    _candidates.add(_available);
  }

  void _idle() {
    _role = KvmRole.idle;
    _peer = null;
  }

  void _checkEnabled() {
    if (!_allowed) throw const KdError(KdErrorCode.kvmPolicyDenied);
    if (!_enabled) throw const KdError(KdErrorCode.kvmUnsupported);
  }

  int _index(String id) {
    final index = _members.indexWhere((member) => member.deviceId == id);
    if (index == -1) throw const KdError(KdErrorCode.invalidArgument);
    return index;
  }

  /// Updates the OS permission presented to the user.
  void simulatePermission(KvmPermission permission) {
    _permission = permission;
    if (permission != KvmPermission.granted && permission != KvmPermission.notApplicable) {
      _idle();
    }
    _publish();
  }

  /// Models a macOS password field enabling Secure Input.
  void simulateSecureInput(bool active) {
    _secure = active;
    if (active) _idle();
    _publish();
  }

  /// Marks a member as having a direct route or a relay-only route.
  void simulateDirect(String deviceId, bool direct) {
    final index = _index(deviceId);
    _members[index] = _copy(_members[index], direct: direct);
    if (!direct && _peer == deviceId) _idle();
    _publish();
  }

  /// Changes the administrator policy for the mock.
  void simulatePolicy(bool allowed) {
    _allowed = allowed;
    if (!allowed) _idle();
    _publish();
  }

  /// Delivers the same request to both the normal approval flow and the KVM invite stream.
  KvmInvite simulateIncoming({
    String deviceId = 'guest-laptop',
    String name = 'Guest Laptop',
    String platform = 'windows',
  }) {
    final closed = _pending.putIfAbsent(deviceId, Completer<void>.new);
    Future<void> answer(bool accept) async {
      if (closed.isCompleted) return;
      if (accept) {
        _checkEnabled();
        _add(
          KvmCandidate(
            deviceId: deviceId,
            name: name,
            platform: platform,
            sameAccount: false,
          ),
        );
      }
      _pending.remove(deviceId)?.complete();
    }

    final invite = KvmInvite(
      fromId: deviceId,
      fromName: name,
      platform: platform,
      accept: () => answer(true),
      reject: () => answer(false),
    );
    _incoming(
      KvmIncomingRequest(
        invite,
        fingerprint: 'AAAA-BBBB-CCCC-DDDD-EEEE',
        sas: '426187',
        expiresAt: DateTime.now().add(const Duration(seconds: 35)),
        closed: closed.future,
      ),
    );
    _invites.add(invite);
    return invite;
  }

  void _add(KvmCandidate candidate) {
    if (_members.any((member) => member.deviceId == candidate.deviceId)) return;
    if (_members.length >= 4) throw const KdError(KdErrorCode.kvmGroupFull);
    final x = _members
        .expand((member) => member.screens)
        .map((screen) => screen.x + screen.width)
        .reduce((a, b) => a > b ? a : b);
    _members.add(
      _member(
        candidate.deviceId,
        candidate.name,
        candidate.platform,
        x,
        1600,
        900,
      ),
    );
    _publish();
  }

  @override
  Future<void> invite(String deviceId) async {
    _checkEnabled();
    final candidate = _available.where((candidate) => candidate.deviceId == deviceId).firstOrNull;
    if (candidate == null) throw const KdError(KdErrorCode.kvmNeedsDirect);
    _add(candidate);
  }

  @override
  Future<void> setEnabled(bool on) async {
    if (on && !_allowed) throw const KdError(KdErrorCode.kvmPolicyDenied);
    _enabled = on;
    if (!on) _idle();
    _publish();
  }

  @override
  Future<void> leaveGroup() async {
    _idle();
    _members.removeWhere((member) => member.deviceId != localId);
    _publish();
  }

  @override
  Future<void> removeMember(String deviceId) async {
    if (deviceId == localId) return leaveGroup();
    if (_peer == deviceId) _idle();
    _members.removeAt(_index(deviceId));
    _publish();
  }

  @override
  Future<void> setLayout(List<KvmScreen> screens) async {
    final previous = {
      for (final member in _members)
        for (final screen in member.screens) (screen.deviceId, screen.displayId): screen,
    };
    final seen = <(String, String)>{};
    if (screens.length != previous.length ||
        screens.any((screen) {
          final key = (screen.deviceId, screen.displayId);
          final original = previous[key];
          return !seen.add(key) ||
              original?.width != screen.width ||
              original?.height != screen.height ||
              !(screen.x.abs() <= 1000000 && screen.y.abs() <= 1000000);
        })) {
      throw const KdError(KdErrorCode.invalidArgument);
    }
    for (var i = 0; i < _members.length; i++) {
      final member = _members[i];
      _members[i] = _copy(
        member,
        screens: List.unmodifiable(
          screens.where((screen) => screen.deviceId == member.deviceId),
        ),
      );
    }
    _idle();
    _publish();
  }

  @override
  Future<void> setSwapCtrlCommand(String deviceId, bool on) async {
    final index = _index(deviceId);
    _members[index] = _copy(_members[index], swapped: on);
    _idle();
    _publish();
  }

  @override
  Future<void> setReleaseHotkey(String hotkey) async {
    final parts = hotkey.toLowerCase().split('+').map((part) => part.trim()).toList();
    final modifiers = parts.take(parts.length - 1).toSet();
    if (parts.length < 2 ||
        parts.last.isEmpty ||
        modifiers.length != parts.length - 1 ||
        !modifiers.every(
          {'ctrl', 'shift', 'alt', 'cmd', 'meta', 'option', 'control'}.contains,
        )) {
      throw const KdError(KdErrorCode.invalidArgument);
    }
    _releaseKey = hotkey;
    _idle();
    _publish();
  }

  @override
  Future<void> setRequireModifier(bool on) async {
    _requireModifier = on;
    _publish();
  }

  @override
  Future<void> setTranslatedKeys(bool on) async {
    _translated = on;
    _idle();
    _publish();
  }

  @override
  Future<void> switchTo(String? deviceId) async {
    if (deviceId == null || deviceId == localId) {
      _idle();
    } else {
      _checkEnabled();
      if (!_supported) throw const KdError(KdErrorCode.kvmUnsupported);
      if (_permission != KvmPermission.granted && _permission != KvmPermission.notApplicable) {
        throw const KdError(KdErrorCode.kvmPermissionMissing);
      }
      if (_secure) throw const KdError(KdErrorCode.kvmRejected);
      if (!_members[_index(deviceId)].direct) {
        throw const KdError(KdErrorCode.kvmNeedsDirect);
      }
      _role = KvmRole.sending;
      _peer = deviceId;
    }
    _publish();
  }

  /// Replaces the group and the devices that could be invited with a scripted arrangement,
  /// such as the public demonstration's two computers on one desk. Sharing goes idle.
  void simulateGroup(List<KvmMember> members, {List<KvmCandidate>? candidates}) {
    _members
      ..clear()
      ..addAll(members);
    if (candidates != null) {
      _devices
        ..clear()
        ..addAll(candidates);
    }
    _idle();
    _publish();
  }

  /// Models another device using this computer's keyboard and mouse.
  void simulateReceiving(String fromId) {
    _index(fromId);
    _role = KvmRole.receiving;
    _peer = fromId;
    _publish();
  }

  /// Ends [simulateReceiving], or any other hand-over.
  void simulateIdle() {
    _idle();
    _publish();
  }

  Future<void> dispose() async {
    for (final closed in _pending.values) {
      closed.complete();
    }
    _pending.clear();
    await Future.wait([_states.close(), _candidates.close(), _invites.close()]);
  }
}
