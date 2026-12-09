import 'dart:async';
import 'dart:ui';

import 'package:kubedesk_desktop/features/session/app_windows/remote_app_windows_contract.dart';

/// The native window layer of the remote apps, made of nothing: it remembers what it was
/// asked for and lets a test say what the user did to a window.
class FakeRemoteAppWindows implements RemoteAppWindows {
  int _next = 40;
  final _events = StreamController<RemoteAppWindowEvent>.broadcast(sync: true);

  /// What each open window was last asked to be, by view.
  final Map<int, RemoteAppWindowSpec> specs = {};

  /// What was asked, in order: `open 40 window`, `update 40`, `close 40`, ...
  final List<String> calls = [];
  final List<(int, Offset)> moves = [];
  final List<(int, RemoteAppWindowState)> states = [];
  final List<int> nativeDrags = [];
  final List<int> activated = [];

  /// The views of the windows that are open now.
  Iterable<int> get open_ => specs.keys;

  /// Windows asked for while this is set wait for it.
  Completer<void>? openGate;

  Iterable<int> viewsOf(RemoteAppWindowRole role) => [
    for (final entry in specs.entries)
      if (entry.value.role == role) entry.key,
  ];

  @override
  Future<int> open(RemoteAppWindowSpec spec) async {
    await openGate?.future;
    final viewId = _next++;
    specs[viewId] = spec;
    calls.add('open $viewId ${spec.role.name}');
    return viewId;
  }

  @override
  Future<void> update(int viewId, RemoteAppWindowSpec spec) async {
    specs[viewId] = spec;
    calls.add('update $viewId');
  }

  @override
  Future<void> close(int viewId) async {
    specs.remove(viewId);
    calls.add('close $viewId');
  }

  @override
  Future<void> moveBy(int viewId, Offset deltaPx) async => moves.add((viewId, deltaPx));

  @override
  Future<void> setState(int viewId, RemoteAppWindowState state) async =>
      states.add((viewId, state));

  @override
  Future<void> startNativeDrag(int viewId) async => nativeDrags.add(viewId);

  @override
  Future<void> activate(int viewId) async => activated.add(viewId);

  @override
  Stream<RemoteAppWindowEvent> get events => _events.stream;

  // What the user (or the system) does to a window ---------------------------

  void moved(int viewId, Offset position) => _events.add(RemoteAppWindowMoved(viewId, position));

  void resized(int viewId, Size size, {double scale = 2}) =>
      _events.add(RemoteAppWindowResized(viewId, size, scale));

  void stateChanged(int viewId, RemoteAppWindowState state) =>
      _events.add(RemoteAppWindowStateChanged(viewId, state));

  void activatedBy(int viewId, {bool active = true}) =>
      _events.add(RemoteAppWindowActivated(viewId, active));

  void closeRequested(int viewId) => _events.add(RemoteAppWindowCloseRequested(viewId));
}
