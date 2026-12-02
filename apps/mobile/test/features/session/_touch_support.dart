import 'dart:ui';

import 'package:kd_bridge/kd_bridge.dart' show MomentumPhase, MouseButton, ScrollPhase;
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/features/session/view_controller.dart';

/// Records what the engine sends, one short line per call.
class RecordingSink implements MouseSink {
  final List<String> log = [];

  String _n(double v) => (v + 0.0).toStringAsFixed(v == v.roundToDouble() ? 0 : 1);

  /// Sum of all wheel calls; two fingers move one event at a time, so the
  /// single steps depend on the order of events and only the sum is stable.
  Offset get wheelTotal {
    var x = 0.0;
    var y = 0.0;
    for (final l in log.where((l) => l.startsWith('wheel'))) {
      final parts = l.substring(6).split(',');
      x += double.parse(parts[0]);
      y += double.parse(parts[1]);
    }
    return Offset(x, y);
  }

  @override
  void moveTo(Offset remote) => log.add('move ${_n(remote.dx)},${_n(remote.dy)}');

  @override
  void button(MouseButton button, bool down) => log.add('${button.name} ${down ? 'down' : 'up'}');

  @override
  void wheel(double dx, double dy) => log.add('wheel ${_n(dx)},${_n(dy)}');

  @override
  void scroll(double dx, double dy, {ScrollPhase? phase, MomentumPhase? momentum}) => log.add(
    'scroll ${_n(dx)},${_n(dy)} '
    '${phase != null ? phase.name : (momentum != null ? 'glide-${momentum.name}' : 'plain')}',
  );

  void clear() => log.clear();
}

/// A 400 x 400 viewport showing an 800 x 800 display: 0.5 view pixels per
/// remote pixel, so numbers stay round.
RemoteViewController newView({Size viewport = const Size(400, 400)}) =>
    RemoteViewController()..configure(viewport: viewport, remote: const Size(800, 800));

/// Plain gains: no acceleration, one remote pixel per finger pixel at scale 1.
const plain = TouchConfig(gain: 1, acceleration: 0);
