import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/remote_app/remote_app_controller.dart';
import 'package:kubedesk_mobile/features/session/remote_surface.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/harness.dart';
import '../../support/workspace_page.dart' show key, ms, settle;
import '_support.dart';

Future<AppSession> _pump(
  WidgetTester tester, {
  AppSession? session,
  Size size = kPhone,
}) async {
  skipSessionCoach();
  addTearDown(resetSessionCoach);
  final shown = session ?? AppSession();
  await pumpMobileApp(
    tester,
    SessionPage(session: shown),
    size: size,
    settle: false,
  );
  await settle(tester);
  return shown;
}

Future<void> _openList(WidgetTester tester) async {
  await tester.tap(key('toolbar-apps'));
  await settle(tester);
}

/// Taps a row of the list.
Future<void> _choose(WidgetTester tester, String row) async {
  await tester.ensureVisible(key(row));
  await tester.pump(ms(50));
  await tester.tap(key(row));
  await settle(tester);
}

Future<void> _openApp(WidgetTester tester, [int id = 1]) async {
  await _openList(tester);
  await _choose(tester, 'remote-app-$id');
}

Rect _picture(WidgetTester tester) => tester.getRect(find.byType(RemoteSurface));

void main() {
  testWidgets('an application fills the phone above the toolbar, without bars', (tester) async {
    final s = await _pump(tester);
    expect(s.showsApp, isFalse);
    await _openApp(tester);

    expect(s.showsApp, isTrue);
    expect(s.shown.name, 'Safari');
    final picture = _picture(tester);
    expect(picture.width, kPhone.width);
    expect(picture.bottom, lessThanOrEqualTo(tester.getRect(key('toolbar-apps')).top + 1));
    expect(s.shown.width / s.shown.height, closeTo(picture.width / picture.height, 0.005));
    expect(s.appViewFocusedDisplay, s.shown.id, reason: 'keys go to the application');
  });

  testWidgets('says what is being opened until it is there', (tester) async {
    final s = await _pump(tester);
    s.hold = Completer();
    await _openApp(tester);
    expect(find.text('Opening Safari…'), findsOneWidget);
    s.hold!.complete();
    await settle(tester);
    expect(find.text('Opening Safari…'), findsNothing);
    expect(s.showsApp, isTrue);
  });

  testWidgets('the screen follows the phone when it turns, once', (tester) async {
    final s = await _pump(tester);
    await _openApp(tester);
    expect(s.sizes, hasLength(1));
    final screen = s.shown.id;

    tester.view.physicalSize = const Size(700, 390) * 3;
    await tester.pump(ms(100));
    tester.view.physicalSize = kPhoneLandscape * 3;
    await tester.pump();
    await tester.pump(RemoteAppController.settle);
    await settle(tester);
    expect(s.sizes, hasLength(2));
    final picture = _picture(tester);
    expect(s.shown.width, greaterThan(s.shown.height));
    expect(s.shown.width / s.shown.height, closeTo(picture.width / picture.height, 0.01));
    expect(s.shown.id, screen, reason: 'the screen changed its size and was not built anew');
  });

  testWidgets('turns during a change of the size wait for it, and only the last one counts', (
    tester,
  ) async {
    final s = await _pump(tester);
    await _openApp(tester);
    final change = s.holdResize = Completer();
    Future<void> turn(Size size) async {
      tester.view.physicalSize = size * 3;
      await tester.pump();
      await tester.pump(RemoteAppController.settle * 2);
    }

    await turn(kPhoneLandscape);
    expect(s.sizes, hasLength(2));
    await turn(kPhone);
    await turn(const Size(844, 420));
    expect(s.sizes, hasLength(2), reason: 'the other computer is still at the first one');

    s.holdResize = null;
    change.complete();
    await tester.pump();
    await tester.pump(RemoteAppController.settle - ms(20));
    expect(s.sizes, hasLength(2), reason: 'the other computer needs a pause between two');
    await tester.pump(ms(40));
    await settle(tester);
    expect(s.sizes, hasLength(3));
    final picture = _picture(tester);
    expect(s.shown.width / s.shown.height, closeTo(picture.width / picture.height, 0.01));
  });

  testWidgets('the keyboard moves the picture to the text cursor and changes no size', (
    tester,
  ) async {
    final s = await _pump(tester);
    await _openApp(tester);
    final before = _picture(tester);
    s.moveCaret(Offset(200, s.shown.height - 60));

    await tester.tap(find.byIcon(Icons.keyboard_outlined));
    tester.view.viewInsets = const FakeViewPadding(bottom: 320 * 3);
    await tester.pump();
    await tester.pump(RemoteAppController.settle * 2);
    await settle(tester);

    expect(_picture(tester), before, reason: 'the picture goes on under the keyboard');
    expect(s.sizes, hasLength(1));
    final view = tester.widget<RemoteSurface>(find.byType(RemoteSurface)).view;
    double caretY() => before.top + view.toView(s.caret.value!.rect.center).dy;
    double controls() => tester.getRect(key('toolbar-apps')).top;
    expect(controls(), lessThan(kPhone.height - 320));
    expect(caretY(), lessThan(controls()));

    // Typing goes on further up: the picture follows.
    s.moveCaret(const Offset(200, 40));
    await settle(tester);
    expect(caretY(), greaterThan(before.top));

    tester.view.viewInsets = FakeViewPadding.zero;
    await settle(tester);
    expect(view.isAdjusted, isFalse);
    expect(s.sizes, hasLength(1));
  });

  testWidgets('switches between the windows of the application', (tester) async {
    final s = await _pump(tester);
    await _openApp(tester);
    await _openList(tester);
    expect(find.text('Release notes'), findsOneWidget);
    await _choose(tester, 'remote-app-window-12');
    expect((await s.listAppViewChoices(1)).windows.first.windowId, 12);
    expect(s.showsApp, isTrue);

    await _openList(tester);
    await _choose(tester, 'remote-app-new-window');
    expect((await s.listAppViewChoices(1)).windows, hasLength(3));
  });

  testWidgets('switches to another application', (tester) async {
    final s = await _pump(tester);
    await _openApp(tester);
    await _openList(tester);
    expect(key('remote-app-1'), findsNothing, reason: 'it is on the phone already');
    await _choose(tester, 'remote-app-3');
    expect(s.shown.name, 'Notes');
    expect(find.textContaining('ended'), findsNothing);
  });

  testWidgets('goes back to the desktop from the list and with the back button', (tester) async {
    final s = await _pump(tester);
    await _openApp(tester);
    await _openList(tester);
    await _choose(tester, 'remote-app-leave');
    expect(s.showsApp, isFalse);
    expect(s.appViewState.endReason, AppViewEndReason.requested);
    expect(s.appViewFocusedDisplay, isNull);

    await _openApp(tester);
    expect(s.showsApp, isTrue);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(s.showsApp, isFalse);
    expect(find.byType(SessionPage), findsOneWidget);
  });

  testWidgets('quits the application after asking', (tester) async {
    final s = await _pump(tester);
    await _openApp(tester);
    await _openList(tester);
    await _choose(tester, 'remote-app-quit');
    expect(s.showsApp, isTrue);
    await tester.tap(key('remote-app-confirm'));
    await settle(tester);
    expect(s.appViewWindowLog, ['quitApplication 0']);
    expect(s.showsApp, isFalse);
    expect(find.text('Safari has quit on the other computer'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('finds applications by pinyin and lists the last used ones first', (tester) async {
    final s = await _pump(tester);
    await _openList(tester);
    expect(find.text('Recently used'), findsNothing);
    await tester.enterText(key('remote-apps-search'), 'wx');
    await settle(tester);
    expect(key('remote-app-1'), findsNothing);
    await _choose(tester, 'remote-app-2');
    expect(s.shown.name, '微信');

    await s.endAppView();
    await settle(tester);
    await _openList(tester);
    expect(find.text('Recently used'), findsOneWidget);
    expect(
      tester.getTopLeft(key('remote-app-2')).dy,
      lessThan(tester.getTopLeft(key('remote-app-1')).dy),
    );
  });

  testWidgets('an application that cannot be started takes no tap', (tester) async {
    final s = await _pump(tester);
    await _openList(tester);
    await _choose(tester, 'remote-app-4');
    expect(key('remote-app-4'), findsOneWidget);
    expect(s.sizes, isEmpty);
  });

  testWidgets('names who has the application screen now', (tester) async {
    final s = await _pump(tester, session: AppSession(occupantName: 'Robin'));
    await _openList(tester);
    expect(find.text('Robin is using a remote app'), findsOneWidget);
    await _choose(tester, 'remote-app-1');
    expect(s.sizes, isEmpty);

    s.simulateAppViewOccupancy(null);
    await settle(tester);
    expect(key('remote-apps-occupied'), findsNothing);
    await _choose(tester, 'remote-app-1');
    expect(s.showsApp, isTrue);
  });

  testWidgets('says why it ended or could not start', (tester) async {
    final s = await _pump(tester);
    await _openApp(tester);
    s.simulateAppViewEnd(AppViewEndReason.hostEnded);
    await settle(tester);
    expect(find.text('The other computer ended the remote app'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('names the reason when the screen could not follow the phone', (tester) async {
    final s = await _pump(tester);
    await _openApp(tester);
    s.resizeFailure = 'app_view_creation_failed';
    tester.view.physicalSize = kPhoneLandscape * 3;
    await tester.pump();
    await tester.pump(RemoteAppController.settle);
    await settle(tester);
    expect(s.showsApp, isFalse, reason: 'back at the desktop');
    expect(
      find.text(
        'The remote app ended: the other computer could not create the screen; '
        'KubeDesk may need a restart there',
      ),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('a failed start leaves the desktop and says why', (tester) async {
    final s = await _pump(tester, session: AppSession(failureCode: 'app_view_no_window'));
    await _openApp(tester);
    expect(s.showsApp, isFalse);
    expect(
      find.text('Safari could not be opened: the app did not open a window in time'),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('a missing permission is explained in place of the list', (tester) async {
    await _pump(tester, session: AppSession(failureCode: 'app_view_accessibility_denied'));
    await _openList(tester);
    expect(find.text('Apps cannot be opened now'), findsOneWidget);
    expect(find.textContaining('Accessibility permission'), findsOneWidget);
  });

  for (final size in [kSmallPhone, kPhoneLandscape]) {
    testWidgets('fits ${size.width.toInt()} x ${size.height.toInt()}', (tester) async {
      final s = await _pump(tester, size: size);
      await _openApp(tester);
      expect(s.showsApp, isTrue);
      await _openList(tester);
      expect(tester.takeException(), isNull);
    });
  }

  test('the last used applications are kept for each device', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await MobilePrefs.load();
    for (final app in ['a', 'b', 'c', 'a']) {
      await prefs.rememberApp('MAC-1', app);
    }
    final again = await MobilePrefs.load();
    expect(again.recentAppsOf('mac-1'), ['a', 'c', 'b']);
    expect(again.recentAppsOf('mac-2'), isEmpty);
  });
}
