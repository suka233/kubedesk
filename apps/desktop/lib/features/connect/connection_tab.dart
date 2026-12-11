import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../session/session_loading.dart';

/// State of a desktop tab before it owns a remote session.
class ConnectionTab extends ChangeNotifier {
  ConnectionTab(this.label);

  final String label;
  final loadingKey = GlobalKey();
  final _closed = Completer<void>();
  Future<void> get closed => _closed.future;
  bool get isClosed => _closed.isCompleted;

  SessionStateKind _stage = SessionStateKind.connecting;
  bool approvalSeen = false;
  String? _notice;
  String? _sas;
  VoidCallback? _usePassword;
  Widget? _card;

  void begin({String? notice, VoidCallback? usePassword}) {
    _stage = SessionStateKind.connecting;
    approvalSeen = false;
    _notice = notice;
    _sas = null;
    _usePassword = usePassword;
    _card = null;
    notifyListeners();
  }

  void stage(SessionStateKind value) {
    _stage = value;
    if (value == SessionStateKind.waitingApproval) approvalSeen = true;
    notifyListeners();
  }

  void sas(String value) {
    _sas = value;
    notifyListeners();
  }

  /// Shows a card in the tab and dismisses it if the tab is closed.
  Future<T?> ask<T>(Widget Function(ValueChanged<T?>) build) {
    final answer = Completer<T?>();
    _card = KeyedSubtree(
      key: ObjectKey(answer),
      child: build((value) {
        if (!answer.isCompleted) answer.complete(value);
      }),
    );
    notifyListeners();
    return Future.any([answer.future, closed.then((_) => null)]);
  }

  void close() {
    if (!isClosed) _closed.complete();
  }
}

/// The loading screen or input/error card inside a pending desktop tab.
class ConnectionTabPage extends StatelessWidget {
  const ConnectionTabPage({super.key, required this.connection, required this.onClose});

  final ConnectionTab connection;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {const SingleActivator(LogicalKeyboardKey.escape): onClose},
    child: FocusScope(
      autofocus: true,
      child: ListenableBuilder(
        listenable: connection,
        builder: (context, _) {
          final l = context.l10n;
          if (connection._card case final card?) return card;
          final waiting = connection._stage == SessionStateKind.waitingApproval;
          final sas = connection._sas;
          return SessionLoadingLayer(
            key: connection.loadingKey,
            progress: SessionLoadProgress.of(
              SessionState(connection._stage),
              hasPicture: false,
              approvalSeen: connection.approvalSeen,
            ),
            peerName: connection.label,
            actions: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (connection._notice case final notice?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: KdTokens.s12),
                    child: KdBanner(tone: KdTone.warning, title: notice),
                  ),
                if (waiting && sas != null)
                  Tooltip(
                    message: l.sessionSasHint,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: KdTokens.s8),
                      child: SelectableText('${l.sessionInfoSas}: $sas'),
                    ),
                  ),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: KdTokens.s8,
                  children: [
                    OutlinedButton(
                      key: const ValueKey('connect-cancel'),
                      autofocus: true,
                      onPressed: onClose,
                      child: Text(l.actionCancel),
                    ),
                    if (waiting && connection._usePassword != null)
                      TextButton(
                        key: const ValueKey('use-password'),
                        onPressed: connection._usePassword,
                        child: Text(l.connectSwitchToPassword),
                      ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    ),
  );
}
