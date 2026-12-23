import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_link_watch.dart';

class _Samples extends ChangeNotifier implements ValueListenable<SessionStats> {
  SessionStats _value = const SessionStats();

  @override
  SessionStats get value => _value;

  /// The session reports [rtt] so many times (also where nothing changed).
  void add(int rtt, [int times = 1]) {
    for (var i = 0; i < times; i++) {
      _value = SessionStats(rttMs: rtt);
      notifyListeners();
    }
  }
}

void main() {
  late ValueNotifier<SessionState> state;
  late ValueNotifier<LinkStatus> link;
  late _Samples stats;
  late AppWindowLinkWatch watch;
  late List<AppIslandLink> heard;

  setUp(() {
    state = ValueNotifier(const SessionState(SessionStateKind.connected));
    link = ValueNotifier(LinkStatus.good);
    stats = _Samples();
    heard = [];
    watch = AppWindowLinkWatch(state: state, stats: stats, link: link);
    watch.addListener(() => heard.add(watch.value));
  });
  tearDown(() => watch.dispose());

  test('a delay that is long for a few seconds is a poor connection, a spike is not', () {
    expect(watch.value, AppIslandLink.good);
    stats
      ..add(400, kAppWindowPoorSamples - 1)
      ..add(40)
      ..add(400, kAppWindowPoorSamples - 1);
    expect(heard, isEmpty);
    stats.add(150);
    expect(watch.value, AppIslandLink.poor);
  });

  test('a delay about at the limit does not make it go back and forth', () {
    stats.add(160, kAppWindowPoorSamples);
    expect(heard, [AppIslandLink.poor]);
    for (var i = 0; i < 40; i++) {
      stats.add(i.isEven ? 140 : 155);
    }
    stats
      ..add(130, 40)
      ..add(60, kAppWindowGoodSamples - 1)
      ..add(125);
    expect(heard, [AppIslandLink.poor]);
    stats.add(60, kAppWindowGoodSamples);
    expect(heard, [AppIslandLink.poor, AppIslandLink.good]);
  });

  test('a link that stalls is poor at once, then reconnects, and is good again', () {
    link.value = const LinkStatus(LinkHealth.stalled);
    link.value = const LinkStatus(LinkHealth.reconnecting, attempt: 1);
    link.value = const LinkStatus(LinkHealth.reconnecting, attempt: 2);
    link.value = LinkStatus.good;
    expect(heard, [AppIslandLink.poor, AppIslandLink.reconnecting, AppIslandLink.good]);
  });

  test('a session that is over comes before what the link was last', () {
    link.value = const LinkStatus(LinkHealth.reconnecting, attempt: 3);
    state.value = const SessionState(SessionStateKind.closed, closeReason: 'timeout');
    expect(watch.value, AppIslandLink.lost);
  });

  test('a session that connects again is reconnecting', () {
    state.value = const SessionState(SessionStateKind.connecting);
    expect(watch.value, AppIslandLink.reconnecting);
  });

  test('a session that does not report the health of its link is judged by the delay', () {
    final plain = AppWindowLinkWatch(state: state, stats: stats);
    addTearDown(plain.dispose);
    expect(plain.value, AppIslandLink.good);
    stats.add(300, kAppWindowPoorSamples);
    expect(plain.value, AppIslandLink.poor);
  });
}
