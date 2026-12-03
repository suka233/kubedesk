import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/display_names.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

AppLocalizations get _en => lookupAppLocalizations(const Locale('en'));
AppLocalizations get _zh => lookupAppLocalizations(const Locale('zh'));

RemoteDisplay _display(
  int id,
  String name, {
  int x = 0,
  int y = 0,
  double? logicalX,
  double? logicalY,
  bool primary = false,
  bool isVirtual = false,
  RemoteDisplayKind? kind,
  int? ordinal,
}) => RemoteDisplay(
  id: id,
  name: name,
  width: 1920,
  height: 1080,
  x: x,
  y: y,
  logicalX: logicalX,
  logicalY: logicalY,
  primary: primary,
  isVirtual: isVirtual,
  kind: kind,
  virtualOrdinal: ordinal,
);

List<String> _names(AppLocalizations l, List<RemoteDisplay> displays, {int? matchedId}) => [
  for (final e in displayEntries(l, displays, matchedId: matchedId)) e.name,
];

void main() {
  group('the order', () {
    test('is left to right, whatever the order of the host\'s list', () {
      final displays = [
        _display(3, 'C', x: 3840),
        _display(1, 'A', x: 0),
        _display(2, 'B', x: -1920),
      ];
      expect(_names(_en, displays), ['B', 'A', 'C']);
    });

    test('goes top to bottom where displays are at the same distance from the left', () {
      final displays = [
        _display(1, 'Below', y: 1080),
        _display(2, 'Above', y: -1080),
        _display(3, 'Right', x: 1920),
        _display(4, 'Middle'),
      ];
      expect(_names(_en, displays), ['Above', 'Middle', 'Below', 'Right']);
    });

    test('keeps the order of the list where the host gave no arrangement', () {
      final displays = [_display(7, 'First'), _display(5, 'Second'), _display(6, 'Third')];
      expect(_names(_en, displays), ['First', 'Second', 'Third']);
    });

    test('goes by the positions in points where the host gave them for all displays', () {
      // The pixel positions of a display with another scale do not compare:
      // the second display is on the left in points, on the right in pixels.
      final displays = [
        _display(1, 'Retina', x: 0, logicalX: 1000, logicalY: 0),
        _display(2, 'Plain', x: 2880, logicalX: 0, logicalY: 0),
      ];
      expect(_names(_en, displays), ['Plain', 'Retina']);
      // Without points on every display, pixels are what there is.
      final partial = [
        _display(1, 'Retina', x: 0, logicalX: 1000, logicalY: 0),
        _display(2, 'Plain', x: 2880),
      ];
      expect(_names(_en, partial), ['Retina', 'Plain']);
    });
  });

  group('the names', () {
    test('of physical displays are the ones the other computer gave', () {
      final displays = [
        _display(1, '内建视网膜显示器', kind: RemoteDisplayKind.physical),
        _display(2, 'DELL U2720Q', x: 1920, kind: RemoteDisplayKind.physical),
      ];
      expect(_names(_en, displays), ['内建视网膜显示器', 'DELL U2720Q']);
      expect(_names(_zh, displays), ['内建视网膜显示器', 'DELL U2720Q']);
    });

    test('of the screen that matches the window and of virtual displays follow the language', () {
      final displays = [
        _display(1, 'Built-in', kind: RemoteDisplayKind.physical),
        _display(2, 'KubeDesk Window Match', x: 1, kind: RemoteDisplayKind.windowMatch),
        _display(
          3,
          'Virtual Display',
          x: 2,
          isVirtual: true,
          kind: RemoteDisplayKind.remoteVirtual,
          ordinal: 2,
        ),
      ];
      expect(_names(_en, displays), ['Built-in', 'Window match display', 'Virtual display 2']);
      expect(_names(_zh, displays), ['Built-in', '画面匹配屏', '虚拟显示器 2']);
    });

    test('of a virtual display without a number is the name it has', () {
      final displays = [
        _display(1, 'Virtual Display', kind: RemoteDisplayKind.remoteVirtual, isVirtual: true),
      ];
      expect(_names(_zh, displays), ['Virtual Display']);
    });

    test('of a host that says nothing of its displays are the names it has', () {
      final displays = [
        _display(1, 'Display 1'),
        _display(2, 'Window Match', x: 1, isVirtual: true),
        _display(3, 'Virtual Display', x: 2, isVirtual: true),
      ];
      expect(_names(_zh, displays), ['Display 1', 'Window Match', 'Virtual Display']);
    });

    test('of the screen of this session\'s match are known for a host that says nothing', () {
      final displays = [
        _display(1, 'Display 1'),
        _display(9, 'Window Match', x: 1, isVirtual: true),
      ];
      expect(_names(_zh, displays, matchedId: 9), ['Display 1', '画面匹配屏']);
      expect(displayEntries(_zh, displays, matchedId: 9).last.isMatch, isTrue);
    });

    test('of a display the other computer did not name are numbered from the left', () {
      final displays = [_display(1, '  ', x: 1920), _display(2, '')];
      expect(_names(_en, displays), ['Display 1', 'Display 2']);
      expect(_names(_zh, displays), ['显示器 1', '显示器 2']);
    });

    test('that are the same get a number each, in the order of the screens', () {
      final displays = [
        _display(1, 'DELL U2720Q', x: 3840),
        _display(2, 'Built-in', x: 0),
        _display(3, 'DELL U2720Q', x: 1920),
      ];
      expect(_names(_en, displays), ['Built-in', 'DELL U2720Q (1)', 'DELL U2720Q (2)']);
      // The number is for the one that is called the same, not for the rest.
      expect(displayEntries(_en, displays).map((e) => e.display.id), [2, 3, 1]);
    });

    test('are looked up by display', () {
      final displays = [_display(1, 'A'), _display(2, 'A', x: 1)];
      expect(displayNameOf(_en, displays, displays.last), 'A (2)');
      expect(displayNameOf(_en, displays, _display(3, 'Gone')), 'Gone');
    });
  });

  group('what a display is', () {
    test('tells the match, virtual displays and what a viewer can remove', () {
      final displays = [
        _display(1, 'Built-in', kind: RemoteDisplayKind.physical),
        _display(2, 'Other program', x: 1, isVirtual: true, kind: RemoteDisplayKind.physical),
        _display(3, 'Match', x: 2, isVirtual: true, kind: RemoteDisplayKind.windowMatch),
        _display(4, 'Added', x: 3, isVirtual: true, kind: RemoteDisplayKind.remoteVirtual),
        _display(5, 'Old virtual', x: 4, isVirtual: true),
      ];
      final entries = {for (final e in displayEntries(_en, displays)) e.display.id: e};
      // (match, virtual mark, removable)
      expect(
        [for (final e in entries.values) (e.isMatch, e.isVirtual, e.removable)],
        [
          (false, false, false),
          (false, true, false),
          (true, false, false),
          (false, true, true),
          (false, true, true),
        ],
      );
    });
  });
}
