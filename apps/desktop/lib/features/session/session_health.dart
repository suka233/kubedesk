import 'package:kd_bridge/kd_bridge.dart';

import 'session_streams.dart';

/// Live link and remote-input health of one session, for sessions that
/// report them (see [RemoteSessionHealth.health]).
class SessionHealthLive {
  SessionHealthLive(SessionHealth health)
    : link = StreamValue(health.linkStatusChanges, health.linkStatus),
      hostInput = StreamValue(health.hostInputStatusChanges, health.hostInputStatus);

  final StreamValue<LinkStatus> link;
  final StreamValue<HostInputStatus> hostInput;

  void dispose() {
    link.dispose();
    hostInput.dispose();
  }
}
