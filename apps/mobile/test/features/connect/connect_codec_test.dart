import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/connect/connect_flow.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/harness.dart';
import 'settle.dart';

/// Writes down every request, then connects as the mock does.
class _SpyClient extends MockKubeDeskClient {
  _SpyClient(MockOptions options) : super(options: options);

  final List<ConnectRequest> requests = [];

  @override
  Future<RemoteSession> connect(ConnectRequest request, {String viewerName = 'You'}) {
    requests.add(request);
    return super.connect(request, viewerName: viewerName);
  }
}

class _Host extends StatelessWidget {
  const _Host(this.request);

  final ConnectRequest request;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: FilledButton(
        onPressed: () => unawaited(ConnectFlow.run(context, request)),
        child: const Text('go'),
      ),
    ),
  );
}

Future<_SpyClient> _connect(
  WidgetTester tester,
  ConnectRequest request, {
  MobilePrefs? prefs,
  String? failFirst,
}) async {
  late _SpyClient client;
  await pumpMobileApp(
    tester,
    _Host(request),
    prefs: prefs,
    createClient: (options) => client = _SpyClient(options),
  );
  if (failFirst != null) client.failNextConnect(KdError(failFirst));
  await tester.tap(find.text('go'));
  await settle(tester);
  return client;
}

void main() {
  setUp(() => ConnectFlow.running.value = false);

  testWidgets('a connection to a device with a saved codec asks for it', (tester) async {
    final prefs = MobilePrefs();
    await prefs.setVideoCodec('office-pc', VideoCodec.vp9);
    final client = await _connect(tester, const ConnectRequest(peerId: 'office-pc'), prefs: prefs);
    expect(client.requests.single.preferredVideoCodec, VideoCodec.vp9);
    final session = client.mockSessions.single;
    expect(session.preferredVideoCodec, VideoCodec.vp9);
    expect(session.currentStats.codec, 'VP9');
  });

  testWidgets('the device is found whatever the case and the spaces', (tester) async {
    final prefs = MobilePrefs();
    await prefs.setVideoCodec('office-pc', VideoCodec.vp9);
    final client = await _connect(
      tester,
      const ConnectRequest(peerId: ' Office-PC '),
      prefs: prefs,
    );
    expect(client.requests.single.preferredVideoCodec, VideoCodec.vp9);
  });

  testWidgets('a device without a saved codec, or after auto, connects on auto', (tester) async {
    final prefs = MobilePrefs();
    await prefs.setVideoCodec('another-pc', VideoCodec.vp9);
    await prefs.setVideoCodec('office-pc', VideoCodec.h264);
    await prefs.setVideoCodec('office-pc', VideoCodec.auto);
    final client = await _connect(tester, const ConnectRequest(peerId: 'office-pc'), prefs: prefs);
    expect(client.requests.single.preferredVideoCodec, VideoCodec.auto);
  });

  testWidgets('a request that names its own codec keeps it', (tester) async {
    final prefs = MobilePrefs();
    await prefs.setVideoCodec('office-pc', VideoCodec.vp9);
    final client = await _connect(
      tester,
      const ConnectRequest(peerId: 'office-pc', preferredVideoCodec: VideoCodec.h264),
      prefs: prefs,
    );
    expect(client.requests.single.preferredVideoCodec, VideoCodec.h264);
  });

  testWidgets('the retry after a failure asks for the same codec', (tester) async {
    final prefs = MobilePrefs();
    await prefs.setVideoCodec('office-pc', VideoCodec.vp9);
    final client = await _connect(
      tester,
      const ConnectRequest(peerId: 'office-pc'),
      prefs: prefs,
      failFirst: KdErrorCode.network,
    );
    await tester.tap(find.text('Retry'));
    await settle(tester);
    expect(client.requests.map((r) => r.preferredVideoCodec), [VideoCodec.vp9, VideoCodec.vp9]);
  });
}
