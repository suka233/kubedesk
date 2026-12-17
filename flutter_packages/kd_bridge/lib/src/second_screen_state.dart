import 'dart:async';

import 'api/cast.dart';
import 'api/second_screen.dart';
import 'api/session.dart';
import 'cast_state.dart';

class SecondScreenState {
  SecondScreenState({
    required this.id,
    required this.role,
    required this.peerId,
    required this.peerName,
    required this.side,
    required this.setSide,
    required this.stop,
    this.updateScreen,
    this.pinWindow,
    this.unpinWindow,
  });

  final String id;
  final SecondScreenRole role;
  String peerId;
  String peerName;
  SecondScreenSide side;
  int width = 0;
  int height = 0;
  double scale = 1;
  int? refreshHz;
  int? physicalDisplay;
  String? reason;
  String? approvalSas;
  RemoteSession? viewer;
  SecondScreenPhase phase = SecondScreenPhase.connecting;
  final Future<void> Function(SecondScreenSide) setSide;
  final Future<void> Function() stop;
  final Future<void> Function(CastScreen?, ({double x, double y})?)? updateScreen;
  final Future<void> Function(String)? pinWindow;
  final Future<void> Function()? unpinWindow;
  final _phases = StreamController<SecondScreenPhase>.broadcast();

  SecondScreenSession snapshot() => SecondScreenSession(
    id: id,
    role: role,
    peerId: peerId,
    peerName: peerName,
    side: side,
    pixelWidth: width,
    pixelHeight: height,
    scale: scale,
    refreshHz: refreshHz,
    phase: castSnapshots(() => phase, _phases.stream),
    currentPhase: phase,
    endReason: reason,
    sas: phase == SecondScreenPhase.waitingApproval ? approvalSas : null,
    physicalDisplayId: physicalDisplay,
    session: viewer,
    setSide: setSide,
    stop: stop,
    updateScreen: updateScreen,
    pinWindow: pinWindow,
    unpinWindow: unpinWindow,
  );

  void transition(SecondScreenPhase value, {String? reason}) {
    if (phase == value || phase == SecondScreenPhase.ended) return;
    this.reason = reason;
    if (value != SecondScreenPhase.waitingApproval) approvalSas = null;
    phase = value;
    _phases.add(value);
    if (value == SecondScreenPhase.ended) unawaited(_phases.close());
  }
}
