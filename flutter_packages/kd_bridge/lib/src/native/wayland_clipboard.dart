import 'dart:async';

import 'package:flutter/services.dart';

import '../../kd_bridge.dart';

/// Synchronizes GTK text and PNG selections when no X11 clipboard is present.
class WaylandClipboard {
  WaylandClipboard(this._session) {
    _subscriptions = [
      SystemClipboardImages.changes.listen((_) => _enqueue(_offer)),
      _session.enabledChanges.listen((enabled) {
        if (enabled) _enqueue(_offer);
      }),
      _session.incoming.listen((item) => _enqueue(() => _apply(item))),
    ];
  }

  final AppClipboardSync _session;
  late final List<StreamSubscription<Object?>> _subscriptions;
  Future<void> _pending = Future.value();
  ClipboardContent? _last;
  bool _disposed = false;

  void _enqueue(Future<void> Function() operation) {
    _pending = _pending
        .then((_) async {
          if (_session.enabled && !_disposed) await operation();
        })
        .catchError((Object _) {
          // The selection can disappear on focus change or a permission can be revoked.
        });
  }

  Future<void> _offer() async {
    final item = await _read();
    if (item == null || item == _last || !_session.enabled || _disposed) return;
    await _session.send(item);
    _last = item;
  }

  Future<void> _apply(ClipboardContent item) async {
    switch (item) {
      case ClipboardText(:final text):
        await Clipboard.setData(ClipboardData(text: text));
      case ClipboardPng(:final bytes):
        await SystemClipboardImages.writePng(bytes);
    }
    // GTK can re-encode PNG selections. Cache the actual clipboard copy so the
    // owner-change notification does not send the peer its own image back.
    _last = await _read();
  }

  Future<ClipboardContent?> _read() async {
    const timeout = Duration(seconds: 2);
    final text = (await Clipboard.getData(Clipboard.kTextPlain).timeout(timeout))?.text;
    if (text != null && text.isNotEmpty) return ClipboardContent.text(text);
    final bytes = await SystemClipboardImages.readPng().timeout(timeout);
    return bytes == null ? null : ClipboardContent.png(bytes);
  }

  Future<void> dispose() async {
    _disposed = true;
    await Future.wait(_subscriptions.map((subscription) => subscription.cancel()));
  }
}
