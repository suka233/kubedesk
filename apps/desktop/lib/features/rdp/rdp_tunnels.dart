import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import 'rdp_client.dart';

/// How long a tunnel stays open with nothing connected to it, where KubeDesk
/// cannot see whether the client is still open.
const Duration kRdpIdleLimit = Duration(minutes: 3);

enum RdpTunnelState {
  /// The client is open, or was just started, and is not connected.
  waiting,
  connected,

  /// The network is down; what runs through the tunnel survives if it returns soon.
  reconnecting,

  /// The connection to the other computer has ended.
  lost,
}

/// The tunnels that Remote Desktop clients of this computer go through.
class RdpTunnels extends ChangeNotifier {
  static final RdpTunnels instance = RdpTunnels();

  final List<RdpTunnel> _all = [];
  List<RdpTunnel> get all => List.unmodifiable(_all);

  /// How many of them somebody is working through.
  int get inUse => _all.where((tunnel) => tunnel.forward.connections > 0).length;

  /// The tunnel to [peerId], unless its connection has ended.
  RdpTunnel? to(String peerId) => _all
      .where((tunnel) => tunnel.peerId == peerId && tunnel.state != RdpTunnelState.lost)
      .firstOrNull;

  /// Takes over [session], which exists only for [forward].
  RdpTunnel add({
    required String peerId,
    required String name,
    required RemoteSession session,
    required RemotePortForward forward,
  }) {
    final tunnel = RdpTunnel._(this, peerId, name, session, forward);
    for (final old in _all.where((old) => old.peerId == peerId).toList()) {
      unawaited(old.close());
    }
    _all.add(tunnel);
    notifyListeners();
    return tunnel;
  }

  void _changed() => notifyListeners();

  void _remove(RdpTunnel tunnel) {
    if (_all.remove(tunnel)) notifyListeners();
  }
}

/// One connection to another computer that carries nothing but Remote Desktop.
class RdpTunnel {
  RdpTunnel._(this._owner, this.peerId, this.name, this._session, this.forward)
    : _client = RdpClient(address: forward.localAddress, name: name) {
    _subscriptions = [
      forward.connectionChanges.listen((_) => _update()),
      _session.state.listen((_) => _update()),
      if (_session case final SessionHealth health)
        health.linkStatusChanges.listen((_) => _update()),
    ];
    _update();
  }

  final RdpTunnels _owner;
  final String peerId;
  final String name;
  final RemoteSession _session;
  final RemotePortForward forward;
  final RdpClient _client;
  late final List<StreamSubscription<Object?>> _subscriptions;
  Timer? _idle;

  /// Clients that are known to be open.
  int _clients = 0;

  /// The last client was closed; nothing will connect any more.
  bool _clientGone = false;
  bool _closed = false;

  RdpTunnelState get state {
    if (_session.currentState.isClosed) return RdpTunnelState.lost;
    if (_session case final SessionHealth health
        when health.linkStatus.health == LinkHealth.reconnecting) {
      return RdpTunnelState.reconnecting;
    }
    return forward.connections > 0 ? RdpTunnelState.connected : RdpTunnelState.waiting;
  }

  /// Opens the Remote Desktop client of this system. Where KubeDesk can see the
  /// client run, this completes only once it was closed. Throws when it did not start.
  Future<void> openClient() async {
    _clients++;
    _update();
    try {
      _clientGone = await _client.open();
    } finally {
      _clients--;
      _update();
    }
  }

  void _update() {
    if (_closed) return;
    if (_session.currentState.isClosed) {
      _idle?.cancel();
      unawaited(_client.dispose());
    } else if (_clients > 0 || forward.connections > 0) {
      _idle?.cancel();
      _idle = null;
    } else if (_clientGone) {
      unawaited(close());
      return;
    } else {
      _idle ??= Timer(kRdpIdleLimit, () => unawaited(close()));
    }
    _owner._changed();
  }

  /// Ends the connection, and whatever still runs through it.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _idle?.cancel();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _owner._remove(this);
    await _client.dispose();
    try {
      await _session.close();
    } on KdError {
      // It ended by itself.
    }
  }
}
