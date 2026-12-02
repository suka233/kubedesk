import 'dart:async';
import 'dart:typed_data';

import '../api/errors.dart';
import '../api/models.dart';
import '../api/session.dart';
import 'mock_options.dart';

/// Mock clipboard synchronisation.
class MockClipboardSync implements AppClipboardSync {
  MockClipboardSync({this.appManaged = false}) : _enabled = !appManaged;

  @override
  final bool appManaged;
  bool _enabled;
  bool _closed = false;
  ClipboardEvent? _last;
  final StreamController<bool> _enabledController = StreamController.broadcast();
  final StreamController<ClipboardEvent> _events = StreamController.broadcast();
  final _incoming = StreamController<ClipboardContent>.broadcast();

  @override
  bool get enabled => _enabled;
  @override
  Stream<bool> get enabledChanges => _enabledController.stream;
  @override
  ClipboardEvent? get last => _last;
  @override
  Stream<ClipboardEvent> get events => _events.stream;
  @override
  Stream<ClipboardContent> get incoming => _incoming.stream;

  @override
  Future<void> setEnabled(bool enabled) async {
    if (_closed) throw const KdError('closed', 'The session has ended');
    if (_enabled == enabled) return;
    _enabled = enabled;
    _enabledController.add(enabled);
  }

  /// Pretends the remote side copied [text]. Ignored while sync is off.
  void simulateReceived(String text) =>
      _record(ClipboardDirection.received, ClipboardContent.text(text));

  /// Pretends the remote side copied a PNG. Ignored while sync is off.
  void simulateReceivedImage(Uint8List png) =>
      _record(ClipboardDirection.received, ClipboardContent.png(png));

  /// Pretends the local clipboard was sent to the remote side.
  void simulateSent(String text) => _record(ClipboardDirection.sent, ClipboardContent.text(text));

  @override
  Future<void> send(ClipboardContent content) async {
    if (_closed) throw const KdError('closed', 'The session has ended');
    if (!appManaged) {
      throw const KdError('unsupported', 'Clipboard content is managed by the platform');
    }
    if (!_enabled) throw const KdError(KdErrorCode.permissionDenied, 'Clipboard sync is off');
    _record(ClipboardDirection.sent, content);
  }

  void _record(ClipboardDirection direction, ClipboardContent content) {
    if (!_enabled) return;
    final (kind, summary) = switch (content) {
      ClipboardText(:final text) => (
        ClipboardKind.text,
        String.fromCharCodes(
          text.replaceAll(RegExp(r'\r\n|[\r\n\u0085\u2028\u2029]'), ' ').runes.take(40),
        ),
      ),
      ClipboardPng() => (ClipboardKind.image, 'Image'),
    };
    final event = ClipboardEvent(
      direction: direction,
      kind: kind,
      summary: summary,
      at: DateTime.now(),
    );
    _last = event;
    _events.add(event);
    if (appManaged && direction == ClipboardDirection.received) _incoming.add(content);
  }

  void dispose() {
    _closed = true;
    if (_enabled) _enabledController.add(false);
    _enabled = false;
    unawaited(_enabledController.close());
    unawaited(_events.close());
    unawaited(_incoming.close());
  }
}

/// Mock chat; the peer answers once after every message when animation is on.
class MockChat implements Chat {
  MockChat({required this.options, this.failWhenClosed = false});

  final MockOptions options;

  /// Whether sending after [dispose] throws instead of being dropped. The
  /// host side of a session behaves like that once the session is over.
  final bool failWhenClosed;
  final List<ChatMessage> _messages = [];
  final StreamController<List<ChatMessage>> _changes = StreamController.broadcast();
  final List<Timer> _timers = [];
  bool _closed = false;
  int _seq = 0;

  static const _replies = [
    'Got it.',
    'One moment, checking.',
    'Thanks, that works for me.',
    'Can you share your screen size?',
  ];

  @override
  List<ChatMessage> get messages => List.unmodifiable(_messages);

  @override
  Stream<List<ChatMessage>> get changes => _changes.stream;

  @override
  Future<void> send(String text) async {
    if (_closed && failWhenClosed) throw const KdError('closed', 'The session has ended');
    if (_closed || text.trim().isEmpty) return;
    _add(text, fromMe: true);
    if (options.animate) {
      _timers.add(
        Timer(
          const Duration(milliseconds: 1200),
          () => _add(_replies[_seq % _replies.length], fromMe: false),
        ),
      );
    }
  }

  /// Adds a message written by the remote user.
  void simulateRemote(String text) => _add(text, fromMe: false);

  void _add(String text, {required bool fromMe}) {
    if (_closed) return;
    _messages.add(ChatMessage(id: 'msg-${++_seq}', text: text, fromMe: fromMe, at: DateTime.now()));
    _changes.add(messages);
  }

  void dispose() {
    _closed = true;
    for (final t in _timers) {
      t.cancel();
    }
    unawaited(_changes.close());
  }
}
