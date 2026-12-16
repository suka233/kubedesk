import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_ui/kd_ui.dart';

Widget _host(Widget child, {ThemeData? theme}) => MaterialApp(
  theme: theme ?? KdTheme.light(),
  home: Scaffold(body: Center(child: child)),
);

void main() {
  testWidgets('KdSegmented reports the tapped option', (tester) async {
    String? picked;
    await tester.pumpWidget(
      _host(
        KdSegmented<String>(
          value: 'a',
          options: const [KdSegment('a', 'Alpha'), KdSegment('b', 'Beta')],
          onChanged: (v) => picked = v,
        ),
      ),
    );
    await tester.tap(find.text('Beta'));
    expect(picked, 'b');
  });

  testWidgets('KdIconButton is disabled without a callback and shows its tooltip', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      _host(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            KdIconButton(icon: Icons.add, tooltip: 'Add', onPressed: () => taps++),
            const KdIconButton(icon: Icons.remove, tooltip: 'Remove', onPressed: null),
          ],
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.add));
    await tester.tap(find.byIcon(Icons.remove));
    expect(taps, 1);
    expect(find.byTooltip('Add'), findsOneWidget);
  });

  testWidgets('KdCopyButton copies the current text and confirms', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
      call,
    ) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    var value = 'one';
    await tester.pumpWidget(
      _host(KdCopyButton(text: () => value, tooltip: 'Copy', copiedTooltip: 'Copied')),
    );
    value = 'two';
    await tester.tap(find.byIcon(Icons.copy_rounded));
    await tester.pump();
    expect(copied, 'two');
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byIcon(Icons.copy_rounded), findsOneWidget);
  });

  testWidgets('KdBanner shows title, message and actions in the dark theme', (tester) async {
    await tester.pumpWidget(
      _host(
        KdBanner(
          tone: KdTone.danger,
          title: 'Key changed',
          message: 'Check with the owner.',
          actions: [TextButton(onPressed: () {}, child: const Text('Details'))],
        ),
        theme: KdTheme.dark(),
      ),
    );
    expect(find.text('Key changed'), findsOneWidget);
    expect(find.text('Check with the owner.'), findsOneWidget);
    expect(find.text('Details'), findsOneWidget);
  });

  testWidgets('KdDialog lays out actions and scrolls long content', (tester) async {
    tester.view.physicalSize = const Size(600, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      _host(
        KdDialog(
          title: 'Title',
          icon: Icons.info_outline,
          actions: [TextButton(onPressed: () {}, child: const Text('Close'))],
          child: Column(children: [for (var i = 0; i < 40; i++) Text('line $i')]),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('Close'), findsOneWidget);
  });

  testWidgets('KdDialog is named by its title for screen readers', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      _host(
        KdDialog(
          title: 'Title',
          actions: [TextButton(onPressed: () {}, child: const Text('Close'))],
          child: const Text('Body'),
        ),
      ),
    );
    expect(
      tester.getSemantics(find.text('Title')),
      matchesSemantics(label: 'Title', namesRoute: true),
    );
    handle.dispose();
  });

  testWidgets('KdStatusDot stops animating when pulse is turned off', (tester) async {
    Widget build(bool pulse) => _host(KdStatusDot(tone: KdTone.warning, pulse: pulse));
    await tester.pumpWidget(build(true));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpWidget(build(false));
    await tester.pumpAndSettle();
  });

  group('a pulsing KdStatusDot', () {
    // One theme for the whole test: a new one would animate in.
    final theme = KdTheme.light();
    Widget host(Widget child) => _host(child, theme: theme);

    /// How many frames [tester] draws in [span], one display refresh (60 Hz) at a time.
    Future<int> framesIn(WidgetTester tester, Duration span) async {
      // What the last change asked for is drawn first.
      await tester.pump();
      var frames = 0;
      tester.binding.addPersistentFrameCallback((_) => frames++);
      for (var spent = 0; spent < span.inMicroseconds; spent += 16667) {
        await tester.pump(const Duration(microseconds: 16667));
      }
      return frames;
    }

    testWidgets('moves in a few steps a second, not at every refresh', (tester) async {
      await tester.pumpWidget(host(const KdStatusDot(tone: KdTone.warning, pulse: true)));
      final frames = await framesIn(tester, const Duration(seconds: 2));
      expect(frames, inInclusiveRange(25, 35));
    });

    testWidgets('fades from clear to faded and back, like the pulse always did', (tester) async {
      await tester.pumpWidget(host(const KdStatusDot(tone: KdTone.warning, pulse: true, size: 40)));
      Future<double> alpha() async => (await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find
              .descendant(of: find.byType(KdStatusDot), matching: find.byType(RepaintBoundary))
              .first,
        );
        final image = await boundary.toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        return data!.buffer.asUint8List(
              (image.height ~/ 2 * image.width + image.width ~/ 2) * 4,
            )[3] /
            255;
      }))!;

      // A sweep is 16 steps over 1100 ms; the dot starts clear.
      expect(await alpha(), closeTo(1, 0.01));
      for (var step = 1; step <= 32; step++) {
        await tester.pump(const Duration(microseconds: 68750));
        final fade = (step <= 16 ? step : 32 - step) / 16;
        expect(await alpha(), closeTo(1 - 0.55 * fade, 0.01), reason: 'step $step');
      }
    });

    testWidgets('builds and lays out nothing around it while it pulses', (tester) async {
      var builds = 0;
      var surroundingPaints = 0;
      await tester.pumpWidget(
        host(
          LayoutBuilder(
            builder: (context, _) {
              builds++;
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CustomPaint(
                    size: const Size(40, 40),
                    painter: _CountingPainter(() => surroundingPaints++),
                  ),
                  const KdStatusDot(tone: KdTone.warning, pulse: true),
                ],
              );
            },
          ),
        ),
      );
      final built = builds;
      final painted = surroundingPaints;
      await framesIn(tester, const Duration(seconds: 2));
      expect(builds, built);
      expect(surroundingPaints, painted);
    });

    testWidgets('asks for no frame while the tickers of its part of the tree are off', (
      tester,
    ) async {
      Widget build(bool on) => host(
        TickerMode(
          enabled: on,
          child: const KdStatusDot(tone: KdTone.warning, pulse: true),
        ),
      );
      await tester.pumpWidget(build(false));
      expect(await framesIn(tester, const Duration(seconds: 3)), 0);
      expect(tester.binding.hasScheduledFrame, isFalse);

      await tester.pumpWidget(build(true));
      expect(await framesIn(tester, const Duration(seconds: 1)), greaterThan(10));

      await tester.pumpWidget(build(false));
      await tester.pump();
      expect(await framesIn(tester, const Duration(seconds: 1)), 0);
    });

    testWidgets('stands still when the system asks for fewer animations', (tester) async {
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: host(const KdStatusDot(tone: KdTone.warning, pulse: true)),
        ),
      );
      expect(await framesIn(tester, const Duration(seconds: 2)), 0);
    });

    testWidgets('many pulsing dots share their steps', (tester) async {
      await tester.pumpWidget(
        host(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < 5; i++) const KdStatusDot(tone: KdTone.warning, pulse: true),
            ],
          ),
        ),
      );
      final frames = await framesIn(tester, const Duration(seconds: 2));
      expect(frames, inInclusiveRange(25, 35));
    });
  });
  testWidgets('KdCountBadge shows the count and caps it at nine', (tester) async {
    await tester.pumpWidget(
      _host(
        const Column(mainAxisSize: MainAxisSize.min, children: [KdCountBadge(3), KdCountBadge(12)]),
      ),
    );
    expect(find.text('3'), findsOneWidget);
    expect(find.text('9+'), findsOneWidget);
  });

  testWidgets('KdSegmented draws a badge only for segments with a count', (tester) async {
    await tester.pumpWidget(
      _host(
        KdSegmented<String>(
          value: 'a',
          options: const [KdSegment('a', 'Alpha'), KdSegment('b', 'Beta', badgeCount: 2)],
          onChanged: (_) {},
        ),
      ),
    );
    expect(find.byType(KdCountBadge), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
  });
}

class _CountingPainter extends CustomPainter {
  _CountingPainter(this.onPaint);

  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) => onPaint();

  @override
  bool shouldRepaint(_CountingPainter old) => false;
}
