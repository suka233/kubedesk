import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  test('the demo clock shows the same wall time on every machine', () {
    final options = MockOptions.demo(elapsed: () => const Duration(minutes: 3));
    final now = options.now();
    expect(now.isUtc, isFalse);
    expect((now.year, now.month, now.day), (2026, 11, 24));
    expect((now.hour, now.minute), (10, 11));
  });

  test('demo files are named in the selected language and dated from the demo clock', () {
    final now = MockDemo.wallEpoch;
    final zh = MockFileSystem.demo(MockFsFlavor.windows, chinese: true, now: now, user: 'leo');
    final en = MockFileSystem.demo(MockFsFlavor.mac, chinese: false, now: now, user: 'mia');
    expect(zh.home, endsWith(r'\Users\leo'));
    expect(en.home, endsWith('/mia'));
    expect(zh.list(zh.join(zh.home, '图片/发布会素材')).map((e) => e.name), contains('海报 终稿.png'));
    expect(
      en.list(en.join(en.home, 'Pictures/Launch assets')).map((e) => e.name),
      contains('Poster final.png'),
    );
    for (final entry in en.list(en.join(en.home, 'Pictures/Launch assets'))) {
      expect(entry.modified.isAfter(now), isFalse);
    }
  });

  test('a held approval waits until it is granted', () async {
    final client = MockKubeDeskClient(options: MockOptions.demo(stepDelay: Duration.zero));
    addTearDown(client.dispose);
    await client.start(dataDir: '.');
    client.holdNextApproval();
    var connected = false;
    final session = client
        .connect(ConnectRequest(peerId: MockDemo.frontDesk.id))
        .then((session) => connected = true);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(connected, isFalse);
    client.grantApproval();
    await session;
    expect(connected, isTrue);
  });
}
