import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../session/session_loading.dart';
import 'connect_cards.dart';

/// What a card in a connecting tab asks of the user. It decides what the bricks
/// and the steps show around the card.
enum ConnectCardKind {
  /// The device wants a password: the step of the secure link, waiting for it.
  password,

  /// The device has another identity than before: the same step, with a warning.
  identity,

  /// The attempt failed: the step where it stopped is marked.
  failure,
}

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
  ConnectCardKind? _cardKind;

  void begin({String? notice, VoidCallback? usePassword}) {
    _stage = SessionStateKind.connecting;
    approvalSeen = false;
    _notice = notice;
    _sas = null;
    _usePassword = usePassword;
    _card = null;
    _cardKind = null;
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
  Future<T?> ask<T>(Widget Function(ValueChanged<T?>) build, {required ConnectCardKind kind}) {
    final answer = Completer<T?>();
    _cardKind = kind;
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

/// The loading screen of a pending desktop tab, with the steps that need the
/// user (password, identity check, a failure) as cards on the same ground: the
/// bricks and the steps stay where they are, and the card comes in below them.
class ConnectionTabPage extends StatelessWidget {
  const ConnectionTabPage({super.key, required this.connection, required this.onClose});

  final ConnectionTab connection;
  final VoidCallback onClose;

  /// The steps as they are while [connection] shows what it shows.
  SessionLoadProgress _progress() {
    final reached =
        SessionLoadProgress.of(
          SessionState(connection._stage),
          hasPicture: false,
          approvalSeen: connection.approvalSeen,
        ) ??
        const SessionLoadProgress(stage: SessionLoadStage.connecting);
    return switch (connection._cardKind) {
      null => reached,
      // Both are part of securing the link, and the other side is not asked.
      ConnectCardKind.password ||
      ConnectCardKind.identity => const SessionLoadProgress(stage: SessionLoadStage.authenticating),
      ConnectCardKind.failure => SessionLoadProgress(
        stage: reached.stage,
        approvalSeen: reached.approvalSeen,
        failed: true,
      ),
    };
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {const SingleActivator(LogicalKeyboardKey.escape): onClose},
    child: FocusScope(
      autofocus: true,
      child: ListenableBuilder(
        listenable: connection,
        builder: (context, _) {
          final l = context.l10n;
          final waiting = connection._stage == SessionStateKind.waitingApproval;
          final sas = connection._sas;
          final notice = connection._notice;
          return SessionLoadingLayer(
            key: connection.loadingKey,
            progress: _progress(),
            peerName: connection.label,
            card: connection._card,
            notice: notice == null
                ? null
                : Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 440),
                      child: ConnectNote(text: notice, tone: KdTone.warning),
                    ),
                  ),
            verification: waiting && sas != null
                ? ConnectSasPanel(sas: sas, peerName: connection.label)
                : null,
            actions: Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: KdTokens.s8,
              runSpacing: KdTokens.s8,
              children: [
                OutlinedButton(
                  key: const ValueKey('connect-cancel'),
                  autofocus: true,
                  onPressed: onClose,
                  child: Text(l.actionCancel),
                ),
                if (waiting && connection._usePassword != null)
                  TextButton.icon(
                    key: const ValueKey('use-password'),
                    onPressed: connection._usePassword,
                    icon: const Icon(Icons.lock_outline_rounded, size: 16),
                    label: Text(l.connectSwitchToPassword),
                  ),
              ],
            ),
          );
        },
      ),
    ),
  );
}
