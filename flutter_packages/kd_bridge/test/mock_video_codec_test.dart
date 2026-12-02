import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  const request = ConnectRequest(peerId: 'example-device');

  test('an available codec can be selected and auto restores the initial codec', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    final session = await client.connect(request);
    expect(session.supportsVideoCodecSwitch, isTrue);
    expect(
      session.availableVideoCodecs,
      containsAll([VideoCodec.vp9, VideoCodec.h264, VideoCodec.hevc]),
    );
    expect(session.availableVideoCodecs, isNot(contains(VideoCodec.auto)));
    expect(session.preferredVideoCodec, VideoCodec.auto);
    expect(session.currentStats.codec, 'VP9');
    expect(await session.setPreferredVideoCodec(VideoCodec.hevc), VideoCodecSwitchResult.sent);
    expect(session.preferredVideoCodec, VideoCodec.hevc);
    expect(session.currentStats.codec, 'H265');
    expect(await session.setPreferredVideoCodec(VideoCodec.auto), VideoCodecSwitchResult.sent);
    expect(session.currentStats.codec, 'VP9');
  });

  test('a legacy host applies a preference supplied to the next connection', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test(videoCodecSwitch: false));
    addTearDown(client.dispose);
    final session = await client.connect(request);
    expect(session.supportsVideoCodecSwitch, isFalse);
    expect(
      await session.setPreferredVideoCodec(VideoCodec.h264),
      VideoCodecSwitchResult.nextConnection,
    );
    expect(session.preferredVideoCodec, VideoCodec.h264);
    expect(session.currentStats.codec, 'VP9');
    final next = request.copyWith(preferredVideoCodec: session.preferredVideoCodec);
    expect((await client.connect(next)).currentStats.codec, 'H264');
    expect(
      next.copyWith(preferredVideoCodec: VideoCodec.auto).preferredVideoCodec,
      VideoCodec.auto,
    );
  });

  test('the mock continues recording with a new segment when the codec changes', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    final session = await client.connect(request);
    await session.assistance.startRecording('session.webm');
    expect(await session.setPreferredVideoCodec(VideoCodec.h264), VideoCodecSwitchResult.sent);
    expect(session.assistance.assistanceState.recordingPath, 'session-2.mp4');
    expect(session.currentStats.codec, 'H264');
    expect(await session.setPreferredVideoCodec(VideoCodec.auto), VideoCodecSwitchResult.sent);
    expect(session.assistance.assistanceState.recordingPath, 'session-3.webm');
    await session.assistance.stopRecording();
    expect(session.assistance.assistanceState.recordingPath, isNull);
  });
}
