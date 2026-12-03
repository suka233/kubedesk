import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/session/display_names.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';

AppLocalizations get _en => lookupAppLocalizations(const Locale('en'));
AppLocalizations get _zh => lookupAppLocalizations(const Locale('zh'));

RemoteDisplay _display(
  int id,
  String name, {
  int x = 0,
  RemoteDisplayKind? kind,
  int? ordinal,
}) => RemoteDisplay(
  id: id,
  name: name,
  width: 1920,
  height: 1080,
  x: x,
  kind: kind,
  virtualOrdinal: ordinal,
);

List<String> _names(AppLocalizations l, List<RemoteDisplay> displays) => [
  for (final (:display, :name) in displayNames(l, displays)) '${display.id}:$name',
];

void main() {
  test('displays go from left to right, whatever the order of the host\'s list', () {
    final displays = [_display(3, 'C', x: 3840), _display(1, 'A'), _display(2, 'B', x: 1920)];
    expect(_names(_en, displays), ['1:A', '2:B', '3:C']);
  });

  test('physical displays keep the name the other computer gave', () {
    final displays = [_display(1, '内建视网膜显示器', kind: RemoteDisplayKind.physical)];
    expect(_names(_en, displays), ['1:内建视网膜显示器']);
  });

  test('the match and virtual displays are named in the language of the app', () {
    final displays = [
      _display(1, 'Built-in', kind: RemoteDisplayKind.physical),
      _display(2, 'Window Match', x: 1, kind: RemoteDisplayKind.windowMatch),
      _display(3, 'Virtual Display', x: 2, kind: RemoteDisplayKind.remoteVirtual, ordinal: 1),
    ];
    expect(_names(_en, displays), ['1:Built-in', '2:Window match display', '3:Virtual display 1']);
    expect(_names(_zh, displays), ['1:Built-in', '2:画面匹配屏', '3:虚拟显示器 1']);
  });

  test('a host that does not say what its displays are keeps the names it gave', () {
    final displays = [_display(1, 'Window Match'), _display(2, 'Virtual Display', x: 1)];
    expect(_names(_zh, displays), ['1:Window Match', '2:Virtual Display']);
  });

  test('a display without a name is numbered from the left', () {
    expect(_names(_zh, [_display(1, ' '), _display(2, '', x: 1)]), ['1:显示器 1', '2:显示器 2']);
  });

  test('displays called the same get a number each, in the order of the screens', () {
    final displays = [
      _display(1, 'DELL U2720Q', x: 1920),
      _display(2, 'Built-in'),
      _display(3, 'DELL U2720Q', x: 3840),
    ];
    expect(_names(_en, displays), ['2:Built-in', '1:DELL U2720Q (1)', '3:DELL U2720Q (2)']);
    expect(displayNameOf(_en, displays, displays.last), 'DELL U2720Q (2)');
  });
}
