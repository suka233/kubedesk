import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/gesture_help.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/settings/settings_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/harness.dart';

Duration ms(int v) => Duration(milliseconds: v);

const _touchpadHint = 'Slide to move the cursor, tap to click';
const _directHint = 'Tap to click where you touch';

/// One run of the app: the preferences are read from what the earlier runs left,
/// and a session page opens.
Future<MobilePrefs> _run(WidgetTester tester, {TouchMode? mode}) async {
  final prefs = await MobilePrefs.load();
  if (mode != null) await prefs.setTouchMode(mode);
  final session = MockRemoteSession(
    options: const MockOptions.test(platform: DevicePlatform.android),
    sessionId: 's1',
    peerId: 'office-pc',
    peerName: 'Office PC',
  );
  await pumpMobileApp(tester, SessionPage(session: session), prefs: prefs);
  return prefs;
}

/// The phone is turned off, or the app is closed: nothing is kept but the stored values.
Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(ms(300));
}

void main() {
  setUp(() {
    resetSessionCoach();
    SharedPreferences.setMockInitialValues({});
  });

  group('the hint on how the touch mode works', () {
    testWidgets('comes up the first time only, whether or not it was dismissed', (tester) async {
      await _run(tester);
      expect(find.textContaining(_touchpadHint), findsOneWidget);
      // The app is closed without tapping "Got it".
      await _close(tester);

      await _run(tester);
      expect(find.textContaining(_touchpadHint), findsNothing);
      expect(find.text('Got it'), findsNothing);
      await _close(tester);

      await _run(tester);
      expect(find.text('Got it'), findsNothing);
    });

    testWidgets('is remembered in the stored preferences', (tester) async {
      await _run(tester);
      await tester.tap(find.text('Got it'));
      await tester.pump(ms(300));
      await _close(tester);
      final stored = await SharedPreferences.getInstance();
      expect(stored.getStringList('kd.coachSeen'), ['touchpad']);
    });

    testWidgets('is that of the mode in use, and the other mode has its own first time', (
      tester,
    ) async {
      await _run(tester);
      expect(find.textContaining(_touchpadHint), findsOneWidget);
      await _close(tester);

      // Another day, the other mode.
      await _run(tester, mode: TouchMode.direct);
      expect(find.textContaining(_directHint), findsOneWidget);
      expect(find.textContaining(_touchpadHint), findsNothing);
      await _close(tester);

      await _run(tester);
      expect(find.text('Got it'), findsNothing);
      await _close(tester);
      await _run(tester, mode: TouchMode.touchpad);
      expect(find.text('Got it'), findsNothing);
    });

    testWidgets('a mode chosen in the session brings its hint once, and takes the old one away', (
      tester,
    ) async {
      final prefs = await _run(tester);
      expect(find.textContaining(_touchpadHint), findsOneWidget);

      await prefs.setTouchMode(TouchMode.direct);
      await tester.pump(ms(300));
      expect(find.textContaining(_directHint), findsOneWidget);
      expect(find.textContaining(_touchpadHint), findsNothing);
      expect(find.text('Touch gestures have changed'), findsNothing);

      // Back to the first one: it was seen, and says nothing of the mode left.
      await prefs.setTouchMode(TouchMode.touchpad);
      await tester.pump(ms(300));
      expect(find.text('Got it'), findsNothing);
      await prefs.setTouchMode(TouchMode.direct);
      await tester.pump(ms(300));
      expect(find.text('Got it'), findsNothing);
      expect(prefs.coachSeen(TouchMode.touchpad), isTrue);
      expect(prefs.coachSeen(TouchMode.direct), isTrue);
    });

    testWidgets('can be dismissed, and "All gestures" opens the list with that mode first', (
      tester,
    ) async {
      await _run(tester, mode: TouchMode.direct);
      await tester.tap(find.text('All gestures'));
      await tester.pumpAndSettle();
      expect(find.text('Touch gestures'), findsOneWidget);
      expect(find.textContaining(_directHint), findsNothing, reason: 'the hint went away');
      expect(find.text('Direct tap'), findsOneWidget);
      expect(find.text('Left click where you touch'), findsOneWidget);
    });

    testWidgets('a phone that showed the old hint does not show the touchpad one again', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'kd.gestureNoticeSeen': true});
      await _run(tester);
      expect(find.text('Got it'), findsNothing);
      await _close(tester);
      // The direct mode never had a hint of its own.
      await _run(tester, mode: TouchMode.direct);
      expect(find.textContaining(_directHint), findsOneWidget);
    });
  });

  group('the gesture guide', () {
    testWidgets('is in the touch mode picker of the session, at any time', (tester) async {
      skipSessionCoach();
      await _run(tester);
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.byTooltip('Touch mode: Touchpad mode. Tap to change.'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('touch-mode-guide')), findsOneWidget);
        expect(find.text('Gesture guide'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('touch-mode-guide')));
        await tester.pumpAndSettle();
        expect(find.text('Touch gestures'), findsOneWidget);
        expect(find.text('Left click at the cursor'), findsOneWidget);
        // Close the guide, then the picker.
        await tester.tapAt(const Offset(195, 20));
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(195, 20));
        await tester.pumpAndSettle();
        expect(find.text('Touch gestures'), findsNothing);
      }
    });

    testWidgets('is in the settings, next to the modes', (tester) async {
      final prefs = MobilePrefs();
      await pumpMobileApp(tester, const SettingsPage(), size: const Size(390, 2400), prefs: prefs);
      await tester.tap(find.byKey(const ValueKey('touch-mode-guide')));
      await tester.pumpAndSettle();
      expect(find.text('Touch gestures'), findsOneWidget);
      expect(find.text('Double click where you touch'), findsOneWidget);
    });

    testWidgets('puts the mode in use first and says what each gesture does there', (
      tester,
    ) async {
      await pumpMobileApp(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showGestureHelp(context, first: TouchMode.direct),
            child: const Text('open'),
          ),
        ),
        size: const Size(390, 3000),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final direct = tester.getTopLeft(find.text('Direct tap')).dy;
      final touchpad = tester.getTopLeft(find.text('Touchpad mode')).dy;
      expect(direct, lessThan(touchpad));
      // What one finger does in the direct mode: it moves the picture, nothing drags.
      expect(find.text('Move the picture'), findsOneWidget);
      expect(find.text('Double click where you touch'), findsOneWidget);
      expect(find.textContaining('Drag from'), findsNothing);
    });
  });
}
