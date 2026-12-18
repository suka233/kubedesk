import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// What the application knows about keyboard and mouse sharing right now: its state as the core
/// reports it, and the devices that could be invited. The card on the Nearby devices page, the
/// bar in every window and the small window that tells where the input is all read it, so they
/// always agree.
class KvmHub extends ChangeNotifier {
  KvmHub._(this.kvm) : _state = kvm.current {
    _stateSub = kvm.state.listen((state) {
      _state = state;
      notifyListeners();
    });
    _candidateSub = kvm.candidates.listen((list) {
      _candidates = list;
      notifyListeners();
    });
  }

  static final Expando<KvmHub> _hubs = Expando('KvmHub');

  /// The hub of [kvm]; one for as long as that interface lives.
  static KvmHub of(KvmApi kvm) => _hubs[kvm] ??= KvmHub._(kvm);

  /// The hub of the running client.
  static KvmHub get current => of(KubeDeskClient.instance.kvm);

  final KvmApi kvm;
  late final StreamSubscription<KvmState> _stateSub;
  late final StreamSubscription<List<KvmCandidate>> _candidateSub;
  KvmState _state;
  List<KvmCandidate> _candidates = const [];
  Object? _incomingError;

  KvmState get state => _state;

  /// The last error from approving an incoming invitation.
  Object? get incomingError => _incomingError;
  set incomingError(Object? error) {
    if (_incomingError == error) return;
    _incomingError = error;
    notifyListeners();
  }

  /// The devices that could be invited into the group.
  List<KvmCandidate> get candidates => _candidates;

  /// The member that is this computer, or null while the group has none.
  ///
  /// The state does not say which member is this device, so it is found by the ID of the
  /// local device, then by its name and system; failing both, the first member is taken, which
  /// the core lists first.
  KvmMember? get local => localKvmMember(_state.members, KubeDeskClient.instance.localDevice);

  /// The members other than this computer.
  List<KvmMember> get others {
    final self = local;
    return [
      for (final member in _state.members)
        if (member.deviceId != self?.deviceId) member,
    ];
  }

  /// The member with [deviceId], or null.
  KvmMember? member(String? deviceId) {
    if (deviceId == null) return null;
    for (final member in _state.members) {
      if (member.deviceId == deviceId) return member;
    }
    return null;
  }

  /// The peer the keyboard and mouse are on, or that sends them here; null while idle or
  /// when the peer is not in the list.
  KvmMember? get peer => _state.role == KvmRole.idle ? null : member(_state.peerId);

  /// Whether the group can take one more device.
  bool get hasRoom => _state.members.length < kKvmMaxMembers;

  @override
  void dispose() {
    unawaited(_stateSub.cancel());
    unawaited(_candidateSub.cancel());
    super.dispose();
  }
}

/// A group holds at most this many devices.
const int kKvmMaxMembers = 4;

/// The member of [members] that is [device]: by ID, else by name and system, else the first.
KvmMember? localKvmMember(List<KvmMember> members, LocalDevice device) {
  if (members.isEmpty) return null;
  final id = device.id;
  if (id != null) {
    for (final member in members) {
      if (member.deviceId == id) return member;
    }
  }
  final same = [
    for (final member in members)
      if (member.name == device.name && member.platform == device.platform.name) member,
  ];
  if (same.length == 1) return same.single;
  return members.first;
}
