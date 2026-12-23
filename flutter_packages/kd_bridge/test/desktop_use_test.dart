import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  late MockSessionCollaboration room;
  late Duration now;
  late DesktopUseNotice notice;
  late int other;

  setUp(() {
    now = Duration.zero;
    room = MockSessionCollaboration(viewerName: 'Phone');
    addTearDown(room.dispose);
    other = room.simulateJoin('Workstation');
    notice = DesktopUseNotice(() => now);
  });

  void update({bool matched = false}) => notice.update(room.state, matched: matched);

  test('names who uses the desktop, and stays until that ends', () {
    room.simulateDisconnectPermission(true);
    update();
    expect(notice.open, isFalse);
    now = const Duration(seconds: 1);
    room.simulateUse(other, remoteApps: ['Browser'], matchingWindow: true);
    update();
    expect(notice.open, isTrue);
    expect(notice.canTakeOver, isTrue);
    expect(notice.people.map((p) => p.id), [other]);
    now = const Duration(minutes: 1);
    update();
    expect(notice.open, isTrue);
    room.simulateLeave(other);
    update();
    expect(notice.open, isFalse);
  });

  test('does not come back once answered', () {
    room.simulateDisconnectPermission(true);
    room.simulateUse(other, matchingWindow: true);
    update();
    notice.dismiss();
    update();
    expect(notice.open, isFalse);
  });

  test('says nothing about use that begins later', () {
    room.simulateDisconnectPermission(true);
    update();
    now = const Duration(seconds: 6);
    room.simulateUse(other, matchingWindow: true);
    update();
    expect(notice.open, isFalse);
  });

  test('without the right to disconnect only a matched desktop is known', () {
    room.simulateDisconnectPermission(false);
    update();
    expect(notice.open, isFalse);
    update(matched: true);
    expect(notice.open, isTrue);
    expect(notice.canTakeOver, isFalse);
    expect(notice.people.map((p) => p.id), [other]);
    // With several others nobody can tell which of them it is.
    room.simulateJoin('Laptop');
    update(matched: true);
    expect(notice.open, isTrue);
    expect(notice.people, isEmpty);
  });

  test('a host without the ability changes nothing', () {
    update(matched: true);
    expect(notice.open, isFalse);
  });
}
