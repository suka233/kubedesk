// Renders reference images of the macOS permission guide: the small panel beside System Settings in
// each of its phases (with a stand-in for the settings window and for the app icon, which the
// native side draws), strips of the two animations, and the pages that start the guide (the first
// run step, the permission dialogs of the app and of the background agent, the install notice).
// Each in both languages and both brightnesses. Only runs when KD_SHOT_DIR names a folder to write
// them to (see _shot_support.dart). KD_SHOT_FRAMES names a folder that also receives the frames of
// the two animations, one PNG per 1/15 s, for making a moving picture of them.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/brand.dart';
import 'package:kubedesk_desktop/features/onboarding/brand_mark.dart';
import 'package:kubedesk_desktop/features/onboarding/mac_permission_guide.dart';
import 'package:kubedesk_desktop/features/onboarding/onboarding_page.dart';
import 'package:kubedesk_desktop/features/onboarding/permission_guide.dart';
import 'package:kubedesk_desktop/features/onboarding/permission_guide_panel.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '../features/onboarding/_harness.dart' show TestEnv;
import '../features/onboarding/_native_guide.dart';
import '_shot_support.dart';

const _looks = [
  ('zh-light', Brightness.light, Locale('zh')),
  ('zh-dark', Brightness.dark, Locale('zh')),
  ('en-light', Brightness.light, Locale('en')),
  ('en-dark', Brightness.dark, Locale('en')),
];

final _sceneKey = GlobalKey();
final _framesDir = Platform.environment['KD_SHOT_FRAMES'];

/// A stand-in for the System Settings window. Only the shape of the real one: a title bar, a
/// sidebar, and the list of apps with a switch each.
class _FakeSettings extends StatelessWidget {
  const _FakeSettings({required this.permission, required this.listed, this.on = false});

  static const double width = 372;
  static const double height = 300;

  final SystemPermission permission;

  /// Whether the app is in the list.
  final bool listed;
  final bool on;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    Widget bar(double w, [double h = 6]) => Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        color: t.outlineStrong.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(h / 2),
      ),
    );
    Widget row(Widget label, bool value) => Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: t.outline)),
      ),
      child: Row(
        children: [
          Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(
              color: t.outlineStrong.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(5),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Align(alignment: Alignment.centerLeft, child: label),
          ),
          Container(
            width: 34,
            height: 20,
            padding: const EdgeInsets.all(2),
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            decoration: BoxDecoration(
              color: value ? t.accent : t.outlineStrong,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Container(
              width: 16,
              height: 16,
              decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
            ),
          ),
        ],
      ),
    );
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: t.outlineStrong),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Container(
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                for (final c in const [0xFFFF5F57, 0xFFFEBC2E, 0xFF28C840]) ...[
                  Container(
                    width: 11,
                    height: 11,
                    decoration: BoxDecoration(color: Color(c), shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 6),
                ],
              ],
            ),
          ),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 104,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 8, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (var i = 0; i < 7; i++) ...[
                          bar(i == 4 ? 72 : 52 + (i * 7 % 30)),
                          const SizedBox(height: 14),
                        ],
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 14, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          permission == SystemPermission.screenRecording
                              ? l.permissionGuideScreenTitle
                              : l.permissionGuideAccessibilityTitle,
                          style: text.titleSmall,
                        ),
                        const SizedBox(height: 8),
                        bar(150),
                        const SizedBox(height: 14),
                        Expanded(
                          child: Container(
                            decoration: BoxDecoration(
                              color: t.surface,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: t.outline),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Column(
                              children: [
                                row(bar(70, 7), true),
                                row(bar(52, 7), false),
                                if (listed)
                                  row(Text(Brand.productName, style: text.labelMedium), on)
                                else
                                  row(bar(60, 7), true),
                                if (!listed) row(bar(40, 7), false),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The panel next to the window, and the app icon where the native side would draw it.
class _Scene extends StatelessWidget {
  const _Scene({
    required this.update,
    required this.iconRect,
    this.settings = true,
    this.listed = false,
    this.on = false,
  });

  final PermissionGuideUpdate update;
  final ValueListenable<Rect?> iconRect;
  final bool settings;
  final bool listed;
  final bool on;

  static const double _margin = 24;
  static const double _gap = 8;

  static Size sizeOf({required bool settings}) => settings
      ? Size(
          _margin * 2 + _FakeSettings.width + _gap + PermissionGuidePanel.size.width,
          _margin * 2 + _FakeSettings.height,
        )
      : Size(
          _margin * 2 + PermissionGuidePanel.size.width,
          _margin * 2 + PermissionGuidePanel.size.height,
        );

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final panelLeft = settings ? _margin + _FakeSettings.width + _gap : _margin;
    return RepaintBoundary(
      key: _sceneKey,
      child: ColoredBox(
        color: t.isDark ? const Color(0xFF08090C) : const Color(0xFFC2C8D4),
        child: Stack(
          children: [
            if (settings)
              Positioned(
                left: _margin,
                top: _margin,
                child: _FakeSettings(
                  permission: update.resume.permission,
                  listed: listed,
                  on: on,
                ),
              ),
            Positioned(
              left: panelLeft,
              top: _margin,
              width: PermissionGuidePanel.size.width,
              height: PermissionGuidePanel.size.height,
              // The native side clips the panel to its corners.
              child: ClipRRect(
                borderRadius: BorderRadius.circular(PermissionGuidePanel.cornerRadius),
                child: PermissionGuidePanel(update: update),
              ),
            ),
            ValueListenableBuilder(
              valueListenable: iconRect,
              builder: (context, rect, _) => rect == null
                  ? const SizedBox.shrink()
                  : Positioned(
                      // The panel reports in the coordinates of its own view; here that is the scene.
                      left: rect.left,
                      top: rect.top,
                      width: rect.width,
                      height: rect.height,
                      child: BrandMark(size: rect.width),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

Rect? _readRect(Object? wire) => wire == null
    ? null
    : Rect.fromLTWH(
        ((wire as Map)['x'] as num).toDouble(),
        (wire['y'] as num).toDouble(),
        (wire['width'] as num).toDouble(),
        (wire['height'] as num).toDouble(),
      );

Future<ui.Image> _grab(WidgetTester tester) async {
  await tester.pump();
  return (await tester.runAsync(() {
    final boundary = _sceneKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    return boundary.toImage(pixelRatio: tester.view.devicePixelRatio);
  }))!;
}

Future<void> _write(WidgetTester tester, ui.Image image, String path) async {
  await tester.runAsync(() async {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File(path)
      ..createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
}

/// [frames] laid out in a grid with [columns] columns.
Future<ui.Image> _grid(WidgetTester tester, List<ui.Image> frames, int columns) async {
  final first = frames.first;
  const gap = 24.0;
  final rows = (frames.length / columns).ceil();
  final width = columns * first.width + (columns + 1) * gap;
  final height = rows * first.height + (rows + 1) * gap;
  return (await tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, width, height),
      Paint()..color = const Color(0xFFFFFFFF),
    );
    for (var i = 0; i < frames.length; i++) {
      canvas.drawImage(
        frames[i],
        Offset(
          gap + (i % columns) * (first.width + gap),
          gap + (i ~/ columns) * (first.height + gap),
        ),
        Paint(),
      );
    }
    return recorder.endRecording().toImage(width.round(), height.round());
  }))!;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  setUpAll(loadShotFonts);

  late String savedName;
  late ValueNotifier<Rect?> iconRect;
  late FakeNativeGuide native;
  setUp(() {
    savedName = Brand.productName;
    Brand.productName = 'KubeDesk';
    iconRect = ValueNotifier(null);
    native = FakeNativeGuide(messenger)..onDragRect = (wire) => iconRect.value = _readRect(wire);
  });
  tearDown(() {
    Brand.productName = savedName;
    native.dispose();
    iconRect.dispose();
  });

  // The panel -----------------------------------------------------------------------------------

  Future<void> pumpScene(
    WidgetTester tester,
    (String, Brightness, Locale) look,
    PermissionGuideUpdate update, {
    bool settings = true,
    bool listed = false,
    bool on = false,
    int atMs = 0,
  }) async {
    shotSize(tester, _Scene.sizeOf(settings: settings));
    await tester.pumpWidget(
      shotApp(
        Align(
          alignment: Alignment.topLeft,
          child: SizedBox.fromSize(
            size: _Scene.sizeOf(settings: settings),
            child: _Scene(
              update: update,
              iconRect: iconRect,
              settings: settings,
              listed: listed,
              on: on,
            ),
          ),
        ),
        brightness: look.$2,
        locale: look.$3,
      ),
    );
    await tester.pump();
    // The icon is placed once the panel has told where its slot is.
    await tester.pump();
    if (atMs > 0) await tester.pump(Duration(milliseconds: atMs));
  }

  Future<void> shoot(WidgetTester tester, String name) async {
    await tester.pump();
    final image = await _grab(tester);
    await _write(tester, image, '$shotDir/$name.png');
  }

  for (final look in _looks) {
    final name = look.$1;
    PermissionGuideUpdate phase(
      PermissionGuidePhase p, {
      PermissionGuidePage page = PermissionGuidePage.onboarding,
      SystemPermission permission = SystemPermission.screenRecording,
      String location = 'other',
      bool canInstall = false,
      bool restartPending = false,
    }) => guideUpdate(
      p,
      page: page,
      permission: permission,
      location: location,
      canInstall: canInstall,
      restartPending: restartPending,
    );

    testWidgets('panel waiting $name', (tester) async {
      await pumpScene(tester, look, phase(PermissionGuidePhase.waitingForSettings), atMs: 500);
      await shoot(tester, '$name-panel-1-waiting');
    }, skip: !canShoot);

    testWidgets('panel drag $name', (tester) async {
      await pumpScene(tester, look, phase(PermissionGuidePhase.dragIntoList), atMs: 1500);
      await shoot(tester, '$name-panel-2-drag');
    }, skip: !canShoot);

    testWidgets('panel toggle $name', (tester) async {
      await pumpScene(
        tester,
        look,
        phase(PermissionGuidePhase.enableToggle, permission: SystemPermission.accessibility),
        listed: true,
        atMs: 1750,
      );
      await shoot(tester, '$name-panel-3-toggle');
    }, skip: !canShoot);

    testWidgets('panel granted $name', (tester) async {
      await pumpScene(
        tester,
        look,
        phase(PermissionGuidePhase.granted),
        listed: true,
        on: true,
        atMs: 700,
      );
      await shoot(tester, '$name-panel-4-granted');
    }, skip: !canShoot);

    testWidgets('panel granted with a reopen to come $name', (tester) async {
      await pumpScene(
        tester,
        look,
        phase(PermissionGuidePhase.granted, restartPending: true),
        listed: true,
        on: true,
        atMs: 700,
      );
      await shoot(tester, '$name-panel-5-granted-reopen');
    }, skip: !canShoot);

    testWidgets('panel reopen $name', (tester) async {
      await pumpScene(tester, look, phase(PermissionGuidePhase.needsRestart));
      await shoot(tester, '$name-panel-6-reopen');
    }, skip: !canShoot);

    testWidgets('panel install $name', (tester) async {
      await pumpScene(
        tester,
        look,
        phase(PermissionGuidePhase.installRequired, location: 'mountedVolume', canInstall: true),
      );
      await shoot(tester, '$name-panel-7-install');
    }, skip: !canShoot);

    testWidgets('panel install in Finder $name', (tester) async {
      await pumpScene(
        tester,
        look,
        phase(PermissionGuidePhase.installRequired, location: 'translocated'),
      );
      await shoot(tester, '$name-panel-8-install-finder');
    }, skip: !canShoot);

    testWidgets('panel why for Screen recording $name', (tester) async {
      await pumpScene(tester, look, phase(PermissionGuidePhase.dragIntoList), atMs: 800);
      await tester.tap(find.byType(TextButton));
      await tester.pump(const Duration(milliseconds: 300));
      await shoot(tester, '$name-panel-9-why-screen');
    }, skip: !canShoot);

    testWidgets('panel why for Accessibility $name', (tester) async {
      await pumpScene(
        tester,
        look,
        phase(PermissionGuidePhase.enableToggle, permission: SystemPermission.accessibility),
        listed: true,
        atMs: 800,
      );
      await tester.tap(find.byType(TextButton));
      await tester.pump(const Duration(milliseconds: 300));
      await shoot(tester, '$name-panel-10-why-accessibility');
    }, skip: !canShoot);

    testWidgets('panel drag for the agent $name', (tester) async {
      await pumpScene(
        tester,
        look,
        phase(PermissionGuidePhase.dragIntoList, page: PermissionGuidePage.agentDialog),
        atMs: 1500,
      );
      await shoot(tester, '$name-panel-11-agent-drag');
    }, skip: !canShoot);

    testWidgets('panel why for the agent $name', (tester) async {
      await pumpScene(
        tester,
        look,
        phase(
          PermissionGuidePhase.dragIntoList,
          page: PermissionGuidePage.agentDialog,
          permission: SystemPermission.accessibility,
        ),
        atMs: 800,
      );
      await tester.tap(find.byType(TextButton));
      await tester.pump(const Duration(milliseconds: 300));
      await shoot(tester, '$name-panel-12-agent-why');
    }, skip: !canShoot);

    // The two animations, as frames of one loop.
    for (final (label, update, moments, period, listed) in [
      (
        'drag',
        phase(PermissionGuidePhase.dragIntoList),
        const [200, 650, 1250, 1750, 2350, 3200],
        3600,
        false,
      ),
      (
        'toggle',
        phase(PermissionGuidePhase.enableToggle, permission: SystemPermission.accessibility),
        const [200, 700, 1300, 1700, 2100, 2650],
        3000,
        true,
      ),
    ]) {
      testWidgets('panel $label loop $name', (tester) async {
        await pumpScene(tester, look, update, settings: false, listed: listed);
        final frames = <ui.Image>[];
        var at = 0;
        for (final ms in moments) {
          await tester.pump(Duration(milliseconds: ms - at));
          at = ms;
          frames.add(await _grab(tester));
        }
        await _write(
          tester,
          await _grid(tester, frames, 3),
          '$shotDir/$name-panel-loop-$label.png',
        );

        final dir = _framesDir;
        if (dir != null && (name == 'zh-light' || name == 'en-dark')) {
          // One more loop, 15 frames a second, for a moving picture.
          const step = Duration(microseconds: 66667);
          final count = (period / 1000 * 15).round();
          await tester.pump(Duration(milliseconds: period - at));
          for (var i = 0; i < count; i++) {
            final image = await _grab(tester);
            await _write(tester, image, '$dir/$name-$label/${i.toString().padLeft(3, '0')}.png');
            await tester.pump(step);
          }
        }
      }, skip: !canShoot);
    }
  }

  // The pages -----------------------------------------------------------------------------------

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
  }

  Future<void> firstRun(
    WidgetTester tester,
    (String, Brightness, Locale) look, {
    Map<String, Object>? desktop,
    bool granted = false,
  }) async {
    final env = await TestEnv.create();
    if (granted) {
      env.client.setSystemPermissions(
        const SystemPermissionStatus(applicable: true, screenRecording: true, accessibility: true),
      );
    }
    await installIdleWorkspace();
    if (desktop != null) native.desktop = desktop;
    shotSize(tester, const Size(940, 800));
    await tester.pumpWidget(
      shotApp(
        OnboardingPage(startAtPermissions: true, onFinished: () {}),
        brightness: look.$2,
        locale: look.$3,
      ),
    );
    await settle(tester);
  }

  for (final look in _looks) {
    final name = look.$1;

    testWidgets('first run permissions $name', (tester) async {
      await firstRun(tester, look);
      await saveShot(tester, '$name-page-1-first-run');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('first run waiting for System Settings $name', (tester) async {
      await firstRun(tester, look);
      await tester.tap(
        find.text(look.$3.languageCode == 'zh' ? '打开系统设置' : 'Open System Settings').first,
      );
      await settle(tester);
      await native.push(PermissionGuidePhase.dragIntoList, viewId: 5);
      await settle(tester);
      await saveShot(tester, '$name-page-2-first-run-waiting');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('first run reopen $name', (tester) async {
      await firstRun(
        tester,
        look,
        desktop: FakeNativeGuide.status(screenRecording: true, screenRecordingNeedsRestart: true),
      );
      await saveShot(tester, '$name-page-3-first-run-reopen');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('first run done $name', (tester) async {
      await firstRun(
        tester,
        look,
        desktop: FakeNativeGuide.status(screenRecording: true, accessibility: true),
        granted: true,
      );
      await saveShot(tester, '$name-page-4-first-run-done');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('run from a disk image $name', (tester) async {
      await firstRun(
        tester,
        look,
        desktop: FakeNativeGuide.status(location: 'mountedVolume', canInstall: true),
      );
      await saveShot(tester, '$name-page-5-disk-image');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('run from a disk image, to be moved in Finder $name', (tester) async {
      await firstRun(tester, look, desktop: FakeNativeGuide.status(location: 'translocated'));
      await saveShot(tester, '$name-page-6-disk-image-finder');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    for (final (label, forService, status, waiting) in [
      ('agent-dialog', true, FakeNativeGuide.status(), false),
      (
        'agent-dialog-disk-image',
        true,
        FakeNativeGuide.status(location: 'mountedVolume', canInstall: true),
        false,
      ),
      ('agent-dialog-waiting', true, FakeNativeGuide.status(accessibility: true), true),
      (
        'desktop-dialog',
        false,
        FakeNativeGuide.status(screenRecording: true, screenRecordingNeedsRestart: true),
        false,
      ),
    ]) {
      testWidgets('$label $name', (tester) async {
        await TestEnv.create();
        await installIdleWorkspace();
        if (forService) {
          native.agent = status;
        } else {
          native.desktop = status;
        }
        shotSize(tester, const Size(760, 900));
        await tester.pumpWidget(
          shotApp(const SizedBox.expand(), brightness: look.$2, locale: look.$3),
        );
        final context = tester.element(find.byType(Scaffold));
        unawaited(showPermissionGuideDialog(context, forService: forService));
        await settle(tester);
        if (waiting) {
          await tester.tap(find.byType(FilledButton).first);
          await settle(tester);
          await native.push(
            PermissionGuidePhase.enableToggle,
            page: PermissionGuidePage.agentDialog,
            viewId: 5,
          );
          await settle(tester);
        }
        await saveShot(tester, '$name-page-7-$label');
        await tester.pumpWidget(const SizedBox.shrink());
      }, skip: !canShoot);
    }
  }
}
