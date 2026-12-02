import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/collaboration/participant_avatar.dart';
import 'package:kubedesk_desktop/features/collaboration/participant_style.dart';

CollaborationParticipant _person(
  int id, {
  String name = 'Person',
  CollaborationParticipantKind kind = CollaborationParticipantKind.remote,
  int color = 0,
}) => CollaborationParticipant(
  id: id,
  displayName: name,
  platform: CollaborationPlatform.linux,
  colorIndex: color,
  kind: kind,
  canInput: true,
);

void main() {
  group('the palette', () {
    test('has eight colours, and the same one for the same index in every theme', () {
      expect(ParticipantStyle.paletteSize, 8);
      for (final dark in [false, true]) {
        final all = {for (var i = 0; i < 8; i++) ParticipantStyle.indexed(i, dark: dark).fill};
        expect(all, hasLength(8), reason: 'dark: $dark');
      }
      // Larger numbers wrap round.
      expect(
        ParticipantStyle.indexed(9, dark: false).fill,
        ParticipantStyle.indexed(1, dark: false).fill,
      );
    });

    test('carries a name that can be read: contrast of at least 4.5 on every colour', () {
      for (final dark in [false, true]) {
        for (var i = 0; i < 8; i++) {
          final style = ParticipantStyle.indexed(i, dark: dark);
          expect(
            ParticipantStyle.contrast(style.fill, style.onFill),
            greaterThanOrEqualTo(4.5),
            reason: 'colour $i, dark: $dark',
          );
        }
      }
    });

    test('shows against the surface it is drawn on: contrast of at least 3', () {
      for (final tokens in [KdTokens.light, KdTokens.dark]) {
        for (var i = 0; i < 8; i++) {
          final style = ParticipantStyle.indexed(i, dark: tokens.isDark);
          expect(
            ParticipantStyle.contrast(style.fill, tokens.surfaceRaised),
            greaterThanOrEqualTo(3),
            reason: 'colour $i, dark: ${tokens.isDark}',
          );
        }
      }
    });

    test('has no red: none comes near the colour of an error', () {
      for (final tokens in [KdTokens.light, KdTokens.dark]) {
        for (var i = 0; i < 8; i++) {
          final fill = ParticipantStyle.indexed(i, dark: tokens.isDark).fill;
          final hue = HSLColor.fromColor(fill).hue;
          // Red lies round 0 degrees, wrapping at 360.
          final distance = hue < 180 ? hue : 360 - hue;
          expect(distance, greaterThan(18), reason: 'colour $i, dark: ${tokens.isDark}');
        }
      }
    });
  });

  group('the roster', () {
    CollaborationState state({
      List<CollaborationParticipant>? people,
      int? self,
      int? holder,
      CollaborationMode mode = CollaborationMode.idle,
      List<int> requesting = const [],
    }) => CollaborationState(
      supported: true,
      participants: people ?? const [],
      selfId: self,
      holderId: holder,
      mode: mode,
      requestingIds: requesting,
    );

    final local = _person(0, name: 'Local', kind: CollaborationParticipantKind.local);

    test('does not count the person at the computer', () {
      final one = state(people: [local, _person(1)], self: 1);
      expect(one.connectedCount, 1);
      expect(one.multi, isFalse);
      final two = state(people: [local, _person(1), _person(2)], self: 1);
      expect(two.connectedCount, 2);
      expect(two.multi, isTrue);
      // An agent is somebody too.
      final agent = state(
        people: [
          local,
          _person(1),
          _person(2, kind: CollaborationParticipantKind.agent),
        ],
        self: 1,
      );
      expect(agent.multi, isTrue);
      // Nothing is told while collaboration is not negotiated.
      expect(const CollaborationState().multi, isFalse);
    });

    test('puts this viewer first and whoever operates second', () {
      final people = [local, _person(1), _person(2), _person(3), _person(4)];
      final s = state(people: people, self: 3, holder: 4, mode: CollaborationMode.automatic);
      expect([for (final p in s.ordered) p.id], [3, 4, 1, 2]);
    });

    test('lists the person at the computer only while they operate', () {
      final people = [local, _person(1), _person(2)];
      final idle = state(people: people, self: 1);
      expect([for (final p in idle.ordered) p.id], [1, 2]);
      final using = state(people: people, self: 1, holder: 0, mode: CollaborationMode.local);
      expect([for (final p in using.ordered) p.id], [1, 0, 2]);
      // They are not part of the count of people in the title.
      expect([for (final p in using.orderedConnected) p.id], [1, 2]);
    });

    test('says who holds control: only the viewer whose input reaches the computer', () {
      final people = [local, _person(1), _person(2)];
      expect(
        state(people: people, self: 1, holder: 1, mode: CollaborationMode.automatic).iHold,
        isTrue,
      );
      expect(
        state(people: people, self: 1, holder: 2, mode: CollaborationMode.locked).iHold,
        isFalse,
      );
      // The person at the computer took it over: nobody else holds it.
      expect(
        state(people: people, self: 1, holder: 0, mode: CollaborationMode.local).iHold,
        isFalse,
      );
    });

    test('gives each person a role', () {
      final agent = _person(3, kind: CollaborationParticipantKind.agent);
      final s = state(
        people: [local, _person(1), _person(2), agent],
        self: 1,
        holder: 1,
        mode: CollaborationMode.locked,
        requesting: [2],
      );
      expect(s.roleOf(s.byId(1)!), ParticipantRole.locked);
      expect(s.roleOf(s.byId(2)!), ParticipantRole.requesting);
      expect(s.roleOf(agent), ParticipantRole.agent);
      expect(s.roleOf(local), ParticipantRole.local);
      final auto = state(
        people: [local, _person(1), agent],
        self: 1,
        holder: 3,
        mode: CollaborationMode.automatic,
      );
      expect(auto.roleOf(agent), ParticipantRole.agentOperating);
      expect(auto.roleOf(auto.byId(1)!), ParticipantRole.viewing);
    });
  });

  group('the avatars', () {
    test('take the first letter of a name, in any script', () {
      expect(participantInitial('Mia Chen'), 'M');
      expect(participantInitial('  ben'), 'B');
      expect(participantInitial('林悦'), '林');
      expect(participantInitial(''), '?');
    });

    test('show at most five, and say how many are left', () {
      expect(ParticipantStack.split(2, 5), (2, 0));
      expect(ParticipantStack.split(5, 5), (5, 0));
      expect(ParticipantStack.split(8, 5), (5, 3));
    });

    testWidgets('keep whoever operates among those shown, with the ring', (tester) async {
      final people = [for (var i = 1; i <= 8; i++) _person(i, name: 'P$i', color: i)];
      await tester.pumpWidget(
        MaterialApp(
          theme: KdTheme.light(),
          home: Scaffold(
            // The ordering of the roster puts the operator second.
            body: ParticipantStack(people: people.take(8).toList(), operatingId: 2),
          ),
        ),
      );
      expect(find.byType(ParticipantAvatar), findsNWidgets(5));
      expect(find.text('+3'), findsOneWidget);
      final ringed = tester
          .widgetList<ParticipantAvatar>(find.byType(ParticipantAvatar))
          .where((a) => a.operating);
      expect(ringed.single.person.id, 2);
    });
  });
}
