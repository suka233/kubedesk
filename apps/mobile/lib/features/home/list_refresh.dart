import 'dart:async';

import 'package:kd_bridge/kd_bridge.dart';

/// How long a pull-to-refresh waits for the lists before it lets go of the spinner.
const Duration kPullRefreshTimeout = Duration(seconds: 12);

/// Asks the server connection to try again right now. Never throws: the answer shows in the
/// server status, not here.
Future<void> requestServerReconnect() async {
  try {
    await KubeDeskClient.instance.reconnectServer();
  } on Object {
    // The status line already says what is wrong.
  }
}

/// The lists on screen that read themselves again when the user pulls the page down or the app
/// comes back to the foreground. A list adds its loader while it is mounted.
class ListRefresh {
  ListRefresh._();

  /// The lists of the home page.
  static final ListRefresh home = ListRefresh._();

  final List<Future<void> Function({required bool quiet})> _loaders = [];

  /// Adds [loader]; the returned function takes it away again.
  void Function() add(Future<void> Function({required bool quiet}) loader) {
    _loaders.add(loader);
    return () => _loaders.remove(loader);
  }

  /// Reads every list again and ends when all are done, or after [timeout]: a list that stays
  /// silent must not keep a spinner turning. A [quiet] read shows no progress of its own.
  Future<void> run({bool quiet = true, Duration timeout = kPullRefreshTimeout}) async {
    final running = [for (final loader in List.of(_loaders)) loader(quiet: quiet)];
    if (running.isEmpty) return;
    await Future.wait(running).timeout(timeout, onTimeout: () => const []);
  }
}
