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
      _session.incoming.listen((item) {
        _writes = _writes
            .then((_) async {
              if (_session.enabled && !_disposed) await _apply(item);
            })
            .catchError((Object _) {});
      }),
    ];
  }

  final AppClipboardSync _session;
  final Object _source = Object();
  // These sessions all use the same GTK selection. Serialize writes and keep
  // the representation GTK actually exposes with the session that supplied it.
  static Future<void> _writes = Future.value();
  static ({Object source, ClipboardContent item})? _remote;
  late final List<StreamSubscription<Object?>> _subscriptions;
  Future<void> _pending = Future.value();
  ClipboardContent? _last;
  bool _disposed = false;

  /// Offers a remote clipboard item to the desktop session that gained focus.
  Future<void> syncFromOtherSession() => _enqueue(() => _offer(peerOnly: true));

  Future<void> _enqueue(Future<void> Function() operation) {
    _pending = _pending
        .then((_) async {
          if (_session.enabled && !_disposed) await operation();
        })
        .catchError((Object _) {
          // The selection can disappear on focus change or a permission can be revoked.
        });
    return _pending;
  }

  Future<void> _offer({bool peerOnly = false}) async {
    final writes = _writes;
    await writes;
    final item = await _read();
    if (!identical(writes, _writes)) return;
    final remote = _remote;
    final fromPeer = remote != null && item == remote.item;
    if (!fromPeer) _remote = null;
    if (item == null || !_session.enabled || _disposed) return;
    if (peerOnly ? !fromPeer || remote.source == _source : fromPeer || item == _last) return;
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
    final actual = await _read();
    _last = actual;
    _remote = actual == null ? null : (source: _source, item: actual);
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
