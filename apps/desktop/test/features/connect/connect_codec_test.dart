import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/shell/codec_memory.dart';

import '../home/_harness.dart';

Future<void> _connect(WidgetTester tester, ConnectRequest request) async {
  unawaited(ConnectFlow.run(tester.element(find.byType(HomePage)), request));
  await settle(tester);
}

void main() {
  tearDown(() => CodecMemory.instance = null);

  testWidgets('a connection to a device with a saved codec asks for it', (tester) async {
    CodecMemory.instance = CodecMemory(initial: const {'demo': VideoCodec.h264});
    final env = await createEnv(tester);
    await pumpApp(tester, const HomePage());
    await _connect(tester, const ConnectRequest(peerId: 'demo'));
    expect(env.client.requests.single.preferredVideoCodec, VideoCodec.h264);
    final session = env.workspace.mainWindow.tabs.last.session!;
    expect(session.preferredVideoCodec, VideoCodec.h264);
    expect(session.currentStats.codec, 'H264');
  });

  testWidgets('the device is found whatever the case and the spaces', (tester) async {
    CodecMemory.instance = CodecMemory(initial: const {'demo': VideoCodec.hevc});
    final env = await createEnv(tester);
    await pumpApp(tester, const HomePage());
    await _connect(tester, const ConnectRequest(peerId: ' DEMO '));
    expect(env.client.requests.single.preferredVideoCodec, VideoCodec.hevc);
  });

  testWidgets('a device without a saved codec, or after auto, connects on auto', (tester) async {
    final memory = CodecMemory.instance = CodecMemory(initial: const {'other': VideoCodec.vp9});
    final env = await createEnv(tester);
    await pumpApp(tester, const HomePage());
    await _connect(tester, const ConnectRequest(peerId: 'demo'));
    expect(env.client.requests.single.preferredVideoCodec, VideoCodec.auto);

    memory.remember('demo', VideoCodec.h264);
    memory.remember('demo', VideoCodec.auto);
    ConnectFlow.running.value = false;
    await _connect(tester, const ConnectRequest(peerId: 'demo'));
    expect(env.client.requests.last.preferredVideoCodec, VideoCodec.auto);
  });

  testWidgets('without a memory in the process the request is left alone', (tester) async {
    final env = await createEnv(tester);
    await pumpApp(tester, const HomePage());
    await _connect(tester, const ConnectRequest(peerId: 'demo'));
    expect(env.client.requests.single.preferredVideoCodec, VideoCodec.auto);
  });

  testWidgets('a request that names its own codec keeps it', (tester) async {
    CodecMemory.instance = CodecMemory(initial: const {'demo': VideoCodec.h264});
    final env = await createEnv(tester);
    await pumpApp(tester, const HomePage());
    await _connect(
      tester,
      const ConnectRequest(peerId: 'demo', preferredVideoCodec: VideoCodec.vp9),
    );
    expect(env.client.requests.single.preferredVideoCodec, VideoCodec.vp9);
  });

  testWidgets('the retry after a failure asks for the same codec', (tester) async {
    CodecMemory.instance = CodecMemory(initial: const {'demo': VideoCodec.h264});
    final env = await createEnv(tester);
    await pumpApp(tester, const HomePage());
    env.client.failNextConnect(const KdError(KdErrorCode.network));
    await _connect(tester, const ConnectRequest(peerId: 'demo'));
    await tester.tap(find.text('Retry'));
    await settle(tester);
    expect(env.client.requests, hasLength(2));
    expect(env.client.requests.map((r) => r.preferredVideoCodec), [
      VideoCodec.h264,
      VideoCodec.h264,
    ]);
  });
}
