import 'dart:typed_data';

import 'errors.dart';
import 'session.dart';

/// One remote PTY's bytes, exit status or failure diagnostic.
class TerminalUpdate {
  const TerminalUpdate({this.data, this.exitCode, this.error});
  final Uint8List? data;
  final int? exitCode;
  final String? error;
}

/// Remote PTY lifetime; closing releases that shell.
abstract class RemoteTerminal {
  Stream<TerminalUpdate> get events;
  Future<void> write(Uint8List bytes);
  Future<void> resize(int rows, int columns);
  Future<void> close();
}

/// What answered when a port of the other computer was tried.
enum RemotePortStatus {
  open,

  /// Nothing listens on the port.
  refused,

  /// The port did not answer in time.
  unreachable,

  /// This connection may not forward ports.
  denied,

  /// The other computer ties port forwarding to its current login, and ends it
  /// when somebody signs in another way.
  loginBound,
}

/// A local loopback listener and all of its forwarded connections.
abstract class RemotePortForward {
  String get localAddress;

  /// How many programs are connected to [localAddress].
  int get connections;
  Stream<int> get connectionChanges;
  Future<void> close();
}

/// Optional feature interface for session implementations with PTY and tunnels.
abstract class SessionChannels {
  Future<RemoteTerminal> openTerminal({String shell = '', int rows = 24, int columns = 80});
  Future<RemotePortForward> openPortForward({
    int localPort = 0,
    required String remoteHost,
    required int remotePort,
  });

  /// Tries a port of the other computer without opening a local listener.
  Future<RemotePortStatus> probePort({required String host, required int port});
}

/// Channel entry points available through the shared session contract.
extension RemoteSessionChannels on RemoteSession {
  Future<RemoteTerminal> openTerminal({String shell = '', int rows = 24, int columns = 80}) {
    final self = this;
    if (self is SessionChannels) {
      return (self as SessionChannels).openTerminal(shell: shell, rows: rows, columns: columns);
    }
    throw const KdError('unsupported', 'Terminal channels are unavailable in this implementation');
  }

  Future<RemotePortForward> openPortForward({
    int localPort = 0,
    required String remoteHost,
    required int remotePort,
  }) {
    final self = this;
    if (self is SessionChannels) {
      return (self as SessionChannels).openPortForward(
        localPort: localPort,
        remoteHost: remoteHost,
        remotePort: remotePort,
      );
    }
    throw const KdError('unsupported', 'Port forwarding is unavailable in this implementation');
  }

  Future<RemotePortStatus> probePort({required String host, required int port}) {
    final self = this;
    if (self is SessionChannels) return (self as SessionChannels).probePort(host: host, port: port);
    throw const KdError('unsupported', 'Port forwarding is unavailable in this implementation');
  }
}
