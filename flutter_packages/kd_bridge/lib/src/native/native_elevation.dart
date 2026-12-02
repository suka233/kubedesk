import 'dart:async';
import 'dart:convert';

import '../api/elevation.dart';

/// Latest elevation state from a native session or from the host actor.
class NativeElevation {
  final changes = StreamController<ElevationState>.broadcast();
  var state = const ElevationState(ElevationPhase.unavailable);

  void receive(String payload) => update(jsonDecode(payload) as Map<String, dynamic>);

  void update(Map<String, dynamic> value) {
    if (changes.isClosed) return;
    final phase = switch (value['phase']) {
      'available' => ElevationPhase.available,
      'waiting_approval' => ElevationPhase.waitingApproval,
      'rejected' => ElevationPhase.rejected,
      'elevating' => ElevationPhase.elevating,
      'reconnecting' => ElevationPhase.reconnecting,
      'administrator' => ElevationPhase.administrator,
      'failed' => ElevationPhase.failed,
      _ => ElevationPhase.unavailable,
    };
    final id = value['request_id'] as String?;
    state = ElevationState(
      phase,
      portable: value['portable'] as bool? ?? phase != ElevationPhase.unavailable,
      reason: value['reason'] as String?,
      request: id == null
          ? null
          : ElevationRequest(
              id: id,
              peerId: value['peer_id'] as String,
              peerName: value['peer_name'] as String,
              fingerprint: value['fingerprint'] as String,
              expiresAt: DateTime.now().add(
                Duration(seconds: value['remaining_seconds'] as int),
              ),
            ),
    );
    changes.add(state);
  }
}
