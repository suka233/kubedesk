import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import 'open_session.dart';

/// The sessions of this phone. They stay open when their page is left, until the user
/// disconnects them; one that ended by itself stays in the list until its page was left.
///
/// Listeners hear when a session comes, goes or ends, and when another one comes to the front.
class OpenSessions extends ChangeNotifier {
  static OpenSessions instance = OpenSessions();

  /// Each session keeps a decoder on the phone and an encoder on its computer.
  static const int limit = 4;

  final List<OpenSession> _all = [];
  OpenSession? _current;

  /// The one used last comes first.
  List<OpenSession> get all => List.unmodifiable(_all);

  /// The one the session page shows; it stays when the page is left. Null once it is closed.
  OpenSession? get current => _current;

  /// The one that was in use before [current].
  OpenSession? get previous => _all.where((s) => s != _current && !s.ended).firstOrNull;

  /// No other session fits before one is disconnected.
  bool get full => _all.where((s) => !s.ended).length >= limit;

  /// The connected session with the device [id]; null when there is none.
  OpenSession? of(String id) => _all.where((s) => !s.ended && _isWith(s, id)).firstOrNull;

  static bool _isWith(OpenSession s, String id) {
    String plain(String v) => v.trim().toLowerCase();
    final wanted = plain(id);
    return plain(s.session.peerId) == wanted || plain(s.request?.peerId ?? '') == wanted;
  }

  /// Takes over [session]; [request] is how to connect to it again.
  OpenSession add(RemoteSession session, {ConnectRequest? request}) {
    final added = OpenSession(session, request: request);
    // Nothing is left to say about an earlier session with the same device.
    _all.where((s) => s.ended && _isWith(s, session.peerId)).toList().forEach(_remove);
    _all.add(added);
    added.live.state.addListener(notifyListeners);
    show(added);
    return added;
  }

  /// Puts [session], a new connection to the device of [ended], in the place of that one.
  void replace(OpenSession ended, RemoteSession session) {
    final added = OpenSession(session, request: ended.request);
    _all[_all.indexOf(ended)] = added;
    if (ended == _current) _current = added;
    added.live.state.addListener(notifyListeners);
    _remove(ended);
    notifyListeners();
  }

  /// Brings [open] to the front.
  void show(OpenSession open) {
    _current = open;
    _all
      ..remove(open)
      ..insert(0, open);
    notifyListeners();
  }

  /// Disconnects [open] and takes it out of the list.
  void close(OpenSession open) {
    _remove(open);
    if (open == _current) _current = null;
    notifyListeners();
  }

  void _remove(OpenSession open) {
    _all.remove(open);
    open.live.state.removeListener(notifyListeners);
    open.close();
  }
}
