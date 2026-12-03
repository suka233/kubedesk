import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';

/// One display of the other computer as the lists show it: what it is, and the
/// name it has in the language of this app.
@immutable
class DisplayEntry {
  const DisplayEntry({required this.display, required this.kind, required this.name});

  final RemoteDisplay display;

  /// What the display is, where the other computer or the session said. Null for
  /// a host that does not say (it only has [RemoteDisplay.name] and
  /// [RemoteDisplay.isVirtual]).
  final RemoteDisplayKind? kind;

  /// The name to show: a number is added where several displays are called the
  /// same.
  final String name;

  /// The screen that takes the size of a window.
  bool get isMatch => kind == RemoteDisplayKind.windowMatch;

  /// A virtual display of any origin, shown with the mark for it. The one that
  /// matches a window has a mark of its own.
  bool get isVirtual => !isMatch && (display.isVirtual || kind == RemoteDisplayKind.remoteVirtual);

  /// Whether a viewer can ask for it to be removed: the ones a viewer added. A
  /// host that does not say what a display is leaves it to its own check.
  bool get removable =>
      kind == RemoteDisplayKind.remoteVirtual || (kind == null && display.isVirtual);
}

/// The displays of [displays] from left to right, then top to bottom, as they
/// are arranged on the other computer, each with its name for the lists.
/// [matchedId] is the screen of this session that matches its window, for the
/// hosts that do not say what a display is.
///
/// Physical displays have the name the other computer gave them. The ones this
/// app asked for are named here, in the language of the app. Where two displays
/// would be called the same, each gets a number.
List<DisplayEntry> displayEntries(
  AppLocalizations l,
  List<RemoteDisplay> displays, {
  int? matchedId,
}) {
  final ordered = _byPosition(displays);
  final named = <(RemoteDisplay, RemoteDisplayKind?, String)>[];
  for (var i = 0; i < ordered.length; i++) {
    final d = ordered[i];
    final kind = d.kind ?? (d.id == matchedId ? RemoteDisplayKind.windowMatch : null);
    final own = switch (kind) {
      RemoteDisplayKind.windowMatch => l.sessionDisplayNameMatch,
      RemoteDisplayKind.remoteVirtual when d.virtualOrdinal != null => l.sessionDisplayNameVirtual(
        d.virtualOrdinal!,
      ),
      _ => null,
    };
    final given = d.name.trim();
    named.add((d, kind, own ?? (given.isEmpty ? l.sessionDisplayNameUnnamed(i + 1) : given)));
  }
  final counts = <String, int>{};
  for (final (_, _, name) in named) {
    counts[name] = (counts[name] ?? 0) + 1;
  }
  final seen = <String, int>{};
  return [
    for (final (d, kind, name) in named)
      DisplayEntry(
        display: d,
        kind: kind,
        name: counts[name]! > 1
            ? l.sessionDisplayNumbered(name, seen[name] = (seen[name] ?? 0) + 1)
            : name,
      ),
  ];
}

/// The name of [display] in the lists of [displays].
String displayNameOf(
  AppLocalizations l,
  List<RemoteDisplay> displays,
  RemoteDisplay display, {
  int? matchedId,
}) {
  for (final entry in displayEntries(l, displays, matchedId: matchedId)) {
    if (entry.display.id == display.id) return entry.name;
  }
  return display.name;
}

/// Left to right, then top to bottom, by where the host placed them. A host
/// that gave positions in points (macOS with mixed scaling) is ordered by those,
/// as pixels of displays with another scale do not compare. Displays at the same
/// place keep the order of the list.
List<RemoteDisplay> _byPosition(List<RemoteDisplay> displays) {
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
  return [for (final i in order) displays[i]];
}
