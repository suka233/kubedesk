import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_bridge/src/native/native_app_view_activity.dart';

const size = MatchWindowSize(
  width: 1280,
  height: 800,
  hiDpi: false,
  maxWidth: 1920,
  maxHeight: 1080,
);

MockRemoteSession mac() => MockRemoteSession(
  options: const MockOptions.test(
    remoteVirtualDisplays: true,
    appView: MockAppViewOptions(initialWindows: []),
  ),
  sessionId: 'activity',
  peerId: 'example',
  peerName: 'Example Mac',
  peerPlatform: DevicePlatform.macos,
);

String notification({
  String app = 'TestWindows',
  String title = 'TestWindows notification',
  String body = 'A local notification from the test window.',
  int at = 1800000000000,
  int sequence = 1,
}) => jsonEncode({
  'app_name': app,
  'title': title,
  'body': body,
  'timestamp_ms': at,
  'sequence': sequence,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the JSON the native session speaks', () {
    test('takes a notification the way the host sends it', () async {
      final activity = NativeAppViewActivity();
      final seen = <AppViewNotification>[];
      activity.notifications.listen(seen.add);
      activity.receiveNotification(notification());
      await pumpEventQueue();
      final one = seen.single;
      expect(one.appName, 'TestWindows');
      expect(one.title, 'TestWindows notification');
      expect(one.body, 'A local notification from the test window.');
      expect(one.timestampMs, 1800000000000);
      expect(one.sequence, 1);
    });

    test('a title or a body may be empty on its own, and both empty is nothing', () async {
      final activity = NativeAppViewActivity();
      final seen = <AppViewNotification>[];
      activity.notifications.listen(seen.add);
      activity.receiveNotification(notification(title: '', sequence: 1));
      activity.receiveNotification(notification(body: '', sequence: 2));
      activity.receiveNotification(notification(title: '  ', body: '', sequence: 3));
      await pumpEventQueue();
      expect(seen.map((n) => n.sequence), [1, 2]);
    });

    test('text that is not a notification is dropped', () async {
      final activity = NativeAppViewActivity();
      final seen = <AppViewNotification>[];
      activity.notifications.listen(seen.add);
      activity.receiveNotification('not json');
      activity.receiveNotification('[1]');
      await pumpEventQueue();
      expect(seen, isEmpty);
    });

    test('the badge is the text, and an empty one clears it', () async {
      final activity = NativeAppViewActivity();
      final seen = <String?>[];
      activity.badgeChanges.listen(seen.add);
      activity.receiveBadge('{"text":"7"}');
      expect(activity.badge, '7');
      activity.receiveBadge('{"text":"7"}');
      activity.receiveBadge('{"text":""}');
      expect(activity.badge, isNull);
      await pumpEventQueue();
      expect(seen, ['7', null]);
    });

    test('a reset clears the badge, once', () async {
      final activity = NativeAppViewActivity();
      final seen = <String?>[];
      activity.badgeChanges.listen(seen.add);
      activity.receiveBadge('{"text":"12"}');
      activity
        ..reset()
        ..reset();
      await pumpEventQueue();
      expect(seen, ['12', null]);
    });
  });

  group('the mock host', () {
    test('sends notifications with a sequence that counts up', () async {
      final session = mac();
      await session.startAppView(1, size);
      final seen = <AppViewNotification>[];
      session.appViewNotifications.listen(seen.add);
      session
        ..simulateAppViewNotification(title: 'Anna', body: 'Lunch?')
        ..simulateAppViewNotification(title: 'Ben');
      await pumpEventQueue();
      expect(seen.map((n) => (n.title, n.body, n.sequence)), [
        ('Anna', 'Lunch?', 1),
        ('Ben', '', 2),
      ]);
      expect(seen.first.appName, 'Safari');
      await session.close();
    });

    test('changes and clears the badge, and tells only what changed', () async {
      final session = mac();
      await session.startAppView(1, size);
      final seen = <String?>[];
      session.appViewBadgeChanges.listen(seen.add);
      session
        ..simulateAppViewBadge('3')
        ..simulateAppViewBadge('3')
        ..simulateAppViewBadge('')
        ..simulateAppViewBadge(null);
      await pumpEventQueue();
      expect(seen, ['3', null]);
      expect(session.appViewBadge, isNull);
      await session.close();
    });

    test('says nothing while no application is up, and the badge goes with the app', () async {
      final session = mac();
      final notifications = <AppViewNotification>[];
      final badges = <String?>[];
      session.appViewNotifications.listen(notifications.add);
      session.appViewBadgeChanges.listen(badges.add);
      session
        ..simulateAppViewNotification(title: 'Early')
        ..simulateAppViewBadge('9');
      expect(session.appViewBadge, isNull);
      await session.startAppView(1, size);
      session.simulateAppViewBadge('9');
      expect(session.appViewBadge, '9');
      await session.endAppView();
      expect(session.appViewBadge, isNull);
      await pumpEventQueue();
      expect(notifications, isEmpty);
      expect(badges, ['9', null]);
      await session.close();
    });

    test('is found through the session', () {
      final session = mac();
      expect(session.appViewActivityAccess, same(session));
    });
  });
}
