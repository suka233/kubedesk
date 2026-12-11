import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<MobilePrefs> _load(Map<String, Object> stored) async {
  SharedPreferences.setMockInitialValues(stored);
  return MobilePrefs.load();
}

void main() {
  group('the touch mode of a phone that saved one earlier', () {
    test('without a saved choice it is the touchpad mode', () async {
      expect((await _load({})).touchMode, TouchMode.touchpad);
    });

    test('the touchpad mode is kept', () async {
      expect((await _load({'kd.touchMode': 'touchpad'})).touchMode, TouchMode.touchpad);
    });

    test('the direct mode is kept', () async {
      expect((await _load({'kd.touchMode': 'direct'})).touchMode, TouchMode.direct);
    });

    test('the workspace mode of earlier versions moves to the touchpad mode', () async {
      final prefs = await _load({'kd.touchMode': 'workspace'});
      expect(prefs.touchMode, TouchMode.touchpad);
      // The stored value is rewritten, so that the old name is gone for good.
      await Future<void>.delayed(Duration.zero);
      expect((await SharedPreferences.getInstance()).getString('kd.touchMode'), 'touchpad');
    });

    test('an unknown saved value falls back to the touchpad mode', () async {
      expect((await _load({'kd.touchMode': 'something-else'})).touchMode, TouchMode.touchpad);
    });

    test('only two modes are left', () {
      expect(TouchMode.values, [TouchMode.touchpad, TouchMode.direct]);
    });
  });

  group('the cursor speed', () {
    test('starts at 1.0 and keeps what was saved, within its range', () async {
      expect((await _load({})).pointerSpeed, 1.0);
      expect((await _load({'kd.pointerSpeed': 1.7})).pointerSpeed, 1.7);
      expect((await _load({'kd.pointerSpeed': 9.0})).pointerSpeed, MobilePrefs.maxSpeed);
      expect((await _load({'kd.pointerSpeed': 0.0})).pointerSpeed, MobilePrefs.minSpeed);
    });

    test('is written back', () async {
      final prefs = await _load({});
      await prefs.setPointerSpeed(1.3);
      expect((await SharedPreferences.getInstance()).getDouble('kd.pointerSpeed'), 1.3);
    });
  });

  group('the devices clipboard sync was switched off for', () {
    test('none to begin with', () async {
      expect((await _load({})).clipboardOffFor('office-pc'), isFalse);
    });

    test('a device is remembered, saved and read again', () async {
      final prefs = await _load({});
      await prefs.setClipboardOff('office-pc', true);
      expect(prefs.clipboardOffFor('office-pc'), isTrue);
      expect(prefs.clipboardOffFor('home-pc'), isFalse);
      expect((await SharedPreferences.getInstance()).getStringList('kd.clipboardOff'), [
        'office-pc',
      ]);
      expect((await MobilePrefs.load()).clipboardOffFor('office-pc'), isTrue);
    });

    test('switching it on again forgets the device, also on disk', () async {
      final prefs = await _load({
        'kd.clipboardOff': ['office-pc', 'home-pc'],
      });
      expect(prefs.clipboardOffFor('home-pc'), isTrue);
      await prefs.setClipboardOff('home-pc', false);
      expect(prefs.clipboardOffFor('home-pc'), isFalse);
      expect(prefs.clipboardOffFor('office-pc'), isTrue);
      expect((await SharedPreferences.getInstance()).getStringList('kd.clipboardOff'), [
        'office-pc',
      ]);
    });

    test('the ID is compared without case and surrounding spaces', () async {
      final prefs = await _load({});
      await prefs.setClipboardOff(' Office-PC ', true);
      expect(prefs.clipboardOffFor('office-pc'), isTrue);
      expect(prefs.clipboardOffFor('OFFICE-PC'), isTrue);
      await prefs.setClipboardOff('office-pc', false);
      expect(prefs.clipboardOffFor(' Office-PC'), isFalse);
    });

    test('forgetting a device that was not there writes nothing', () async {
      final prefs = await _load({});
      await prefs.setClipboardOff('nobody', false);
      expect((await SharedPreferences.getInstance()).getStringList('kd.clipboardOff'), isNull);
    });
  });

  group('the hint about the changed gestures', () {
    test('is shown until it was, and that is remembered', () async {
      final prefs = await _load({});
      expect(prefs.gestureNoticeSeen, isFalse);
      await prefs.markGestureNoticeSeen();
      expect(prefs.gestureNoticeSeen, isTrue);
      expect((await _load({'kd.gestureNoticeSeen': true})).gestureNoticeSeen, isTrue);
    });
  });

  group('the hint on how a touch mode works', () {
    test('comes up once for each mode, and that is remembered', () async {
      final prefs = await _load({});
      expect(prefs.coachSeen(TouchMode.touchpad), isFalse);
      expect(prefs.coachSeen(TouchMode.direct), isFalse);
      final saving = prefs.markCoachSeen(TouchMode.direct);
      expect(prefs.coachSeen(TouchMode.direct), isTrue, reason: 'at once, before it is written');
      await saving;
      expect(prefs.coachSeen(TouchMode.touchpad), isFalse);

      final again = await MobilePrefs.load();
      expect(again.coachSeen(TouchMode.direct), isTrue);
      expect(again.coachSeen(TouchMode.touchpad), isFalse);
      await again.markCoachSeen(TouchMode.touchpad);
      final both = await MobilePrefs.load();
      expect(both.coachSeen(TouchMode.touchpad), isTrue);
      expect(both.coachSeen(TouchMode.direct), isTrue);
    });

    test('marking it again writes nothing', () async {
      final prefs = await _load({
        'kd.coachSeen': ['touchpad'],
      });
      expect(prefs.coachSeen(TouchMode.touchpad), isTrue);
      await prefs.markCoachSeen(TouchMode.touchpad);
      expect((await SharedPreferences.getInstance()).getStringList('kd.coachSeen'), ['touchpad']);
    });

    test(
      'a phone that showed the notice of the changed gestures showed the touchpad hint',
      () async {
        final prefs = await _load({'kd.gestureNoticeSeen': true});
        expect(prefs.coachSeen(TouchMode.touchpad), isTrue);
        expect(prefs.coachSeen(TouchMode.direct), isFalse);
      },
    );

    test('what was written wins over that guess, and names nobody it does not know', () async {
      final prefs = await _load({
        'kd.gestureNoticeSeen': true,
        'kd.coachSeen': ['direct', 'workspace'],
      });
      expect(prefs.coachSeen(TouchMode.touchpad), isFalse);
      expect(prefs.coachSeen(TouchMode.direct), isTrue);
    });
  });

  group('the video codec picked for a device', () {
    test('none to begin with', () async {
      expect((await _load({})).videoCodecFor('office-pc'), isNull);
    });

    test('a pick is remembered, saved and read again', () async {
      final prefs = await _load({});
      await prefs.setVideoCodec('office-pc', VideoCodec.h264);
      await prefs.setVideoCodec('home-pc', VideoCodec.vp9);
      expect(prefs.videoCodecFor('office-pc'), VideoCodec.h264);
      expect(prefs.videoCodecFor('home-pc'), VideoCodec.vp9);
      expect(prefs.videoCodecFor('nobody'), isNull);

      final again = await MobilePrefs.load();
      expect(again.videoCodecFor('office-pc'), VideoCodec.h264);
      expect(again.videoCodecFor('home-pc'), VideoCodec.vp9);
    });

    test('a new pick replaces the old one', () async {
      final prefs = await _load({});
      await prefs.setVideoCodec('office-pc', VideoCodec.h264);
      await prefs.setVideoCodec('office-pc', VideoCodec.vp9);
      expect((await MobilePrefs.load()).videoCodecFor('office-pc'), VideoCodec.vp9);
    });

    test('auto forgets the device, also on disk', () async {
      final prefs = await _load({});
      await prefs.setVideoCodec('office-pc', VideoCodec.h264);
      await prefs.setVideoCodec('home-pc', VideoCodec.vp9);
      await prefs.setVideoCodec('office-pc', VideoCodec.auto);
      expect(prefs.videoCodecFor('office-pc'), isNull);
      final stored = (await SharedPreferences.getInstance()).getString('kd.videoCodecs')!;
      expect(stored, isNot(contains('office-pc')));
      expect((await MobilePrefs.load()).videoCodecFor('home-pc'), VideoCodec.vp9);

      // The last one takes the whole entry away.
      await prefs.setVideoCodec('home-pc', VideoCodec.auto);
      expect((await SharedPreferences.getInstance()).containsKey('kd.videoCodecs'), isFalse);
    });

    test('auto for a device without a pick writes nothing', () async {
      final prefs = await _load({});
      await prefs.setVideoCodec('office-pc', VideoCodec.auto);
      expect((await SharedPreferences.getInstance()).containsKey('kd.videoCodecs'), isFalse);
    });

    test('the same device is the same whatever the case and the spaces around it', () async {
      final prefs = await _load({});
      await prefs.setVideoCodec(' Office-PC ', VideoCodec.hevc);
      expect(prefs.videoCodecFor('office-pc'), VideoCodec.hevc);
      await prefs.setVideoCodec('OFFICE-PC', VideoCodec.auto);
      expect(prefs.videoCodecFor(' office-pc'), isNull);
    });

    test('what is not a pick is skipped, and text that is not ours is ignored', () async {
      final prefs = await _load({
        'kd.videoCodecs': '{"a": "h264", "b": 7, "c": "vp8", "d": "auto", "e": "H264"}',
      });
      expect(prefs.videoCodecFor('a'), VideoCodec.h264);
      for (final id in ['b', 'c', 'd', 'e']) {
        expect(prefs.videoCodecFor(id), isNull, reason: id);
      }
      expect((await _load({'kd.videoCodecs': 'not json {'})).videoCodecFor('a'), isNull);
      expect((await _load({'kd.videoCodecs': '["h264"]'})).videoCodecFor('a'), isNull);
    });
  });
}
