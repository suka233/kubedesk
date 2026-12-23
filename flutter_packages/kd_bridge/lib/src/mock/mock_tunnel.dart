import 'dart:async';

import '../api/channels.dart';
import '../api/errors.dart';
import 'mock_options.dart';

/// Port forwarding of a mock session. Nothing listens on the address it reports.
mixin MockSessionTunnel implements SessionChannels {
  MockOptions get options;

  /// The forwards opened so far, including closed ones.
  final mockForwards = <MockPortForward>[];

  @override
  Future<RemoteTerminal> openTerminal({String shell = '', int rows = 24, int columns = 80}) =>
      Future.error(const KdError('unsupported', 'The mock has no terminal'));

  @override
  Future<RemotePortStatus> probePort({required String host, required int port}) async =>
      options.remotePortStatus;

  @override
  Future<RemotePortForward> openPortForward({
    int localPort = 0,
    required String remoteHost,
    required int remotePort,
  }) async {
    final forward = MockPortForward(
      '127.0.0.1:${localPort == 0 ? 53000 + mockForwards.length : localPort}',
      '$remoteHost:$remotePort',
    );
    mockForwards.add(forward);
    return forward;
  }

  void disposeTunnel() {
    for (final forward in mockForwards) {
      unawaited(forward.close());
    }
  }
}

class MockPortForward implements RemotePortForward {
  MockPortForward(this.localAddress, this.remoteAddress);

  @override
  final String localAddress;
  final String remoteAddress;
  final _changes = StreamController<int>.broadcast();
  int _connections = 0;

  bool get closed => _changes.isClosed;

  @override
  int get connections => _connections;
  @override
  Stream<int> get connectionChanges => _changes.stream;

  /// Local programs connect to or leave [localAddress].
  void simulateConnections(int connections) {
    if (closed || connections == _connections) return;
    _connections = connections;
    _changes.add(connections);
  }

  @override
  Future<void> close() async {
    simulateConnections(0);
    unawaited(_changes.close());
  }
}
