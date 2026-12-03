import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';

/// The displays of [displays] from left to right, then top to bottom, as they
/// are arranged on the other computer, each with its name for the lists.
///
/// Physical displays have the name the other computer gave them. The ones a
/// controller asked for are named here, in the language of the app. Where two
/// displays would be called the same, each gets a number.
List<({RemoteDisplay display, String name})> displayNames(
  AppLocalizations l,
  List<RemoteDisplay> displays,
) {
  // Positions in points where the host gave them for every display (pixels of
  // displays with another scale do not compare), else in pixels. Displays at the
  // same place keep the order of the list.
  final logical = displays.every((d) => d.logicalX != null && d.logicalY != null);
  double left(RemoteDisplay d) => logical ? d.logicalX! : d.x.toDouble();
  double top(RemoteDisplay d) => logical ? d.logicalY! : d.y.toDouble();
  final order = [for (var i = 0; i < displays.length; i++) i]
    ..sort((a, b) {
      final x = left(displays[a]).compareTo(left(displays[b]));
      if (x != 0) return x;
      final y = top(displays[a]).compareTo(top(displays[b]));
      return y != 0 ? y : a.compareTo(b);
    });
  final named = <(RemoteDisplay, String)>[];
  for (var i = 0; i < order.length; i++) {
    final d = displays[order[i]];
    final own = switch (d.kind) {
      RemoteDisplayKind.windowMatch => l.sessionDisplayNameMatch,
      RemoteDisplayKind.remoteVirtual when d.virtualOrdinal != null => l.sessionDisplayNameVirtual(
        d.virtualOrdinal!,
      ),
      _ => null,
    };
    final given = d.name.trim();
    named.add((d, own ?? (given.isEmpty ? l.sessionDisplayNameUnnamed(i + 1) : given)));
  }
  final counts = <String, int>{};
  for (final (_, name) in named) {
    counts[name] = (counts[name] ?? 0) + 1;
  }
  final seen = <String, int>{};
  return [
    for (final (d, name) in named)
      (
        display: d,
        name: counts[name]! > 1
            ? l.sessionDisplayNumbered(name, seen[name] = (seen[name] ?? 0) + 1)
            : name,
      ),
  ];
}

/// The name of [display] in the lists of [displays].
String displayNameOf(AppLocalizations l, List<RemoteDisplay> displays, RemoteDisplay display) {
  for (final entry in displayNames(l, displays)) {
    if (entry.display.id == display.id) return entry.name;
  }
  return display.name;
}
