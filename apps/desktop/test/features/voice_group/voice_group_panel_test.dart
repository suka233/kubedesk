import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/collaboration/participant_style.dart';
import 'package:kubedesk_desktop/features/collaboration/voice_marks.dart';

import '_group_harness.dart';

final _section = find.byKey(const ValueKey('voice-panel-section'));
final _title = find.byKey(const ValueKey('voice-panel-title'));
final _join = find.byKey(const ValueKey('voice-panel-join'));
final _localOut = find.byKey(const ValueKey('voice-panel-local-out'));
final _mute = find.descendant(of: _section, matching: find.byKey(const ValueKey('voice-mute')));
final _leave = find.descendant(
  of: _section,
  matching: find.byKey(const ValueKey('voice-hang-up')),
);

Future<void> _openPanel(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('collab-button')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

String _text(Finder finder, WidgetTester tester) => tester.widget<Text>(finder).data!;

Finder _rowOf(int id) => find.byKey(ValueKey('collab-row-$id'));

void main() {
  group('the voice marks on the rows of the roster', () {
    testWidgets('say who talks, who is in the call and who is muted', (tester) async {
      final s = await pumpGroup(tester, others: 3);
      s.room
        ..simulateVoiceJoin(s.ids[0])
        ..simulateVoiceJoin(s.ids[1])
        ..simulateVoiceJoin(s.ids[2])
        ..simulateVoiceLevel(s.ids[0], 0.08)
        ..simulateVoiceMute(s.ids[2], true);
      await settleGroup(tester);
      await _openPanel(tester);

      Finder mark(int id, String key) =>
          find.descendant(of: _rowOf(id), matching: find.byKey(ValueKey('voice-state-$key')));
      expect(mark(s.ids[0], 'live-talking'), findsOneWidget);
      expect(
        find.descendant(of: mark(s.ids[0], 'live-talking'), matching: find.byType(VoiceWave)),
        findsOneWidget,
      );
      expect(mark(s.ids[1], 'live'), findsOneWidget);
      expect(
        find.descendant(of: mark(s.ids[1], 'live'), matching: find.byIcon(Icons.mic_rounded)),
        findsOneWidget,
      );
      expect(mark(s.ids[2], 'muted'), findsOneWidget);
      expect(
        find.descendant(of: mark(s.ids[2], 'muted'), matching: find.byIcon(Icons.mic_off_rounded)),
        findsOneWidget,
      );
      // This viewer is not in the call: no mark on the row.
      expect(
        find.descendant(
          of: _rowOf(s.me),
          matching: find.byWidgetPredicate(
            (w) => w.key.toString().contains('voice-state-'),
          ),
        ),
        findsNothing,
      );
    });

    testWidgets('are read out with the role', (tester) async {
      final s = await pumpGroup(tester, others: 3);
      s.room
        ..simulateVoiceJoin(s.ids[0])
        ..simulateVoiceJoin(s.ids[1])
        ..simulateVoiceJoin(s.ids[2])
        ..simulateVoiceLevel(s.ids[0], 0.08)
        ..simulateVoiceMute(s.ids[2], true);
      await settleGroup(tester);
      await _openPanel(tester);
      final handle = tester.ensureSemantics();
      String read(int id) => tester.getSemantics(_rowOf(id)).label;
      expect(read(s.ids[0]), startsWith('Mia Chen, Viewing, Talking'));
      expect(read(s.ids[1]), startsWith('Ben Okafor, Viewing, In the call'));
      expect(read(s.ids[2]), startsWith('Ada Lin, Viewing, Muted'));
      // Somebody who is not in the call has no state to read.
      s.room.simulateVoiceLeave(s.ids[1]);
      await settleGroup(tester);
      expect(read(s.ids[1]), startsWith('Ben Okafor, Viewing\n'));
      handle.dispose();
    });

    testWidgets('tell what they mean when the pointer rests on them', (tester) async {
      final s = await pumpGroup(tester);
      s.room
        ..simulateVoiceJoin(s.ids[0])
        ..simulateVoiceMute(s.ids[0], true);
      await settleGroup(tester);
      await _openPanel(tester);
      final mark = find.descendant(
        of: _rowOf(s.ids[0]),
        matching: find.byKey(const ValueKey('voice-state-muted')),
      );
      expect(
        tester.widget<Tooltip>(find.ancestor(of: mark, matching: find.byType(Tooltip))).message,
        'Muted',
      );
    });

    testWidgets('do not shift the row when somebody starts to talk', (tester) async {
      final s = await pumpGroup(tester);
      s.room.simulateVoiceJoin(s.ids[0]);
      await settleGroup(tester);
      await _openPanel(tester);
      final before = tester.getRect(_rowOf(s.ids[0]));
      final name = tester.getRect(
        find.descendant(of: _rowOf(s.ids[0]), matching: find.text('Mia Chen')),
      );
      s.room.simulateVoiceLevel(s.ids[0], 0.08);
      await settleGroup(tester);
      expect(tester.getRect(_rowOf(s.ids[0])), before);
      expect(
        tester.getRect(find.descendant(of: _rowOf(s.ids[0]), matching: find.text('Mia Chen'))),
        name,
      );
    });
  });

  group('the voice part of the roster', () {
    testWidgets('is not there while nobody is in a call', (tester) async {
      await pumpGroup(tester);
      await _openPanel(tester);
      expect(_section, findsNothing);
    });

    testWidgets('invites to join while others are in the call', (tester) async {
      final s = await pumpGroup(tester);
      s.room
        ..simulateVoiceJoin(s.ids[0])
        ..simulateVoiceJoin(s.ids[1]);
      await settleGroup(tester);
      await _openPanel(tester);
      expect(_text(_title, tester), 'Voice call in progress, 2 people');
      expect(_join, findsOneWidget);
      expect(find.descendant(of: _join, matching: find.text('Join voice')), findsOne);
      expect(_mute, findsNothing);
      // The computer is not in it, and says so.
      expect(_text(_localOut, tester), 'This computer has not joined the voice call');

      await tester.tap(_join);
      await settleGroup(tester);
      expect(s.voice.log, ['call']);
      expect(_text(_title, tester), 'You are in the voice call, 3 people');
      expect(_join, findsNothing);
    });

    testWidgets('has the mute switch and the way out once this side is in', (tester) async {
      final s = await pumpGroup(tester);
      s.room.simulateVoiceJoin(s.ids[0]);
      await settleGroup(tester);
      await _openPanel(tester);
      await tester.tap(_join);
      await settleGroup(tester);
      expect(_mute, findsOneWidget);
      expect(_leave, findsOneWidget);

      await tester.tap(_mute);
      await settleGroup(tester);
      expect(s.voice.log, ['call', 'mute 1 true']);
      expect(s.state.self!.voiceMuted, isTrue);
      // The row of this viewer shows it, and so does the switch.
      expect(
        find.descendant(
          of: _rowOf(s.me),
          matching: find.byKey(const ValueKey('voice-state-muted')),
        ),
        findsOneWidget,
      );
      expect(find.descendant(of: _mute, matching: find.byIcon(Icons.mic_off_rounded)), findsOne);

      await tester.tap(_mute);
      await settleGroup(tester);
      expect(s.voice.log.last, 'mute 1 false');
      expect(find.descendant(of: _mute, matching: find.byIcon(Icons.mic_rounded)), findsOne);

      await tester.tap(_leave);
      await settleGroup(tester);
      expect(s.voice.log.last, 'hangUp 1');
      // The call goes on for Mia: the invitation is back.
      expect(_text(_title, tester), 'Voice call in progress, 1 person');
      expect(_join, findsOneWidget);
    });

    testWidgets('goes when the last person has left', (tester) async {
      final s = await pumpGroup(tester);
      s.room.simulateVoiceJoin(s.ids[0]);
      await settleGroup(tester);
      await _openPanel(tester);
      expect(_section, findsOneWidget);
      s.room.simulateVoiceLeave(s.ids[0]);
      await settleGroup(tester);
      expect(_section, findsNothing);
    });

    testWidgets('does not say the computer has not joined once it has', (tester) async {
      final s = await pumpGroup(tester);
      s.room
        ..simulateVoiceJoin(s.ids[0])
        ..simulateVoiceJoin(0);
      await settleGroup(tester);
      await _openPanel(tester);
      expect(_text(_title, tester), 'Voice call in progress, 2 people');
      expect(_localOut, findsNothing);

      s.room.simulateVoiceLeave(0);
      await settleGroup(tester);
      expect(_localOut, findsOneWidget);
    });

    testWidgets('only says so without the permission to talk: no buttons', (tester) async {
      final s = await pumpGroup(tester, voiceAllowed: false);
      s.room.simulateVoiceJoin(s.ids[0]);
      await settleGroup(tester);
      await _openPanel(tester);
      expect(_text(_title, tester), 'Voice call in progress, 1 person');
      expect(_localOut, findsOneWidget);
      expect(_join, findsNothing);
      expect(
        find.descendant(of: _section, matching: find.byType(ButtonStyleButton)),
        findsNothing,
      );
      expect(find.descendant(of: _section, matching: find.byType(InkWell)), findsNothing);
    });

    testWidgets('can be reached with the keyboard', (tester) async {
      final s = await pumpGroup(tester);
      s.room.simulateVoiceJoin(s.ids[0]);
      await settleGroup(tester);
      await _openPanel(tester);
      // The roster opens on its first button, which comes after the voice part.
      // Stepping back reaches the buttons of the voice part.
      bool onJoin() {
        final focus = FocusManager.instance.primaryFocus?.context;
        if (focus == null) return false;
        var found = false;
        focus.visitAncestorElements((e) {
          found = found || e.widget.key == const ValueKey('voice-panel-join');
          return !found;
        });
        return found;
      }

      for (var i = 0; i < 6 && !onJoin(); i++) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
      }
      expect(onJoin(), isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settleGroup(tester);
      expect(s.voice.log, ['call']);
    });

    testWidgets('speaks Chinese', (tester) async {
      final s = await pumpGroup(tester, locale: const Locale('zh'));
      s.room.simulateVoiceJoin(s.ids[0]);
      await settleGroup(tester);
      await _openPanel(tester);
      expect(_text(_title, tester), '语音进行中，1 人');
      expect(_text(_localOut, tester), '本机未加入语音');
      expect(find.descendant(of: _join, matching: find.text('加入语音')), findsOne);
      await tester.tap(_join);
      await settleGroup(tester);
      expect(_text(_title, tester), '你在语音中，2 人');
    });

    for (final brightness in Brightness.values) {
      testWidgets('fits the roster in both languages (${brightness.name})', (tester) async {
        for (final locale in const [Locale('en'), Locale('zh')]) {
          final s = await pumpGroup(tester, brightness: brightness, locale: locale, others: 4);
          s.room
            ..simulateVoiceJoin(s.ids[0])
            ..simulateVoiceJoin(s.ids[1])
            ..simulateVoiceMute(s.ids[1], true)
            ..simulateVoiceJoin(s.ids[2])
            ..simulateVoiceLevel(s.ids[2], 0.1);
          await settleGroup(tester);
          await _openPanel(tester);
          expect(tester.takeException(), isNull, reason: 'not joined, ${locale.languageCode}');
          await tester.tap(_join);
          await settleGroup(tester);
          expect(tester.takeException(), isNull, reason: 'joined, ${locale.languageCode}');
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 1));
        }
      });
    }
  });
}
