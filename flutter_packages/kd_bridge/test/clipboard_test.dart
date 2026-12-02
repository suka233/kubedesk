import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

Uint8List pixelPng() => base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jQ1cAAAAASUVORK5CYII=',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('clipboard snapshots compare by value and cannot be mutated', () {
    final bytes = pixelPng();
    final png = ClipboardPng(bytes);
    bytes[0] = 0;
    expect(png, ClipboardPng(pixelPng()));
    expect(png.hashCode, ClipboardPng(pixelPng()).hashCode);
    expect(() => png.bytes[0] = 0, throwsUnsupportedError);
    expect(const ClipboardContent.text('你好'), const ClipboardText('你好'));
  });

  test('app-managed mock simulates text and PNG and honors its switch', () async {
    final mock = MockClipboardSync(appManaged: true);
    addTearDown(mock.dispose);
    final ClipboardSync clipboard = mock;
    final received = <ClipboardContent>[];
    final subscription = clipboard.incoming.listen(received.add);
    addTearDown(subscription.cancel);
    expect(clipboard.appManaged, isTrue);
    expect(clipboard.enabled, isFalse);
    mock.simulateReceived('ignored');
    await expectLater(
      clipboard.send(const ClipboardContent.text('off')),
      throwsA(isA<KdError>().having((error) => error.code, 'code', KdErrorCode.permissionDenied)),
    );
    await clipboard.setEnabled(true);
    mock.simulateReceived('example\ntext');
    mock.simulateReceivedImage(pixelPng());
    await clipboard.send(ClipboardContent.png(pixelPng()));
    expect(clipboard.last?.direction, ClipboardDirection.sent);
    expect(clipboard.last?.kind, ClipboardKind.image);
    await Future<void>.delayed(Duration.zero);
    expect(received, [const ClipboardContent.text('example\ntext'), ClipboardPng(pixelPng())]);
  });

  test('desktop mock has no app-managed content stream', () async {
    final mock = MockClipboardSync();
    final ClipboardSync clipboard = mock;
    final received = clipboard.incoming.toList();
    mock.simulateReceived('desktop');
    expect(clipboard.appManaged, isFalse);
    expect(clipboard.last?.summary, 'desktop');
    await expectLater(
      clipboard.send(const ClipboardContent.text('desktop')),
      throwsA(isA<KdError>()),
    );
    mock.dispose();
    expect(await received, isEmpty);
  });

  test(
    'system image channel reads and writes binary PNG and returns null for empty clips',
    () async {
      const channel = MethodChannel('com.usekube.kubedesk/clipboard_images');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Uint8List? written;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'readPng':
            return written;
          case 'writePng':
            written = call.arguments as Uint8List;
            return null;
          default:
            fail('Unexpected method ${call.method}');
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      expect(await SystemClipboardImages.readPng(), isNull);
      final png = pixelPng();
      await SystemClipboardImages.writePng(png);
      expect(written, png);
      expect(await SystemClipboardImages.readPng(), png);
    },
  );
}
