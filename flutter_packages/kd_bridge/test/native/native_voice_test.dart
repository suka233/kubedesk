import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/src/native/native_voice.dart';

String state(int id, String phase) => jsonEncode({
  'id': id,
  'phase': phase,
  'local_muted': false,
  'peer_muted': false,
  'end_reason': null,
});

void main() {
  test('native host and viewer routes preserve call IDs and lifecycle', () async {
    final requests = <Map<String, dynamic>>[];
    final refresh = Completer<String>();
    final bridge = NativeVoice((request) async {
      final value = jsonDecode(request) as Map<String, dynamic>;
      requests.add(value);
      return value['voice']['action'] == 'state' ? await refresh.future : 'null';
    });
    addTearDown(bridge.dispose);
    final hosted = bridge.sessionVoice('same', hosted: true);
    final viewer = bridge.sessionVoice('same');
    final oldRefresh = hosted.refresh();
    final incoming = bridge.incomingVoiceCalls.first;
    bridge.receive('same', hosted: true, json: state(21, 'incoming'));
    expect((await incoming).callId, 21);
    refresh.complete(state(0, 'idle'));
    expect((await oldRefresh)!.phase, VoicePhase.incoming);
    expect(viewer.state, isNull);
    await hosted.answer(21);
    expect(requests.last['hosted'], isTrue);
    expect(requests.last['voice'], {'action': 'answer', 'id': 21});
    bridge.ended('same', hosted: true);
    expect(hosted.state!.endReason, VoiceEndReason.disconnected);
  });
}
