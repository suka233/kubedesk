import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';

import '_harness.dart';

/// Displays as the host of this version reports them, in the order it lists
/// them, which is not the order they are arranged in.
const _arranged = [
  RemoteDisplay(
    id: 7,
    name: 'DELL U2720Q',
    width: 2560,
    height: 1440,
    x: 1512,
    kind: RemoteDisplayKind.physical,
  ),
  RemoteDisplay(
    id: 1,
    name: '内建视网膜显示器',
    width: 3024,
    height: 1964,
    primary: true,
    scale: 2,
    kind: RemoteDisplayKind.physical,
  ),
  RemoteDisplay(
    id: 9,
    name: 'DELL U2720Q',
    width: 2560,
    height: 1440,
    x: 4072,
    kind: RemoteDisplayKind.physical,
  ),
  RemoteDisplay(
    id: 12,
    name: 'KubeDesk Window Match',
    width: 1456,
    height: 900,
    x: 6632,
    isVirtual: true,
    kind: RemoteDisplayKind.windowMatch,
  ),
  RemoteDisplay(
    id: 13,
    name: 'Virtual Display',
    width: 1920,
    height: 1080,
    x: 8088,
    isVirtual: true,
    kind: RemoteDisplayKind.remoteVirtual,
    virtualOrdinal: 2,
  ),
];

/// What a host that does not say what its displays are reports.
const _older = [
  RemoteDisplay(id: 2, name: 'Display 2', width: 1440, height: 900, x: 1920),
  RemoteDisplay(id: 1, name: 'Display 1', width: 1920, height: 1080, primary: true),
  RemoteDisplay(
    id: 3,
    name: 'Virtual Display',
    width: 1280,
    height: 720,
    x: 3360,
    isVirtual: true,
  ),
];

Future<FakeRemoteSession> _open(
  WidgetTester tester,
  List<RemoteDisplay> displays, {
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  Size size = const Size(1100, 700),
}) async {
  final s = FakeRemoteSession(displays: displays);
  await giveFrame(tester, s);
  await pumpSession(
    tester,
    SessionPage(session: s),
    controls: FakeWindowControls(),
    size: size,
    brightness: brightness,
    locale: locale,
  );
  SessionViewState.of(s).toolbarPinned = true;
  await tester.pump();
  await tester.tap(find.byIcon(Icons.desktop_windows_outlined));
  await tester.pumpAndSettle();
  return s;
}

Finder _row(int id) => find.byKey(ValueKey('display-item-$id'));

/// The IDs of the rows, from the top.
List<int> _order(WidgetTester tester, List<int> ids) {
  final byTop = {for (final id in ids) id: tester.getTopLeft(_row(id)).dy};
  return (ids.toList()..sort((a, b) => byTop[a]!.compareTo(byTop[b]!)));
}

Finder _in(int id, String text) => find.descendant(of: _row(id), matching: find.text(text));

void main() {
  testWidgets('the list goes from left to right, with names, sizes and marks', (tester) async {
    await _open(tester, _arranged);
    expect(_order(tester, [7, 1, 9, 12, 13]), [1, 7, 9, 12, 13]);

    // The name the other computer gave, and the size after it.
    expect(_in(1, '内建视网膜显示器'), findsOneWidget);
    expect(_in(1, '3024×1964'), findsOneWidget);
    // Two displays of the same name are told apart by a number, in the order of the screens.
    expect(_in(7, 'DELL U2720Q (1)'), findsOneWidget);
    expect(_in(9, 'DELL U2720Q (2)'), findsOneWidget);
    expect(find.text('DELL U2720Q'), findsNothing);
    // The ones this app asked for have names of its own, not the host's.
    expect(_in(12, 'Window match display'), findsOneWidget);
    expect(_in(12, '1456×900'), findsOneWidget);
    expect(_in(13, 'Virtual display 2'), findsOneWidget);
    expect(find.text('KubeDesk Window Match'), findsNothing);
    expect(find.text('Virtual Display'), findsNothing);

    // The main display, the match and the virtual display are marked, and nothing else.
    expect(find.text('Primary'), findsOneWidget);
    expect(_in(1, 'Primary'), findsOneWidget);
    expect(find.text('Window match'), findsOneWidget);
    expect(_in(12, 'Window match'), findsOneWidget);
    expect(find.text('Virtual'), findsOneWidget);
    expect(_in(13, 'Virtual'), findsOneWidget);
  });

  testWidgets('the screen of the match is in the list and cannot be removed', (tester) async {
    await _open(tester, _arranged);
    // Without several displays at once there is nothing to do with a display
    // but remove it: only the virtual display that was added has the button.
    expect(find.byKey(const ValueKey('display-more-12')), findsNothing);
    expect(find.byKey(const ValueKey('display-more-1')), findsNothing);
    expect(find.byKey(const ValueKey('display-more-13')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('display-more-13')));
    await tester.pumpAndSettle();
    expect(find.text('Remove virtual display'), findsOneWidget);
  });

  testWidgets('a host that does not say what its displays are keeps the names it gave', (
    tester,
  ) async {
    await _open(tester, _older);
    expect(_order(tester, [1, 2, 3]), [1, 2, 3]);
    expect(_in(1, 'Display 1'), findsOneWidget);
    expect(_in(2, 'Display 2'), findsOneWidget);
    expect(_in(3, 'Virtual Display'), findsOneWidget);
    expect(_in(3, 'Virtual'), findsOneWidget);
    expect(_in(1, 'Primary'), findsOneWidget);
    // It does not say, so the host's own check decides whether it can be removed.
    expect(find.byKey(const ValueKey('display-more-3')), findsOneWidget);
    expect(find.byKey(const ValueKey('display-more-2')), findsNothing);
  });

  testWidgets('reads in Chinese and dark', (tester) async {
    await _open(tester, _arranged, brightness: Brightness.dark, locale: const Locale('zh'));
    expect(_in(12, '画面匹配屏'), findsOneWidget);
    expect(_in(12, '画面匹配'), findsOneWidget);
    expect(_in(13, '虚拟显示器 2'), findsOneWidget);
    expect(_in(13, '虚拟'), findsOneWidget);
    expect(_in(1, '主屏'), findsOneWidget);
    expect(_in(7, 'DELL U2720Q (1)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the rows fit a narrow window, tags and all', (tester) async {
    await _open(
      tester,
      _arranged,
      locale: const Locale('zh'),
      brightness: Brightness.dark,
      size: const Size(420, 700),
    );
    expect(_in(12, '画面匹配屏'), findsOneWidget);
    expect(_in(12, '画面匹配'), findsOneWidget);
    // Nothing runs off the window, and nothing overflows.
    final right = tester.getTopRight(find.byKey(const ValueKey('display-more-13'))).dx;
    expect(right, lessThanOrEqualTo(420));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a long name does not break the row', (tester) async {
    await _open(tester, [
      const RemoteDisplay(
        id: 1,
        name: 'A display with a name that is much too long to fit in the list as it is',
        width: 1920,
        height: 1080,
        primary: true,
      ),
      const RemoteDisplay(id: 2, name: 'Short', width: 1440, height: 900, x: 1920),
    ]);
    expect(_in(2, 'Short'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
