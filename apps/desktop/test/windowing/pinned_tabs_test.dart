import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/shell/tab_pin_memory.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import 'fake_window_host.dart';
import 'test_session.dart';

void main() {
  late FakeWindowHost host;
  late Workspace ws;

  setUp(() async {
    host = FakeWindowHost();
    host.addWindow(0, const Rect.fromLTWH(0, 0, 1100, 720), kind: WindowKind.main);
    ws = Workspace(host: host);
    Workspace.instance = ws;
    await ws.init();
    TabPinMemory.instance = null;
  });

  tearDown(() => TabPinMemory.instance = null);

  List<String> ids(WindowState w) => w.tabs.map((t) => t.id).toList();

  void open(List<String> names) {
    for (final n in names) {
      ws.openSession(TestSession(n));
    }
  }

  group('pinning', () {
    test('a pinned tab goes to the front, after the home tab', () {
      open(['a', 'b', 'c']);
      ws.setPinned('tab-c', true);
      expect(ids(ws.mainWindow), ['home', 'tab-c', 'tab-a', 'tab-b']);
      expect(ws.tabById('tab-c')!.pinned, isTrue);
      expect(ws.tabById('tab-a')!.pinned, isFalse);
    });

    test('the pinned tabs keep the order in which they were pinned', () {
      open(['a', 'b', 'c', 'd']);
      ws.setPinned('tab-c', true);
      ws.setPinned('tab-a', true);
      expect(ids(ws.mainWindow), ['home', 'tab-c', 'tab-a', 'tab-b', 'tab-d']);
    });

    test('unpinning puts the tab at the front of the others', () {
      open(['a', 'b', 'c']);
      ws.setPinned('tab-b', true);
      ws.setPinned('tab-c', true);
      ws.setPinned('tab-b', false);
      expect(ids(ws.mainWindow), ['home', 'tab-c', 'tab-b', 'tab-a']);
      expect(ws.tabById('tab-b')!.pinned, isFalse);
    });

    test('the home tab and tabs that are not sessions cannot be pinned', () {
      final session = TestSession('a');
      ws.openSession(session);
      ws.openCamera(session, title: 'Camera', onClose: () {});
      ws.setPinned('home', true);
      ws.setPinned('camera-a', true);
      expect(ws.tabById('home')!.pinned, isFalse);
      expect(ws.tabById('camera-a')!.pinned, isFalse);
    });

    test('a tab that is told what it already is does not move', () {
      open(['a', 'b']);
      ws.setPinned('tab-b', false);
      expect(ids(ws.mainWindow), ['home', 'tab-a', 'tab-b']);
    });

    test('a pinned tab can be moved among the pinned ones, and no further', () {
      open(['a', 'b', 'c', 'd']);
      ws.setPinned('tab-a', true);
      ws.setPinned('tab-b', true);
      ws.reorderTab('tab-b', 1);
      expect(ids(ws.mainWindow), ['home', 'tab-b', 'tab-a', 'tab-c', 'tab-d']);
      ws.reorderTab('tab-b', 4);
      expect(ids(ws.mainWindow), ['home', 'tab-a', 'tab-b', 'tab-c', 'tab-d']);
      ws.reorderTab('tab-a', 0);
      expect(ids(ws.mainWindow).first, 'home');
    });

    test('a tab that is not pinned stays behind the pinned ones', () {
      open(['a', 'b', 'c']);
      ws.setPinned('tab-a', true);
      ws.reorderTab('tab-c', 1);
      expect(ids(ws.mainWindow), ['home', 'tab-a', 'tab-c', 'tab-b']);
    });

    test('the camera of a pinned session is not among the pinned tabs', () {
      final session = TestSession('a');
      ws.openSession(session);
      ws.openSession(TestSession('b'));
      ws.setPinned('tab-a', true);
      ws.openCamera(session, title: 'Camera', onClose: () {});
      expect(ids(ws.mainWindow), ['home', 'tab-a', 'camera-a', 'tab-b']);
    });

    test('a pinned tab moved to another window stays pinned, and first there', () async {
      open(['a', 'b', 'c']);
      ws.setPinned('tab-c', true);
      final other = (await ws.detachTab('tab-a'))!;
      ws.openSession(TestSession('d'), viewId: other.viewId);
      await ws.moveTab('tab-c', other.viewId);
      expect(ids(other), ['tab-c', 'tab-a', 'tab-d']);
      expect(ws.tabById('tab-c')!.pinned, isTrue);
      await ws.moveTab('tab-b', other.viewId, index: 0);
      expect(ids(other), ['tab-c', 'tab-b', 'tab-a', 'tab-d']);
    });

    test('a tab listens to its own pin', () {
      open(['a']);
      final tab = ws.tabById('tab-a')!;
      var heard = 0;
      tab.addListener(() => heard++);
      ws.setPinned('tab-a', true);
      ws.setPinned('tab-a', true);
      ws.setPinned('tab-a', false);
      expect(heard, 2);
    });
  });

  group('closing around pinned tabs', () {
    test('closing the others leaves the pinned ones and the home tab', () async {
      open(['a', 'b', 'c', 'd']);
      ws.setPinned('tab-a', true);
      await ws.closeOtherTabs('tab-c');
      expect(ids(ws.mainWindow), ['home', 'tab-a', 'tab-c']);
    });

    test('closing the others from a pinned tab closes every tab that is not pinned', () async {
      open(['a', 'b', 'c']);
      ws.setPinned('tab-a', true);
      ws.setPinned('tab-b', true);
      await ws.closeOtherTabs('tab-a');
      expect(ids(ws.mainWindow), ['home', 'tab-a', 'tab-b']);
    });

    test('closing to the right closes what is after the tab, except pinned tabs', () async {
      open(['a', 'b', 'c', 'd']);
      ws.setPinned('tab-a', true);
      await ws.closeTabsToRight('tab-b');
      expect(ids(ws.mainWindow), ['home', 'tab-a', 'tab-b']);
    });

    test('closing to the right of the last tab closes nothing', () async {
      open(['a', 'b']);
      expect(ws.closableTabsToRight('tab-b'), isEmpty);
      await ws.closeTabsToRight('tab-b');
      expect(ids(ws.mainWindow), ['home', 'tab-a', 'tab-b']);
    });

    test('the sessions of the tabs that close are ended, those that stay are not', () async {
      final a = TestSession('a');
      final b = TestSession('b');
      final c = TestSession('c');
      ws
        ..openSession(a)
        ..openSession(b)
        ..openSession(c);
      ws.setPinned('tab-a', true);
      await ws.closeTabsToRight('tab-b');
      expect(a.closed, isFalse);
      expect(b.closed, isFalse);
      expect(c.closed, isTrue);
    });

    test('a pinned tab can still be closed by asking for it', () async {
      final a = TestSession('a');
      ws.openSession(a);
      ws.setPinned('tab-a', true);
      await ws.closeTab('tab-a');
      expect(a.closed, isTrue);
      expect(ids(ws.mainWindow), ['home']);
    });

    test('closing the window ends pinned sessions too', () async {
      final a = TestSession('a');
      ws.openSession(a);
      ws.setPinned('tab-a', true);
      await ws.closeWindowNow(ws.mainWindow.viewId);
      expect(a.closed, isTrue);
    });
  });

  group('remembering what was pinned', () {
    test('the device is remembered when its tab is pinned, and forgotten when it is not', () {
      final memory = TabPinMemory.instance = TabPinMemory();
      ws.openSession(TestSession('a', peerId: 'office-pc'));
      ws.setPinned('tab-a', true);
      expect(memory.isPinned('office-pc'), isTrue);
      ws.setPinned('tab-a', false);
      expect(memory.isPinned('office-pc'), isFalse);
    });

    test('the next connection to a pinned device opens pinned, in front', () {
      TabPinMemory.instance = TabPinMemory(initial: {'office-pc'});
      open(['x', 'y']);
      ws.openSession(TestSession('a', peerId: 'office-pc'));
      expect(ids(ws.mainWindow), ['home', 'tab-a', 'tab-x', 'tab-y']);
      expect(ws.tabById('tab-a')!.pinned, isTrue);
    });

    test('so does a second device that was pinned, after the first', () {
      TabPinMemory.instance = TabPinMemory(initial: {'office-pc', 'home-mac'});
      ws.openSession(TestSession('a', peerId: 'office-pc'));
      open(['x']);
      ws.openSession(TestSession('b', peerId: 'home-mac'));
      expect(ids(ws.mainWindow), ['home', 'tab-a', 'tab-b', 'tab-x']);
    });

    test('a device that was not pinned opens as usual', () {
      TabPinMemory.instance = TabPinMemory(initial: {'office-pc'});
      ws.openSession(TestSession('a', peerId: 'home-mac'));
      expect(ws.tabById('tab-a')!.pinned, isFalse);
    });

    test('a second connection to a device that is open is an extra, not pinned', () {
      TabPinMemory.instance = TabPinMemory(initial: {'office-pc'});
      ws.openSession(TestSession('a', peerId: 'office-pc'));
      ws.openSession(TestSession('b', peerId: 'Office-PC'));
      expect(ws.tabById('tab-a')!.pinned, isTrue);
      expect(ws.tabById('tab-b')!.pinned, isFalse);
    });

    test('a connection that is over does not count as the device being open', () {
      TabPinMemory.instance = TabPinMemory(initial: {'office-pc'});
      ws.openSession(
        TestSession(
          'a',
          peerId: 'office-pc',
          state: const SessionState(SessionStateKind.closed, closeReason: 'remote'),
        ),
      );
      ws.openSession(TestSession('b', peerId: 'office-pc'));
      expect(ws.tabById('tab-b')!.pinned, isTrue);
    });

    test('without a memory the pin is only for the tab', () {
      open(['a']);
      ws.setPinned('tab-a', true);
      expect(ws.tabById('tab-a')!.pinned, isTrue);
    });
  });

  group('taking the place of another tab', () {
    test('the new tab sits where the old one was, pinned like it, and the old one closes', () async {
      final old = TestSession('a', peerId: 'office-pc');
      ws.openSession(old);
      open(['b', 'c']);
      ws.setPinned('tab-a', true);
      ws.renameTab('tab-a', 'Work PC');
      ws.openSession(TestSession('d', peerId: 'office-pc'));
      await ws.replaceTab('tab-a', 'tab-d');
      expect(ids(ws.mainWindow), ['home', 'tab-d', 'tab-b', 'tab-c']);
      final next = ws.tabById('tab-d')!;
      expect(next.pinned, isTrue);
      expect(next.title, 'Work PC');
      expect(ws.mainWindow.activeTabId, 'tab-d');
      expect(old.closed, isTrue);
    });

    test('a tab that was not pinned and had no name of its own passes nothing on', () async {
      open(['a', 'b']);
      ws.openSession(TestSession('c', peerName: 'Third'));
      await ws.replaceTab('tab-a', 'tab-c');
      expect(ids(ws.mainWindow), ['home', 'tab-c', 'tab-b']);
      expect(ws.tabById('tab-c')!.pinned, isFalse);
      expect(ws.tabById('tab-c')!.title, 'Third');
    });
  });

  group('the memory file', () {
    late Directory directory;

    setUp(() => directory = Directory.systemTemp.createTempSync('tab-pin-memory-'));
    tearDown(() => directory.deleteSync(recursive: true));

    test('what was pinned is there after a restart', () async {
      final first = await TabPinMemory.open(directory.path);
      expect(first.isPinned('office-pc'), isFalse);
      first.remember('office-pc', pinned: true);
      first.remember('home-mac', pinned: true);
      first.remember('home-mac', pinned: false);
      await first.saved;
      final second = await TabPinMemory.open(directory.path);
      expect(second.isPinned('office-pc'), isTrue);
      expect(second.isPinned('home-mac'), isFalse);
    });

    test('the same device is the same whatever the case and the spaces around it', () {
      final memory = TabPinMemory()..remember(' Office-PC ', pinned: true);
      expect(memory.isPinned('office-pc'), isTrue);
    });

    test('a file that is not ours is read as nothing pinned, and replaced by the first pin', () async {
      File('${directory.path}/${TabPinMemory.fileName}').writeAsStringSync('not json {');
      final memory = await TabPinMemory.open(directory.path);
      expect(memory.isPinned('a'), isFalse);
      memory.remember('a', pinned: true);
      await memory.saved;
      expect((await TabPinMemory.open(directory.path)).isPinned('a'), isTrue);
    });

    test('entries that are not device IDs are skipped', () async {
      File('${directory.path}/${TabPinMemory.fileName}').writeAsStringSync(
        '{"pinned": ["a", 7, "", null, ["b"]]}',
      );
      final memory = await TabPinMemory.open(directory.path);
      expect(memory.isPinned('a'), isTrue);
      expect(memory.isPinned('7'), isFalse);
    });

    test('a pin that cannot be saved is kept for the run', () async {
      final memory = TabPinMemory(
        file: File('${directory.path}/missing/dir/${TabPinMemory.fileName}'),
      );
      memory.remember('a', pinned: true);
      await memory.saved;
      expect(memory.isPinned('a'), isTrue);
    });
  });
}
