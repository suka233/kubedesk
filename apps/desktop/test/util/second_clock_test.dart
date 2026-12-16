import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/util/second_clock.dart';

void main() {
  late DateTime Function() original;
  var fake = DateTime(2026, 11, 17, 10);

  setUp(() {
    original = SecondClock.source;
    fake = DateTime(2026, 11, 17, 10);
    SecondClock.source = () => fake;
  });
  tearDown(() => SecondClock.source = original);

  testWidgets('every ticker shows the same time after each tick', (tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: [
            for (var i = 0; i < 3; i++)
              SecondTicker(
                builder: (_, now) => Text('t$i ${now.second}', textDirection: TextDirection.ltr),
              ),
          ],
        ),
      ),
    );
    expect(find.text('t0 0'), findsOneWidget);
    expect(find.text('t2 0'), findsOneWidget);

    fake = fake.add(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    for (var i = 0; i < 3; i++) {
      expect(find.text('t$i 1'), findsOneWidget);
    }
  });

  testWidgets('the timer only runs while somebody listens', (tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SecondTicker(builder: (_, now) => Text('${now.second}')),
      ),
    );
    // The tester fails the test if a timer outlives the widget tree.
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a ticker that appears later starts from the current time', (tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SecondTicker(builder: (_, now) => Text('a${now.second}')),
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    fake = fake.add(const Duration(seconds: 42));
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SecondTicker(builder: (_, now) => Text('b${now.second}')),
      ),
    );
    expect(find.text('b42'), findsOneWidget);
  });

  group('a ticker whose part of the tree has its tickers off', () {
    Widget tree({required bool on}) => Directionality(
      textDirection: TextDirection.ltr,
      child: TickerMode(
        enabled: on,
        child: SecondTicker(builder: (_, now) => Text('t${now.second}')),
      ),
    );

    testWidgets('does not tick, so it asks for no frame', (tester) async {
      await tester.pumpWidget(tree(on: false));
      var frames = 0;
      tester.binding.addPersistentFrameCallback((_) => frames++);
      for (var second = 1; second <= 5; second++) {
        fake = fake.add(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
      }
      expect(frames, 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(find.text('t0'), findsOneWidget);
    });

    testWidgets('shows the time of now when its tickers come back, and goes on', (tester) async {
      await tester.pumpWidget(tree(on: false));
      fake = fake.add(const Duration(seconds: 7));
      await tester.pump(const Duration(seconds: 7));
      expect(find.text('t0'), findsOneWidget);

      await tester.pumpWidget(tree(on: true));
      expect(find.text('t7'), findsOneWidget);
      fake = fake.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('t8'), findsOneWidget);
    });

    testWidgets('stops again when they go, and leaves no timer behind', (tester) async {
      await tester.pumpWidget(tree(on: true));
      fake = fake.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('t1'), findsOneWidget);

      await tester.pumpWidget(tree(on: false));
      fake = fake.add(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('t1'), findsOneWidget);
      // The tester fails the test if a timer outlives the widget tree.
    });
  });
}
