import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// Whether [text] could be a device ID: printable ASCII without spaces. Names
/// and aliases usually contain spaces or non-ASCII letters.
bool looksLikeDeviceId(String text) => RegExp(r'^[\x21-\x7E]+$').hasMatch(text);

/// What Enter does with the typed text when no row was picked with the keys.
enum EnterOutcome {
  /// Connect to the one device whose ID, alias or name is what was typed.
  device,

  /// Connect with the typed text as the ID.
  typedId,

  /// Keep the list and ask the user to pick a device.
  choose,

  /// Nothing matches and the text is no ID.
  notFound,
}

/// The decision for Enter. [exact] is the device to connect to when the answer
/// is [EnterOutcome.device].
///
/// A device is connected without a click only when the lookup says the text is
/// exactly its ID, alias or name ([ConnectCandidate.matchKind], which ignores
/// case and the spaces around the text) and no other device matched exactly
/// too. A match of the beginning only never is: it may be another device than
/// the one meant. Then an ID-like text is connected as typed, and anything else
/// is left to the user to pick from the list.
({EnterOutcome outcome, ConnectCandidate? exact}) decideEnter(
  String text,
  List<ConnectCandidate> found,
) {
  final exact = [
    for (final c in found)
      if (c.matchKind == ConnectMatchKind.exact) c,
  ];
  if (exact.length == 1) return (outcome: EnterOutcome.device, exact: exact.single);
  if (exact.length > 1) return (outcome: EnterOutcome.choose, exact: null);
  if (looksLikeDeviceId(text.trim())) return (outcome: EnterOutcome.typedId, exact: null);
  return (
    outcome: found.isEmpty ? EnterOutcome.notFound : EnterOutcome.choose,
    exact: null,
  );
}

/// Looks up the devices that match what is typed in the connect field.
///
/// [query] is called on every edit and waits [debounce] before asking the
/// client; an answer that arrives after the text moved on is dropped. [settle]
/// is for a submit: it answers for exactly the given text, asking at once when
/// the debounced lookup has not finished.
class ConnectSuggestions extends ChangeNotifier {
  ConnectSuggestions({this.debounce = const Duration(milliseconds: 150)});

  final Duration debounce;

  List<ConnectCandidate> _items = const [];
  String _answered = '';
  bool _failed = false;
  int? _highlight;
  Timer? _timer;
  int _generation = 0;
  bool _disposed = false;

  /// The latest answer; may belong to an earlier text while a new lookup runs.
  List<ConnectCandidate> get items => _items;

  /// Whether [items] answers [text] (trimmed).
  bool isFreshFor(String text) => _answered == text.trim() && _answered.isNotEmpty;

  /// The lookup for the current text failed; the list stays hidden.
  bool get failed => _failed;

  /// Index of the row picked with the arrow keys, if any.
  int? get highlight => _highlight;

  ConnectCandidate? get highlighted {
    final i = _highlight;
    return i == null || i >= _items.length ? null : _items[i];
  }

  ConnectTargets? get _targets {
    final client = KubeDeskClient.instance;
    return client is ConnectTargets ? client as ConnectTargets : null;
  }

  /// Forgets everything, for an empty field or a pasted guest link.
  void reset() {
    _timer?.cancel();
    _generation++;
    final changed = _items.isNotEmpty || _answered.isNotEmpty || _failed || _highlight != null;
    _items = const [];
    _answered = '';
    _failed = false;
    _highlight = null;
    if (changed) _notify();
  }

  /// Schedules a lookup for [text] after the debounce.
  void query(String text) {
    final q = text.trim();
    _timer?.cancel();
    final generation = ++_generation;
    if (q.isEmpty || _targets == null) {
      reset();
      return;
    }
    // Going back to the text the list already answers needs no new lookup.
    if (q == _answered && !_failed) return;
    _highlight = null;
    _timer = Timer(debounce, () => unawaited(_run(q, generation)));
    _notify();
  }

  /// The answer for [text] right now: asks at once unless it is already known.
  Future<List<ConnectCandidate>> settle(String text) async {
    final q = text.trim();
    if (q.isEmpty || _targets == null) return const [];
    if (isFreshFor(q)) return _items;
    _timer?.cancel();
    await _run(q, ++_generation);
    return _failed ? const [] : _items;
  }

  Future<void> _run(String q, int generation) async {
    List<ConnectCandidate> found;
    var failed = false;
    try {
      found = await _targets!.resolveConnectTarget(q);
    } on KdError {
      found = const [];
      failed = true;
    }
    if (_disposed || generation != _generation) return;
    // This computer is no target for itself, although its own name may match.
    final own = KubeDeskClient.instance.localDevice.id?.toLowerCase();
    if (own != null) {
      found = [
        for (final c in found)
          if (c.deviceId.toLowerCase() != own) c,
      ];
    }
    _items = found;
    _answered = q;
    _failed = failed;
    _highlight = null;
    _notify();
  }

  /// Moves the highlight by [delta] rows, wrapping around.
  void move(int delta) {
    if (_items.isEmpty) return;
    final last = _items.length - 1;
    final current = _highlight;
    _highlight = current == null
        ? (delta > 0 ? 0 : last)
        : (current + delta + _items.length) % _items.length;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
