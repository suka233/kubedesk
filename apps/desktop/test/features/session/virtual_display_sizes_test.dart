import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/features/session/virtual_display_sizes.dart';
import 'package:kubedesk_desktop/features/session/virtual_size_dialog.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '_harness.dart';

MockRemoteSession _mac() => MockRemoteSession(
  options: const MockOptions.test(remoteVirtualDisplays: true),
  sessionId: 'mac-1',
  peerId: 'office-mac',
  peerName: 'Office Mac',
  peerPlatform: DevicePlatform.macos,
);

Future<MockRemoteSession> _pump(
  WidgetTester tester, {
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  final s = _mac();
  addTearDown(s.close);
  await pumpSession(
    tester,
    SessionPage(session: s),
    controls: FakeWindowControls(),
    size: const Size(1000, 800),
    brightness: brightness,
    locale: locale,
  );
  // The screen of the person at the controls, which is the first size offered.
  tester.view.display.size = const Size(3024, 1964);
  SessionViewState.of(s).toolbarPinned = true;
  await tester.pump();
  return s;
}

Future<void> _openAddMenu(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.desktop_windows_outlined),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('display-add-virtual')));
  await tester.pumpAndSettle();
}

Finder _size(int w, int h) => find.byKey(ValueKey('display-add-virtual-${w}x$h'));

void main() {
  group('what the other computer accepts', () {
    test('a side is checked as typed', () {
      expect(checkVirtualSide('1920'), isNull);
      expect(checkVirtualSide(' 1920 '), isNull);
      expect(checkVirtualSide('320'), isNull);
      expect(checkVirtualSide('16382'), isNull);
      expect(checkVirtualSide(''), VirtualSideProblem.missing);
      expect(checkVirtualSide('abc'), VirtualSideProblem.missing);
      expect(checkVirtualSide('-4'), VirtualSideProblem.missing);
      expect(checkVirtualSide('318'), VirtualSideProblem.tooSmall);
      expect(checkVirtualSide('0'), VirtualSideProblem.tooSmall);
      expect(checkVirtualSide('16384'), VirtualSideProblem.tooLarge);
      expect(checkVirtualSide('1921'), VirtualSideProblem.odd);
    });

    test('the size as a whole has limits too', () {
      expect(virtualSizeFits(3840, 2160), isTrue);
      expect(virtualSizeFits(16382, 2048), isTrue);
      // 16383 × 2049 is one row more than the 32 Mi pixels it takes.
      expect(virtualSizeFits(16383, 2049), isFalse);
      expect(virtualSizeFits(16384, 100), isFalse);
      expect(virtualSizeFits(0, 100), isFalse);
    });
  });

  group('the sizes offered', () {
    final all = [
      for (final entry in kVirtualSizePresets.entries)
        for (final preset in entry.value) (entry.key, preset),
    ];

    test('are the ones people use, in groups', () {
      List<(int, int)> sizes(VirtualSizeGroup g) => [
        for (final p in kVirtualSizePresets[g]!) (p.width, p.height),
      ];
      expect(sizes(VirtualSizeGroup.common), contains((3840, 2160)));
      expect(sizes(VirtualSizeGroup.common), containsAll([(1920, 1080), (2560, 1440)]));
      expect(
        sizes(VirtualSizeGroup.laptop),
        [(1440, 900), (1680, 1050), (2560, 1600), (2880, 1800)],
      );
      expect(sizes(VirtualSizeGroup.small), [(1280, 720), (1366, 768), (1600, 900)]);
      expect(sizes(VirtualSizeGroup.portrait), [(1080, 1920), (1440, 2560)]);
      expect(sizes(VirtualSizeGroup.tablet), [(2048, 1536), (2732, 2048)]);
    });

    test('all pass the checks of the custom size, and are listed once', () {
      final seen = <(int, int)>{};
      for (final (_, p) in all) {
        expect(virtualSizeFits(p.width, p.height), isTrue, reason: '${p.width}×${p.height}');
        expect(checkVirtualSide('${p.width}'), isNull, reason: '${p.width}');
        expect(checkVirtualSide('${p.height}'), isNull, reason: '${p.height}');
        expect(seen.add((p.width, p.height)), isTrue, reason: 'twice: ${p.width}×${p.height}');
      }
    });

    test('every one says what it is for', () {
      for (final (_, p) in all) {
        expect(p.tag, isNotNull, reason: '${p.width}×${p.height}');
      }
    });

    test('shapes are named the way people say them', () {
      expect(aspectRatioLabel(1920, 1080), '16:9');
      expect(aspectRatioLabel(1366, 768), '16:9');
      expect(aspectRatioLabel(1440, 900), '16:10');
      expect(aspectRatioLabel(2048, 1536), '4:3');
      expect(aspectRatioLabel(1080, 1920), '9:16');
      expect(aspectRatioLabel(1000, 1000), '1:1');
      expect(aspectRatioLabel(1111, 777), isNull);
      expect(aspectRatioLabel(0, 10), isNull);
    });

    testWidgets('are described in both languages', (tester) async {
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      final zh = await AppLocalizations.delegate.load(const Locale('zh'));
      expect(virtualSizeHint(en, 3840, 2160, VirtualSizeTag.uhd), '4K · 16:9');
      expect(virtualSizeHint(zh, 1080, 1920, VirtualSizeTag.portrait), '竖屏 · 9:16');
      expect(virtualSizeHint(en, 1111, 777), isNull);
      for (final tag in VirtualSizeTag.values) {
        expect(virtualSizeTagText(en, tag), isNotEmpty);
        expect(virtualSizeTagText(zh, tag), isNotEmpty);
      }
      for (final group in VirtualSizeGroup.values) {
        expect(virtualSizeGroupText(en, group), isNotEmpty);
        expect(virtualSizeGroupText(zh, group), isNotEmpty);
      }
    });
  });

  group('the add menu', () {
    testWidgets('has the common sizes, then groups, then a size of one\'s own', (tester) async {
      await _pump(tester);
      await _openAddMenu(tester);
      expect(find.text('Common sizes'), findsOneWidget);
      expect(find.textContaining('This screen\'s resolution'), findsOneWidget);
      for (final (w, h) in [(1920, 1080), (2560, 1440), (3840, 2160)]) {
        expect(_size(w, h), findsOneWidget, reason: '$w×$h');
      }
      expect(find.text('More sizes'), findsOneWidget);
      for (final group in ['laptop', 'small', 'portrait', 'tablet']) {
        expect(find.byKey(ValueKey('display-add-virtual-group-$group')), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('display-add-virtual-custom')), findsOneWidget);
      // The others are one step further in.
      expect(_size(1440, 900), findsNothing);
    });

    testWidgets('the common sizes say what they are for and their shape', (tester) async {
      await _pump(tester);
      await _openAddMenu(tester);
      expect(
        find.descendant(of: _size(3840, 2160), matching: find.text('4K · 16:9')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _size(1920, 1080), matching: find.text('Full HD · 16:9')),
        findsOneWidget,
      );
      // This screen's own size is the first of them.
      expect(_size(3024, 1964), findsOneWidget);
    });

    testWidgets('a group opens to its sizes and adding one makes the display', (tester) async {
      final s = await _pump(tester);
      await _openAddMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-add-virtual-group-laptop')));
      await tester.pumpAndSettle();
      for (final (w, h) in [(1440, 900), (1680, 1050), (2560, 1600), (2880, 1800)]) {
        expect(_size(w, h), findsOneWidget, reason: '$w×$h');
      }
      expect(
        find.descendant(of: _size(2560, 1600), matching: find.text('Laptop, sharp · 16:10')),
        findsOneWidget,
      );
      await tester.tap(_size(2560, 1600));
      await tester.pumpAndSettle();
      final added = s.currentDisplays.last;
      expect(added.isVirtual, isTrue);
      expect((added.width, added.height), (2560, 1600));
    });

    testWidgets('portrait and tablet sizes can be added too', (tester) async {
      final s = await _pump(tester);
      await _openAddMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-add-virtual-group-portrait')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: _size(1080, 1920), matching: find.text('Portrait · 9:16')),
        findsOneWidget,
      );
      await tester.tap(_size(1080, 1920));
      await tester.pumpAndSettle();
      expect((s.currentDisplays.last.width, s.currentDisplays.last.height), (1080, 1920));
    });

    testWidgets('reads in Chinese and in the dark', (tester) async {
      await _pump(tester, brightness: Brightness.dark, locale: const Locale('zh'));
      await _openAddMenu(tester);
      expect(find.text('常用尺寸'), findsOneWidget);
      expect(find.text('笔记本'), findsOneWidget);
      expect(find.text('小屏'), findsOneWidget);
      expect(find.text('竖屏'), findsOneWidget);
      expect(find.text('平板'), findsOneWidget);
      expect(find.text('自定义尺寸…'), findsOneWidget);
      expect(
        find.descendant(of: _size(3840, 2160), matching: find.text('4K · 16:9')),
        findsOneWidget,
      );
    });
  });

  group('a size of one\'s own', () {
    Future<void> openDialog(WidgetTester tester) async {
      await _openAddMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-add-virtual-custom')));
      await tester.pumpAndSettle();
    }

    Future<void> type(WidgetTester tester, String label, String text) async {
      await tester.enterText(find.widgetWithText(TextField, label), text);
      await tester.pump();
    }

    FilledButton addButton(WidgetTester tester) =>
        tester.widget<FilledButton>(find.byKey(const ValueKey('virtual-size-add')));

    testWidgets('starts from this screen and adds what is typed', (tester) async {
      final s = await _pump(tester);
      await openDialog(tester);
      expect(find.text('Custom virtual display size'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.widgetWithText(TextField, 'Width')).controller!.text,
        '3024',
      );
      await type(tester, 'Width', '1600');
      await type(tester, 'Height', '1000');
      expect(find.text('1600×1000 · Aspect ratio 16:10'), findsOneWidget);
      expect(addButton(tester).onPressed, isNotNull);
      await tester.tap(find.byKey(const ValueKey('virtual-size-add')));
      await tester.pumpAndSettle();
      expect((s.currentDisplays.last.width, s.currentDisplays.last.height), (1600, 1000));
      expect(find.text('Custom virtual display size'), findsNothing);
    });

    testWidgets('says what is wrong, and does not add it', (tester) async {
      final s = await _pump(tester);
      final before = s.currentDisplays.length;
      await openDialog(tester);

      await type(tester, 'Width', '1921');
      expect(find.text('Use an even number'), findsOneWidget);
      expect(addButton(tester).onPressed, isNull);

      await type(tester, 'Width', '100');
      expect(find.text('At least 320'), findsOneWidget);

      await type(tester, 'Width', '20000');
      expect(find.text('At most 16383'), findsOneWidget);

      await type(tester, 'Width', '');
      expect(find.text('At most 16383'), findsNothing);
      expect(addButton(tester).onPressed, isNull);

      // Every side fine, and still too much together.
      await type(tester, 'Width', '16000');
      await type(tester, 'Height', '4000');
      expect(find.byKey(const ValueKey('virtual-size-pixels-error')), findsOneWidget);
      expect(addButton(tester).onPressed, isNull);

      await type(tester, 'Height', '2000');
      expect(find.byKey(const ValueKey('virtual-size-pixels-error')), findsNothing);
      expect(addButton(tester).onPressed, isNotNull);
      expect(s.currentDisplays, hasLength(before));
    });

    testWidgets('swaps width and height', (tester) async {
      await _pump(tester);
      await openDialog(tester);
      await type(tester, 'Width', '1920');
      await type(tester, 'Height', '1080');
      await tester.tap(find.byKey(const ValueKey('virtual-size-swap')));
      await tester.pump();
      expect(
        tester.widget<TextField>(find.widgetWithText(TextField, 'Width')).controller!.text,
        '1080',
      );
      expect(
        tester.widget<TextField>(find.widgetWithText(TextField, 'Height')).controller!.text,
        '1920',
      );
      expect(find.text('1080×1920 · Aspect ratio 9:16'), findsOneWidget);
    });

    testWidgets('only takes digits', (tester) async {
      await _pump(tester);
      await openDialog(tester);
      await type(tester, 'Width', '19a2-0');
      expect(
        tester.widget<TextField>(find.widgetWithText(TextField, 'Width')).controller!.text,
        '1920',
      );
    });

    testWidgets('enter adds it, cancel leaves it', (tester) async {
      final s = await _pump(tester);
      final before = s.currentDisplays.length;
      await openDialog(tester);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(s.currentDisplays, hasLength(before));
      expect(find.text('Custom virtual display size'), findsNothing);

      await _openAddMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-add-virtual-custom')));
      await tester.pumpAndSettle();
      await type(tester, 'Width', '1280');
      await type(tester, 'Height', '800');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect((s.currentDisplays.last.width, s.currentDisplays.last.height), (1280, 800));
    });

    testWidgets('stacks its fields in a narrow window', (tester) async {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        await pumpSession(
          tester,
          Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  showDialog<void>(context: context, builder: (_) => const VirtualSizeDialog()),
              child: const Text('open'),
            ),
          ),
          size: const Size(420, 640),
          locale: locale,
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await type(tester, locale.languageCode == 'zh' ? '宽' : 'Width', '16000');
        await type(tester, locale.languageCode == 'zh' ? '高' : 'Height', '4000');
        expect(tester.takeException(), isNull);
        await type(tester, locale.languageCode == 'zh' ? '高' : 'Height', '1921');
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const ValueKey('virtual-size-swap')));
        await tester.pump();
        expect(tester.takeException(), isNull);
        // One above the other, not side by side.
        final width = tester.getRect(
          find.widgetWithText(TextField, locale.languageCode == 'zh' ? '宽' : 'Width'),
        );
        final height = tester.getRect(
          find.widgetWithText(TextField, locale.languageCode == 'zh' ? '高' : 'Height'),
        );
        expect(height.top, greaterThan(width.bottom));
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('reads in Chinese', (tester) async {
      await _pump(tester, locale: const Locale('zh'));
      await openDialog(tester);
      expect(find.text('自定义虚拟显示器尺寸'), findsOneWidget);
      await type(tester, '宽', '1921');
      expect(find.text('请填偶数'), findsOneWidget);
    });
  });
}
