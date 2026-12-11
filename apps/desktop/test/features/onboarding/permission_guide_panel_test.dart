import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/brand.dart';
import 'package:kubedesk_desktop/features/onboarding/mac_permission_guide.dart';
import 'package:kubedesk_desktop/features/onboarding/permission_guide_panel.dart';
import 'package:kubedesk_desktop/features/onboarding/permission_guide_stage.dart';

import '_harness.dart';
import '_native_guide.dart';

const _channel = MethodChannel('kubedesk/permission-guide');

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  late List<Object?> rects;
  late List<Map<Object?, Object?>> reports;

  setUp(() {
    rects = [];
    reports = [];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'setDragRect') {
        final args = call.arguments as Map<Object?, Object?>;
        rects.add(args['rect']);
        reports.add(args);
      }
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(_channel, null));

  /// Shows the panel at the size of the native one. Later phases are sent through the
  /// returned notifier, which keeps the app (and its theme) in place like the real panel does.
  Future<ValueNotifier<PermissionGuideUpdate>> pumpPanel(
    WidgetTester tester,
    PermissionGuideUpdate update, {
    Brightness brightness = Brightness.light,
    Locale locale = const Locale('en'),
    bool reducedMotion = false,
    double textScale = 1,
  }) async {
    setTestSize(tester, PermissionGuidePanel.size);
    final notifier = ValueNotifier(update);
    addTearDown(notifier.dispose);
    await tester.pumpWidget(
      harness(
        Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(disableAnimations: reducedMotion, textScaler: TextScaler.linear(textScale)),
            child: ValueListenableBuilder(
              valueListenable: notifier,
              builder: (context, update, _) => PermissionGuidePanel(update: update),
            ),
          ),
        ),
        brightness: brightness,
        locale: locale,
      ),
    );
    await tester.pump();
    return notifier;
  }

  group('content of each phase', () {
    testWidgets('waiting for System Settings', (tester) async {
      await pumpPanel(tester, guideUpdate(PermissionGuidePhase.waitingForSettings));
      expect(find.text('Screen recording'), findsOneWidget);
      expect(find.text('Opening System Settings…'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(rects.single, isNull);
    });

    testWidgets('drag the icon into the list', (tester) async {
      await pumpPanel(tester, guideUpdate(PermissionGuidePhase.dragIntoList));
      expect(find.text('Screen recording'), findsOneWidget);
      expect(find.text('Drag ${Brand.productName} into the list'), findsOneWidget);
      expect(find.text('Already listed? Just turn it on.'), findsOneWidget);
      expect(find.byType(PermissionGuideStage), findsOneWidget);
      expect(
        tester.widget<PermissionGuideStage>(find.byType(PermissionGuideStage)).mode,
        PermissionGuideStageMode.drag,
      );
    });

    testWidgets('turn on the switch, with the drag entry kept', (tester) async {
      await pumpPanel(
        tester,
        guideUpdate(PermissionGuidePhase.enableToggle, permission: SystemPermission.accessibility),
      );
      expect(find.text('Accessibility'), findsOneWidget);
      expect(find.text('Turn on ${Brand.productName}'), findsOneWidget);
      expect(find.text('Not in the list? Drag this icon in.'), findsOneWidget);
      expect(
        tester.widget<PermissionGuideStage>(find.byType(PermissionGuideStage)).mode,
        PermissionGuideStageMode.toggle,
      );
    });

    testWidgets('granted', (tester) async {
      await pumpPanel(tester, guideUpdate(PermissionGuidePhase.granted));
      await tester.pumpAndSettle();
      expect(find.text('Screen recording is on'), findsOneWidget);
      expect(find.textContaining('Reopen'), findsNothing);
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    });

    testWidgets('granted but waiting for the app to reopen', (tester) async {
      await pumpPanel(tester, guideUpdate(PermissionGuidePhase.granted, restartPending: true));
      await tester.pumpAndSettle();
      expect(find.text('Screen recording is on'), findsOneWidget);
      expect(find.text('Reopen ${Brand.productName} to apply it.'), findsOneWidget);
    });

    testWidgets('needs a reopen', (tester) async {
      await pumpPanel(tester, guideUpdate(PermissionGuidePhase.needsRestart));
      expect(find.text('Reopen to finish'), findsOneWidget);
      expect(
        find.text('Switch back to ${Brand.productName} and choose Reopen app.'),
        findsOneWidget,
      );
    });

    testWidgets('has to be copied to Applications first', (tester) async {
      await pumpPanel(
        tester,
        guideUpdate(
          PermissionGuidePhase.installRequired,
          location: 'mountedVolume',
          canInstall: true,
        ),
      );
      expect(find.text('Move to Applications first'), findsOneWidget);
      expect(
        find.text('Copy ${Brand.productName} to Applications and open it from there.'),
        findsOneWidget,
      );
    });

    testWidgets('a quarantined copy has to be moved in Finder', (tester) async {
      await pumpPanel(
        tester,
        guideUpdate(PermissionGuidePhase.installRequired, location: 'translocated'),
      );
      expect(find.text('Move to Applications first'), findsOneWidget);
      expect(find.text('In Finder, drag the original app into Applications.'), findsOneWidget);
    });

    testWidgets('is empty once the guide is over', (tester) async {
      for (final phase in [
        PermissionGuidePhase.settingsClosed,
        PermissionGuidePhase.failed,
        PermissionGuidePhase.ended,
      ]) {
        await pumpPanel(tester, guideUpdate(phase));
        expect(find.byType(Text), findsNothing, reason: phase.name);
      }
    });

    testWidgets('speaks Chinese and names the agent for its dialog', (tester) async {
      await pumpPanel(
        tester,
        guideUpdate(PermissionGuidePhase.dragIntoList, page: PermissionGuidePage.agentDialog),
        locale: const Locale('zh'),
      );
      expect(find.text('屏幕录制'), findsOneWidget);
      expect(find.text('把 ${Brand.productName} Agent 拖进列表'), findsOneWidget);
      expect(find.text('已在列表里？直接打开开关。'), findsOneWidget);
      await pumpPanel(
        tester,
        guideUpdate(PermissionGuidePhase.granted),
        locale: const Locale('zh'),
      );
      await tester.pumpAndSettle();
      expect(find.text('屏幕录制已开启'), findsOneWidget);
    });
  });

  group('icon slot', () {
    Rect reported(Object? rect) {
      final wire = rect! as Map;
      return Rect.fromLTWH(
        (wire['x'] as num).toDouble(),
        (wire['y'] as num).toDouble(),
        (wire['width'] as num).toDouble(),
        (wire['height'] as num).toDouble(),
      );
    }

    testWidgets('is reported as a square inside the panel while dragging', (tester) async {
      await pumpPanel(tester, guideUpdate(PermissionGuidePhase.dragIntoList));
      final rect = reported(rects.single);
      expect(rect.size, const Size.square(52));
      expect(rect.left, 24);
      expect(rect.top, greaterThan(40));
      expect(PermissionGuidePanel.size.contains(rect.bottomRight), isTrue);
      // The panel leaves the slot empty: nothing is drawn over it but the animation.
      expect(find.byType(Image), findsNothing);
      // The permission in the eyebrow and the button that explains it.
      expect(find.byType(Icon), findsNWidgets(2));
    });

    testWidgets('moves to the small strip while the switch is shown', (tester) async {
      await pumpPanel(tester, guideUpdate(PermissionGuidePhase.enableToggle));
      final rect = reported(rects.single);
      expect(rect.size, const Size.square(PermissionGuidePanel.stripIconSize));
      expect(rect.left, 16);
      expect(PermissionGuidePanel.size.contains(rect.bottomRight), isTrue);
    });

    testWidgets('is reported again when the layout changes, once when it does not', (tester) async {
      final phase = await pumpPanel(tester, guideUpdate(PermissionGuidePhase.dragIntoList));
      await tester.pump();
      await tester.pump();
      expect(rects, hasLength(1));

      phase.value = guideUpdate(PermissionGuidePhase.enableToggle);
      await tester.pump();
      await tester.pump();
      expect(rects, hasLength(2));
      expect(reported(rects.last).size, const Size.square(PermissionGuidePanel.stripIconSize));

      phase.value = guideUpdate(PermissionGuidePhase.granted);
      await tester.pump();
      await tester.pump();
      expect(rects, hasLength(3));
      expect(rects.last, isNull);
    });

    testWidgets('has the same size and left edge in the dark theme and in Chinese', (tester) async {
      await pumpPanel(
        tester,
        guideUpdate(PermissionGuidePhase.dragIntoList),
        brightness: Brightness.dark,
        locale: const Locale('zh'),
      );
      final rect = reported(rects.single);
      expect(rect.size, const Size.square(52));
      expect(rect.left, 24);
    });
  });

  group('why is this needed', () {
    Finder why(String label) => find.widgetWithText(TextButton, label);

    testWidgets('is offered while an icon is to be dragged or a switch to be turned', (
      tester,
    ) async {
      final phase = await pumpPanel(tester, guideUpdate(PermissionGuidePhase.dragIntoList));
      expect(why('What’s this for?'), findsOneWidget);
      phase.value = guideUpdate(PermissionGuidePhase.enableToggle);
      await tester.pump();
      expect(why('What’s this for?'), findsOneWidget);
      for (final other in [
        PermissionGuidePhase.waitingForSettings,
        PermissionGuidePhase.granted,
        PermissionGuidePhase.needsRestart,
        PermissionGuidePhase.installRequired,
      ]) {
        phase.value = guideUpdate(other, location: 'mountedVolume');
        await tester.pump(const Duration(milliseconds: 700));
        expect(find.byType(TextButton), findsNothing, reason: other.name);
      }
    });

    testWidgets('says what Screen recording is for and what is lost without it', (tester) async {
      await pumpPanel(tester, guideUpdate(PermissionGuidePhase.dragIntoList));
      expect(find.text('Lets the other person see your screen.'), findsNothing);
      await tester.tap(why('What’s this for?'));
      await tester.pump();
      expect(find.text('Lets the other person see your screen.'), findsOneWidget);
      expect(
        find.text('Without it, they only see a black screen or your wallpaper.'),
        findsOneWidget,
      );
      // The explanation takes the place of the steps, and its button turns into the way back.
      expect(find.byType(PermissionGuideStage), findsNothing);
      expect(why('What’s this for?'), findsNothing);
      expect(why('Hide'), findsOneWidget);
      // Nothing about the agent for the app itself.
      expect(find.textContaining('background agent'), findsNothing);
    });

    testWidgets('says what Accessibility is for and what is lost without it', (tester) async {
      await pumpPanel(
        tester,
        guideUpdate(PermissionGuidePhase.enableToggle, permission: SystemPermission.accessibility),
      );
      await tester.tap(why('What’s this for?'));
      await tester.pump();
      expect(find.textContaining('use your mouse and keyboard to help you'), findsOneWidget);
      expect(find.text('Without it, they can only watch, not control.'), findsOneWidget);
    });

    testWidgets('says the same in Chinese', (tester) async {
      await pumpPanel(
        tester,
        guideUpdate(PermissionGuidePhase.dragIntoList),
        locale: const Locale('zh'),
      );
      expect(why('为什么需要？'), findsOneWidget);
      await tester.tap(why('为什么需要？'));
      await tester.pump();
      expect(find.text('让对方看到你的屏幕。'), findsOneWidget);
      expect(find.text('不开的话，对方只能看到黑屏或壁纸。'), findsOneWidget);
      expect(why('收起'), findsOneWidget);
    });

    testWidgets('is read by a screen reader as one piece when it appears', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpPanel(tester, guideUpdate(PermissionGuidePhase.dragIntoList));
      await tester.tap(why('What’s this for?'));
      await tester.pump();
      final node = tester.getSemantics(find.text('Lets the other person see your screen.'));
      expect(node.label, contains('Lets the other person see your screen.'));
      expect(node.label, contains('Without it, they only see a black screen or your wallpaper.'));
      expect(node.label, contains('Nobody can connect without your password or your approval.'));
      expect(node.flagsCollection.isLiveRegion, isTrue);
      handle.dispose();
    });

    testWidgets('adds why the background agent asks again, for the agent only', (tester) async {
      await pumpPanel(
        tester,
        guideUpdate(PermissionGuidePhase.dragIntoList, page: PermissionGuidePage.agentDialog),
      );
      await tester.tap(why('What’s this for?'));
      await tester.pump();
      expect(find.textContaining('separate small program'), findsOneWidget);
      expect(find.textContaining('screen is locked'), findsOneWidget);
      // The reassurance is the app's; the agent's note takes its place.
      expect(find.textContaining('Nobody can connect'), findsNothing);
      expect(find.text('Lets the other person see your screen.'), findsOneWidget);
    });

    testWidgets('hides the icon while it is shown and brings it back after', (tester) async {
      await pumpPanel(tester, guideUpdate(PermissionGuidePhase.dragIntoList));
      expect(rects, hasLength(1));
      expect(rects.last, isNotNull);

      await tester.tap(why('What’s this for?'));
      await tester.pump();
      await tester.pump();
      expect(rects, hasLength(2));
      expect(rects.last, isNull);

      await tester.tap(why('Hide'));
      await tester.pump();
      await tester.pump();
      expect(rects, hasLength(3));
      expect(rects.last, isNotNull);
      expect(find.byType(PermissionGuideStage), findsOneWidget);
      expect(why('What’s this for?'), findsOneWidget);
    });

    testWidgets('closes when the step moves on, and stays while the same step repeats', (
      tester,
    ) async {
      final phase = await pumpPanel(tester, guideUpdate(PermissionGuidePhase.dragIntoList));
      await tester.tap(why('What’s this for?'));
      await tester.pump();
      phase.value = guideUpdate(PermissionGuidePhase.dragIntoList, restartPending: true);
      await tester.pump();
      expect(why('Hide'), findsOneWidget);

      phase.value = guideUpdate(PermissionGuidePhase.enableToggle);
      await tester.pump();
      expect(why('What’s this for?'), findsOneWidget);
      expect(find.byType(PermissionGuideStage), findsOneWidget);

      await tester.tap(why('What’s this for?'));
      await tester.pump();
      phase.value = guideUpdate(
        PermissionGuidePhase.enableToggle,
        permission: SystemPermission.accessibility,
      );
      await tester.pump();
      expect(why('What’s this for?'), findsOneWidget);
    });

    testWidgets('fits the longest text in the panel, in both languages and themes', (
      tester,
    ) async {
      final savedName = Brand.productName;
      addTearDown(() => Brand.productName = savedName);
      Brand.productName = 'KubeDesk Development';
      for (final dark in [false, true]) {
        for (final locale in const [Locale('en'), Locale('zh')]) {
          for (final permission in SystemPermission.values) {
            for (final page in PermissionGuidePage.values) {
              await pumpPanel(
                tester,
                guideUpdate(PermissionGuidePhase.dragIntoList, page: page, permission: permission),
                brightness: dark ? Brightness.dark : Brightness.light,
                locale: locale,
              );
              await tester.tap(
                find.widgetWithText(
                  TextButton,
                  locale.languageCode == 'en' ? 'What’s this for?' : '为什么需要？',
                ),
              );
              await tester.pump();
              expect(tester.takeException(), isNull, reason: '$dark $locale $permission $page');
            }
          }
        }
      }
    });
  });

  group('look and spoken names', () {
    testWidgets('fills the panel and draws its outline along the curve of the native corners', (
      tester,
    ) async {
      await pumpPanel(tester, guideUpdate(PermissionGuidePhase.dragIntoList));
      final outline = tester
          .widgetList<DecoratedBox>(find.byType(DecoratedBox))
          .where((box) => box.decoration is ShapeDecoration)
          .single;
      final shape = (outline.decoration as ShapeDecoration).shape as RoundedRectangleBorder;
      expect(shape.borderRadius, BorderRadius.circular(PermissionGuidePanel.cornerRadius));
      expect(outline.position, DecorationPosition.foreground);
      expect(tester.getSize(find.byType(PermissionGuidePanel)), PermissionGuidePanel.size);
    });

    testWidgets('tells a screen reader what the icon is and how to use it', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpPanel(tester, guideUpdate(PermissionGuidePhase.dragIntoList));
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Drag ${Brand.productName} into the list in System Settings'),
        ),
        isNotNull,
      );
      // The native side speaks for the icon itself, in the words that the panel sends along.
      expect(reports.single['label'], 'Drag ${Brand.productName} into the list in System Settings');
      expect(reports.single['help'], 'Drag this icon into the list of apps in System Settings.');
      handle.dispose();
    });

    testWidgets('sends the words in Chinese, and for the agent', (tester) async {
      await pumpPanel(
        tester,
        guideUpdate(PermissionGuidePhase.enableToggle, page: PermissionGuidePage.agentDialog),
        locale: const Locale('zh'),
      );
      expect(reports.single['label'], '拖到系统设置的列表里：${Brand.productName} Agent');
      expect(reports.single['help'], '把这个图标拖进系统设置里的 App 列表。');
    });

    testWidgets('sends no words when the icon is hidden', (tester) async {
      final phase = await pumpPanel(tester, guideUpdate(PermissionGuidePhase.dragIntoList));
      phase.value = guideUpdate(PermissionGuidePhase.granted);
      await tester.pump();
      await tester.pump();
      expect(reports.last, {'viewId': 0, 'rect': null});
    });

    testWidgets('the button that explains announces whether it is open', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpPanel(tester, guideUpdate(PermissionGuidePhase.dragIntoList));
      final button = find.widgetWithText(TextButton, 'What’s this for?');
      expect(
        tester.getSemantics(button),
        matchesSemantics(
          label: 'What’s this for?',
          isButton: true,
          isEnabled: true,
          hasEnabledState: true,
          isFocusable: true,
          hasTapAction: true,
          hasFocusAction: true,
          hasExpandedState: true,
          isExpanded: false,
        ),
      );
      await tester.tap(button);
      await tester.pump();
      expect(
        tester.getSemantics(find.widgetWithText(TextButton, 'Hide')),
        matchesSemantics(
          label: 'Hide',
          isButton: true,
          isEnabled: true,
          hasEnabledState: true,
          isFocusable: true,
          hasTapAction: true,
          hasFocusAction: true,
          hasExpandedState: true,
          isExpanded: true,
        ),
      );
      handle.dispose();
    });
  });

  group('animation', () {
    testWidgets('plays while an icon is to be dragged or a switch to be turned', (tester) async {
      final phase = await pumpPanel(tester, guideUpdate(PermissionGuidePhase.dragIntoList));
      for (final next in [PermissionGuidePhase.dragIntoList, PermissionGuidePhase.enableToggle]) {
        phase.value = guideUpdate(next);
        await tester.pump(const Duration(milliseconds: 700));
        expect(tester.hasRunningAnimations, isTrue, reason: next.name);
        await tester.pump(const Duration(seconds: 9));
        expect(tester.hasRunningAnimations, isTrue, reason: '${next.name} loops');
      }
    });

    testWidgets('stops when the phase no longer needs it', (tester) async {
      final phase = await pumpPanel(tester, guideUpdate(PermissionGuidePhase.dragIntoList));
      await tester.pump(const Duration(seconds: 1));
      expect(tester.hasRunningAnimations, isTrue);

      phase.value = guideUpdate(PermissionGuidePhase.needsRestart);
      await tester.pumpAndSettle();
      expect(tester.hasRunningAnimations, isFalse);
      expect(find.byType(PermissionGuideStage), findsNothing);
    });

    testWidgets('the still phases never animate, the check mark pops in once', (tester) async {
      final phase = await pumpPanel(tester, guideUpdate(PermissionGuidePhase.needsRestart));
      await tester.pumpAndSettle();
      for (final next in [
        PermissionGuidePhase.needsRestart,
        PermissionGuidePhase.installRequired,
      ]) {
        phase.value = guideUpdate(next, location: 'mountedVolume');
        await tester.pump();
        expect(tester.hasRunningAnimations, isFalse, reason: next.name);
      }
      phase.value = guideUpdate(PermissionGuidePhase.granted);
      await tester.pump();
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpAndSettle();
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('stands still on the finished picture when reduced motion is asked for', (
      tester,
    ) async {
      final phase = await pumpPanel(
        tester,
        guideUpdate(PermissionGuidePhase.dragIntoList),
        reducedMotion: true,
      );
      for (final next in [PermissionGuidePhase.dragIntoList, PermissionGuidePhase.enableToggle]) {
        phase.value = guideUpdate(next);
        await tester.pump();
        expect(tester.hasRunningAnimations, isFalse, reason: next.name);
        expect(find.byType(PermissionGuideStage), findsOneWidget);
      }
      phase.value = guideUpdate(PermissionGuidePhase.waitingForSettings);
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('the stage paints every moment of its loop in both modes', (tester) async {
      for (final mode in PermissionGuideStageMode.values) {
        for (final dark in [false, true]) {
          final progress = AnimationController(vsync: tester);
          addTearDown(progress.dispose);
          await tester.pumpWidget(
            harness(
              Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 272,
                  child: PermissionGuideStage(
                    mode: mode,
                    label: 'A very long product name that has to be cut off at the switch',
                    progress: progress,
                  ),
                ),
              ),
              brightness: dark ? Brightness.dark : Brightness.light,
            ),
          );
          await tester.pumpAndSettle();
          for (var i = 0; i <= 100; i++) {
            progress.value = i / 100;
            await tester.pump();
          }
          expect(tester.takeException(), isNull);
          // A held moment is not a clock.
          expect(tester.hasRunningAnimations, isFalse);
        }
      }
    });
  });

  group('fits the native panel', () {
    final phases = [
      PermissionGuidePhase.waitingForSettings,
      PermissionGuidePhase.dragIntoList,
      PermissionGuidePhase.enableToggle,
      PermissionGuidePhase.granted,
      PermissionGuidePhase.needsRestart,
      PermissionGuidePhase.installRequired,
    ];
    final savedName = Brand.productName;
    tearDown(() => Brand.productName = savedName);

    for (final dark in [false, true]) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        testWidgets('every phase in ${dark ? 'dark' : 'light'} ${locale.languageCode}', (
          tester,
        ) async {
          // The longest names the panel can be asked to show: a development build of the agent.
          Brand.productName = 'KubeDesk Development';
          final phase = await pumpPanel(
            tester,
            guideUpdate(PermissionGuidePhase.waitingForSettings),
            brightness: dark ? Brightness.dark : Brightness.light,
            locale: locale,
          );
          for (final next in phases) {
            for (final page in [PermissionGuidePage.onboarding, PermissionGuidePage.agentDialog]) {
              phase.value = guideUpdate(
                next,
                page: page,
                location: 'mountedVolume',
                canInstall: true,
              );
              await tester.pump(const Duration(milliseconds: 900));
              expect(tester.takeException(), isNull, reason: '${next.name} ${page.name}');
            }
          }
        });
      }
    }

    testWidgets('a large system text size does not grow the text past the panel', (tester) async {
      final phase = await pumpPanel(
        tester,
        guideUpdate(PermissionGuidePhase.waitingForSettings),
        textScale: 2,
      );
      for (final next in phases) {
        phase.value = guideUpdate(next, location: 'translocated');
        await tester.pump(const Duration(milliseconds: 900));
        expect(tester.takeException(), isNull, reason: next.name);
      }
    });
  });
}
