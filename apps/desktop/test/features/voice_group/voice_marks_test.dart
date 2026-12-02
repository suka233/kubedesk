import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/collaboration/participant_avatar.dart';
import 'package:kubedesk_desktop/features/collaboration/participant_style.dart';
import 'package:kubedesk_desktop/features/collaboration/voice_marks.dart';

import '../session/_harness.dart' show SessionHarness;
import '_group_harness.dart';

const _halo = ValueKey('speaking-halo');
final _mutedBadge = find.byKey(const ValueKey('voice-badge-muted'));

CollaborationParticipant _person(
  int id, {
  bool inVoice = false,
  bool muted = false,
  bool speaking = false,
  CollaborationParticipantKind kind = CollaborationParticipantKind.remote,
}) => CollaborationParticipant(
  id: id,
  displayName: const ['Local', 'Mia Chen', 'Ben Okafor', 'Ada Lin', 'Noah Fischer'][id],
  platform: CollaborationPlatform.windows,
  colorIndex: id - 1,
  kind: kind,
  canInput: true,
  inVoice: inVoice,
  voiceMuted: muted,
  speaking: speaking,
);

final _boundary = GlobalKey();

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  Brightness brightness = Brightness.light,
}) async {
  await tester.pumpWidget(
    SessionHarness(
      brightness: brightness,
      child: Center(
        child: RepaintBoundary(
          key: _boundary,
          child: Padding(padding: const EdgeInsets.all(16), child: child),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// What the avatars look like right now, as bytes.
Future<List<int>> _picture(WidgetTester tester) async => (await tester.runAsync(() async {
  final boundary = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await boundary.toImage();
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return data!.buffer.asUint8List().toList();
}))!;

void main() {
  group('the avatar of a participant in a call', () {
    testWidgets('has the halo while talking, and nothing while listening', (tester) async {
      await _pump(
        tester,
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ParticipantAvatar(person: _person(1, inVoice: true, speaking: true), size: 30),
            ParticipantAvatar(person: _person(2, inVoice: true), size: 30),
            ParticipantAvatar(person: _person(3), size: 30),
          ],
        ),
      );
      expect(find.byKey(_halo), findsOneWidget);
      expect(_mutedBadge, findsNothing);
      expect(find.byKey(const ValueKey('voice-badge-live')), findsNothing);
      expect(
        find.descendant(
          of: find.byType(ParticipantAvatar).first,
          matching: find.byKey(_halo),
        ),
        findsOneWidget,
      );
    });

    testWidgets('has no halo when muted, but the badge of a microphone struck through', (
      tester,
    ) async {
      await _pump(
        tester,
        ParticipantAvatar(person: _person(1, inVoice: true, muted: true, speaking: true), size: 30),
      );
      // Muted and "speaking" is a contradiction that shows as muted.
      expect(find.byKey(_halo), findsNothing);
      expect(_mutedBadge, findsOneWidget);
      expect(find.byIcon(Icons.mic_off_rounded), findsOneWidget);
    });

    testWidgets('has neither without a call, however it reports', (tester) async {
      await _pump(
        tester,
        ParticipantAvatar(person: _person(1, speaking: true, muted: true), size: 30),
      );
      expect(find.byKey(_halo), findsNothing);
      expect(_mutedBadge, findsNothing);
    });

    testWidgets('can be asked not to show the marks', (tester) async {
      await _pump(
        tester,
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ParticipantAvatar(
              person: _person(1, inVoice: true, speaking: true),
              size: 30,
              showVoice: false,
            ),
            ParticipantAvatar(
              person: _person(2, inVoice: true, muted: true),
              size: 30,
              showVoice: false,
            ),
          ],
        ),
      );
      expect(find.byKey(_halo), findsNothing);
      expect(_mutedBadge, findsNothing);
    });

    for (final size in [22.0, 30.0]) {
      testWidgets('keeps the halo within four pixels of the picture ($size)', (tester) async {
        await _pump(
          tester,
          ParticipantAvatar(person: _person(1, inVoice: true, speaking: true), size: size),
        );
        final halo = tester.widget<SpeakingHalo>(find.byType(SpeakingHalo));
        expect(halo.reach, lessThanOrEqualTo(4));
        // It hugs the picture itself, and goes round the ring of an operator.
        expect(halo.diameter, size);
        await _pump(
          tester,
          ParticipantAvatar(
            person: _person(1, inVoice: true, speaking: true),
            size: size,
            operating: true,
          ),
        );
        final round = tester.widget<SpeakingHalo>(find.byType(SpeakingHalo));
        expect(round.diameter, ParticipantAvatar.extentOf(size));
        expect(round.reach, lessThanOrEqualTo(4));
      });
    }

    for (final brightness in Brightness.values) {
      testWidgets('has a badge that is not red and can be seen (${brightness.name})', (
        tester,
      ) async {
        await _pump(
          tester,
          ParticipantAvatar(person: _person(1, inVoice: true, muted: true), size: 30),
          brightness: brightness,
        );
        final t = brightness == Brightness.dark ? KdTokens.dark : KdTokens.light;
        final badge = tester.widget<Container>(_mutedBadge);
        final decoration = badge.decoration! as BoxDecoration;
        expect(decoration.color, t.surfaceSunken);
        expect(decoration.color, isNot(t.danger));
        final icon = tester.widget<Icon>(find.byIcon(Icons.mic_off_rounded));
        expect(ParticipantStyle.contrast(icon.color!, decoration.color!), greaterThan(4.5));
        // And it stands out from every colour of the palette it sits on.
        for (var i = 0; i < ParticipantStyle.paletteSize; i++) {
          final fill = ParticipantStyle.indexed(i, dark: brightness == Brightness.dark).fill;
          expect(
            ParticipantStyle.contrast(decoration.color!, fill),
            greaterThan(1.8),
            reason: 'palette $i',
          );
        }
      });
    }
  });

  group('the pile of avatars in the toolbar', () {
    Widget pile(List<CollaborationParticipant> people, {int? operatingId}) => ParticipantStack(
      people: people,
      operatingId: operatingId,
      selfId: 1,
      size: 22,
    );

    int paintOrder(WidgetTester tester, int id) => tester
        .widgetList<ParticipantAvatar>(find.byType(ParticipantAvatar))
        .toList()
        .indexWhere((a) => a.person.id == id);

    testWidgets('paints whoever talks over those who do not, and the operator over all', (
      tester,
    ) async {
      final people = [
        _person(1, inVoice: true),
        _person(2, inVoice: true),
        _person(3, inVoice: true, speaking: true),
        _person(4, inVoice: true),
      ];
      await _pump(tester, pile(people));
      // Later in the list is further in front. Ben talks: in front of the rest.
      expect(paintOrder(tester, 3), greaterThan(paintOrder(tester, 2)));
      expect(paintOrder(tester, 3), greaterThan(paintOrder(tester, 4)));
      expect(paintOrder(tester, 3), greaterThan(paintOrder(tester, 1)));
      // Without talking, the first is in front, as it always was.
      await _pump(tester, pile([for (final p in people) _person(p.id, inVoice: true)]));
      expect(paintOrder(tester, 1), greaterThan(paintOrder(tester, 2)));
      // The operator is in front of the one who talks.
      await _pump(tester, pile(people, operatingId: 2));
      expect(paintOrder(tester, 2), greaterThan(paintOrder(tester, 3)));
    });

    testWidgets('shows the badge of the muted even where a neighbour covers the avatar', (
      tester,
    ) async {
      final people = [
        _person(1, inVoice: true),
        _person(2, inVoice: true),
        _person(3, inVoice: true, muted: true),
        _person(4, inVoice: true, speaking: true),
      ];
      await _pump(tester, pile(people));
      final badge = find.byKey(const ValueKey('participant-badge-3'));
      expect(badge, findsOneWidget);
      // The pictures cover the left of an avatar: the badge is on its right, and
      // is the last thing painted, in front of all the avatars.
      final avatar = find.byKey(const ValueKey('participant-avatar-3'));
      expect(tester.getCenter(badge).dx, greaterThan(tester.getCenter(avatar).dx));
      expect(tester.getBottomRight(badge).dy, greaterThan(tester.getCenter(avatar).dy));
      final children = tester
          .widget<Stack>(
            find.descendant(of: find.byType(ParticipantStack), matching: find.byType(Stack)).first,
          )
          .children;
      final badgeAt = children.indexWhere(
        (c) => c.key == null && _holdsKey(c, 'participant-badge-3'),
      );
      expect(badgeAt, greaterThan(-1));
      expect(
        children.indexWhere((c) => _holdsKey(c, 'participant-avatar-4')),
        lessThan(badgeAt),
      );
      // The avatars themselves carry none, so there is one badge and not two.
      expect(_mutedBadge, findsOneWidget);
    });

    testWidgets('puts the badge of a muted operator on the other corner, away from the arrow', (
      tester,
    ) async {
      final people = [_person(1, inVoice: true), _person(2, inVoice: true, muted: true)];
      await _pump(tester, pile(people, operatingId: 2));
      final badge = find.byKey(const ValueKey('participant-badge-2'));
      final avatar = find.byKey(const ValueKey('participant-avatar-2'));
      expect(tester.getCenter(badge).dx, lessThan(tester.getCenter(avatar).dx));
    });

    testWidgets('has no marks for people who are not in the call', (tester) async {
      await _pump(tester, pile([_person(1), _person(2), _person(3, speaking: true)]));
      expect(find.byKey(_halo), findsNothing);
      expect(_mutedBadge, findsNothing);
    });

    testWidgets('follows the call as people talk, quieten down and mute', (tester) async {
      final s = await pumpGroup(tester);
      s.room
        ..simulateVoiceJoin(s.ids[0])
        ..simulateVoiceJoin(s.ids[1]);
      await settleGroup(tester);
      expect(find.byKey(_halo), findsNothing);

      s.room.simulateVoiceLevel(s.ids[0], 0.06);
      await settleGroup(tester);
      expect(find.byKey(_halo), findsOneWidget);

      // A dip that stays above the lower threshold does not drop the halo.
      s.room.simulateVoiceLevel(s.ids[0], 0.01);
      await settleGroup(tester);
      expect(find.byKey(_halo), findsOneWidget);

      s.room.simulateVoiceLevel(s.ids[0], 0.001);
      await settleGroup(tester);
      expect(find.byKey(_halo), findsNothing);

      s.room.simulateVoiceMute(s.ids[1], true);
      await settleGroup(tester);
      expect(find.byKey(const ValueKey('participant-badge-3')), findsOneWidget);
      s.room.simulateVoiceMute(s.ids[1], false);
      await settleGroup(tester);
      expect(find.byKey(const ValueKey('participant-badge-3')), findsNothing);
    });
  });

  group('with fewer animations asked for', () {
    testWidgets('the halo is a still ring that does not breathe', (tester) async {
      calmMotionForTest(tester);
      await _pump(
        tester,
        ParticipantAvatar(person: _person(1, inVoice: true, speaking: true), size: 30),
      );
      expect(find.byKey(_halo), findsOneWidget);
      final first = await _picture(tester);
      await tester.pump(const Duration(milliseconds: 450));
      expect(await _picture(tester), first);
      // Nothing is running, so the test can settle.
      await tester.pumpAndSettle();
    });

    testWidgets('and without that request it breathes', (tester) async {
      await _pump(
        tester,
        ParticipantAvatar(person: _person(1, inVoice: true, speaking: true), size: 30),
      );
      await tester.pump(const Duration(milliseconds: 100));
      final first = await _picture(tester);
      await tester.pump(const Duration(milliseconds: 450));
      expect(await _picture(tester), isNot(first));
    });

    testWidgets('the ring is still there, as a mark that tells talking from listening', (
      tester,
    ) async {
      calmMotionForTest(tester);
      await _pump(tester, ParticipantAvatar(person: _person(1, inVoice: true), size: 30));
      final listening = await _picture(tester);
      await _pump(
        tester,
        ParticipantAvatar(person: _person(1, inVoice: true, speaking: true), size: 30),
      );
      expect(await _picture(tester), isNot(listening));
    });

    testWidgets('the bars of the wave stand still, and sway otherwise', (tester) async {
      calmMotionForTest(tester);
      await _pump(tester, const VoiceWave(active: true, size: 20));
      final still = await _picture(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(await _picture(tester), still);
      await tester.pumpAndSettle();

      tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
      await _pump(tester, const SizedBox());
      await _pump(tester, const VoiceWave(active: true, size: 20));
      await tester.pump(const Duration(milliseconds: 50));
      final first = await _picture(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(await _picture(tester), isNot(first));
      // Not talking: still, and a touch fainter than the bars that sway.
      await _pump(tester, const VoiceWave(active: false, size: 20));
      final quiet = await _picture(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(await _picture(tester), quiet);
      await tester.pumpAndSettle();
    });

    testWidgets('a page with somebody talking has nothing that keeps moving', (tester) async {
      calmMotionForTest(tester);
      final s = await pumpGroup(tester);
      s.room
        ..simulateVoiceJoin(s.ids[0])
        ..simulateVoiceLevel(s.ids[0], 0.1);
      await settleGroup(tester);
      expect(find.byKey(_halo), findsOneWidget);
      // Nothing in the page moves on its own: it settles.
      await tester.pumpAndSettle();
    });
  });
}

/// Whether [widget] is, or wraps, a widget with the key [name].
bool _holdsKey(Widget widget, String name) {
  if (widget.key == ValueKey(name)) return true;
  if (widget is Positioned) return _holdsKey(widget.child, name);
  if (widget is SingleChildRenderObjectWidget) {
    final child = widget.child;
    return child != null && _holdsKey(child, name);
  }
  if (widget is ProxyWidget) return _holdsKey(widget.child, name);
  return false;
}
