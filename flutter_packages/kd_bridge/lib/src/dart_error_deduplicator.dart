/// Limits repeat summaries for each Dart exception message.
class DartErrorDeduplicator {
  final _messages = <String, ({Duration lastLogged, int repeats})>{};

  /// Returns zero for a new message, the repeat count for a summary, or null
  /// when the message has already been logged in the last minute.
  int? record(String message, Duration now) {
    final previous = _messages[message];
    if (previous == null) {
      _messages[message] = (lastLogged: now, repeats: 0);
      return 0;
    }

    final repeats = previous.repeats + 1;
    if (now - previous.lastLogged < const Duration(minutes: 1)) {
      _messages[message] = (lastLogged: previous.lastLogged, repeats: repeats);
      return null;
    }

    _messages[message] = (lastLogged: now, repeats: 0);
    return repeats;
  }
}
