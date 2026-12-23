import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../kd_bridge.dart';
import 'generated/api.dart' as rust;
import 'native_session.dart';
import 'wayland_clipboard.dart';

typedef FeatureCall = Future<dynamic> Function(Map<String, Object?> request);

/// Protocol-relative file namespace rooted at the desktop home or mobile sandbox.
class NativeFiles implements FileTransfer {
  NativeFiles(this.call);
  final FeatureCall call;
  static String _wire(String path) => path.startsWith('/') ? path.substring(1) : path;
  static String _visible(String path) => '/${_wire(path)}';
  final _changes = StreamController<List<TransferJob>>.broadcast();
  List<TransferJob> _jobs = [];
  @override
  String get localSeparator => '/';
  @override
  String get remoteSeparator => '/';
  @override
  List<TransferJob> get currentJobs => List.unmodifiable(_jobs);
  @override
  Stream<List<TransferJob>> get jobs => _changes.stream;
  static TransferJob decode(Map<String, dynamic> j) => TransferJob(
    id: j['id'] as String,
    direction: TransferDirection.values.byName(j['direction'] as String),
    source: (j['sources'] as List).join(', '),
    target: j['target'] as String,
    totalBytes: j['total'] as int,
    doneBytes: j['done'] as int,
    state: j['state'] == 'cancelled'
        ? TransferState.failed
        : TransferState.values.byName(j['state'] as String),
    error: j['state'] == 'cancelled' ? 'cancelled: partial files retained' : j['error'] as String?,
    conflict: j['conflict'] == null
        ? null
        : TransferConflict(
            fileName: j['conflict'] as String,
            existingSize: 0,
            existingModified: DateTime.fromMillisecondsSinceEpoch(0),
            incomingSize: 0,
            incomingModified: DateTime.fromMillisecondsSinceEpoch(0),
          ),
    bytesPerSecond: (j['speed'] as num).round(),
  );
  void receive(String payload) {
    _jobs = (jsonDecode(payload) as List).map((e) => decode(e as Map<String, dynamic>)).toList();
    _changes.add(currentJobs);
  }

  Future<List<FileEntry>> _list(String kind, String path) async =>
      ((await call({'kind': kind, 'path': _wire(path)})) as List)
          .map(
            (dynamic e) => FileEntry(
              name: e['name'] as String,
              isDir: e['directory'] as bool,
              size: e['size'] as int,
              modified: DateTime.fromMillisecondsSinceEpoch(e['modified'] as int),
            ),
          )
          .toList();
  @override
  Future<List<FileEntry>> listRemote(String path) => _list('list_remote', path);
  @override
  Future<List<FileEntry>> listLocal(String path) => _list('list_local', path);
  @override
  Future<String> localHome() async => _visible((await call({'kind': 'local_home'})) as String);
  @override
  Future<String> remoteHome() async => _visible((await call({'kind': 'remote_home'})) as String);
  Future<TransferJob> _enqueue(
    String kind,
    List<String> paths,
    String target,
    ConflictPolicy policy,
  ) async {
    final result = decode(
      (await call({
            'kind': kind,
            'paths': paths.map(_wire).toList(),
            'target': _wire(target),
            'policy': policy.name,
          }))
          as Map<String, dynamic>,
    );
    // A progress event may have arrived before the enqueue response.
    if (!_jobs.any((job) => job.id == result.id)) {
      _jobs = [..._jobs, result];
      _changes.add(currentJobs);
    }
    return _jobs.firstWhere((job) => job.id == result.id);
  }

  @override
  Future<TransferJob> upload(
    List<String> localPaths,
    String remoteDir, {
    ConflictPolicy policy = ConflictPolicy.ask,
  }) => _enqueue('upload', localPaths, remoteDir, policy);
  @override
  Future<TransferJob> download(
    List<String> remotePaths,
    String localDir, {
    ConflictPolicy policy = ConflictPolicy.ask,
  }) => _enqueue('download', remotePaths, localDir, policy);
  Future<void> _job(String kind, String id) async {
    await call({'kind': kind, 'job': int.parse(id)});
  }

  @override
  Future<void> pause(String jobId) => _job('pause', jobId);
  @override
  Future<void> resume(String jobId) => _job('resume', jobId);
  @override
  Future<void> cancel(String jobId) => _job('cancel', jobId);
  @override
  Future<void> resolveConflict(
    String jobId,
    ConflictPolicy policy, {
    bool applyToAll = false,
  }) async {
    await call({
      'kind': 'conflict',
      'job': int.parse(jobId),
      'policy': policy.name,
      'apply_all': applyToAll,
    });
  }

  @override
  Future<void> mkdirRemote(String path) async {
    await call({'kind': 'mkdir', 'path': _wire(path)});
  }

  @override
  Future<void> removeRemote(String path) async {
    await call({'kind': 'remove', 'path': _wire(path)});
  }

  @override
  Future<void> renameRemote(String from, String to) async {
    await call({'kind': 'rename', 'path': _wire(from), 'target': _wire(to)});
  }

  Future<void> dispose() => _changes.close();
}

class NativeClipboard implements AppClipboardSync {
  NativeClipboard(this.call, {required this.appManaged, required this.sendContent}) {
    if (Platform.isLinux && appManaged) _wayland = WaylandClipboard(this);
  }
  final FeatureCall call;
  final Future<void> Function(rust.ClipboardContentInfo) sendContent;
  WaylandClipboard? _wayland;
  @override
  final bool appManaged;
  bool _enabled = false;
  int _epoch = 0;
  int _revision = 0;
  ClipboardEvent? _last;
  final _changes = StreamController<bool>.broadcast();
  final _events = StreamController<ClipboardEvent>.broadcast();
  final _incoming = StreamController<ClipboardContent>.broadcast();
  @override
  bool get enabled => _enabled;
  @override
  Stream<bool> get enabledChanges => _changes.stream;
  @override
  ClipboardEvent? get last => _last;
  @override
  Stream<ClipboardEvent> get events => _events.stream;
  @override
  Stream<ClipboardContent> get incoming => _incoming.stream;

  /// Replays a peer's desktop clipboard item through this connection.
  Future<void> syncFromOtherSession() async {
    if (_wayland case final clipboard?) {
      await clipboard.syncFromOtherSession();
    } else if (!appManaged) {
      await call({'kind': 'clipboard_sync'});
    }
  }

  @override
  Future<void> setEnabled(bool enabled) async {
    final epoch = _epoch;
    final state = await call({'kind': 'clipboard', 'enabled': enabled}) as Map<String, dynamic>;
    if (_epoch == epoch) _applyState(state);
  }

  void receiveState(String payload) => _applyState(jsonDecode(payload) as Map<String, dynamic>);

  void _applyState(Map<String, dynamic> state) {
    final revision = state['revision'] as int;
    if (revision < _revision) return;
    _revision = revision;
    _updateEnabled(state['enabled'] as bool);
  }

  /// Resets state when a session ends or changes to a different peer connection.
  void reset() {
    _epoch++;
    _revision = 0;
    _updateEnabled(false);
  }

  void _updateEnabled(bool value) {
    if (_enabled != value) {
      _enabled = value;
      _changes.add(value);
    }
  }

  void receive(String payload, [rust.ClipboardContentInfo? content]) {
    final j = jsonDecode(payload) as Map<String, dynamic>;
    final format = j['format'] as String;
    final kind = format.contains('PNG')
        ? ClipboardKind.image
        : format.contains('FILE')
        ? ClipboardKind.files
        : ClipboardKind.text;
    final received = j['received'] == true;
    final supported = j['supported'] != false;
    final event = ClipboardEvent(
      direction: received ? ClipboardDirection.received : ClipboardDirection.sent,
      kind: kind,
      summary: !supported
          ? 'Unsupported content'
          : switch (kind) {
              ClipboardKind.text => j['preview'] as String? ?? 'Text',
              ClipboardKind.image => 'Image',
              ClipboardKind.files => 'Files',
            },
      at: DateTime.now(),
      supported: supported,
    );
    _last = event;
    _events.add(event);
    if (appManaged && received && supported && content != null) {
      final item = switch ((kind, content.text, content.png)) {
        (ClipboardKind.text, final String text, null) => ClipboardContent.text(text),
        (ClipboardKind.image, null, final Uint8List png) => ClipboardContent.png(png),
        _ => null,
      };
      if (item != null) _incoming.add(item);
    }
  }

  @override
  Future<void> send(ClipboardContent content) async {
    if (!appManaged) {
      throw const KdError('unsupported', 'Clipboard content is managed by the platform');
    }
    await sendContent(switch (content) {
      ClipboardText(:final text) => rust.ClipboardContentInfo(text: text),
      ClipboardPng(:final bytes) => rust.ClipboardContentInfo(png: bytes),
    });
  }

  Future<void> dispose() async {
    await _wayland?.dispose();
    reset();
    await _changes.close();
    await _events.close();
    await _incoming.close();
  }
}

class NativeTerminal implements RemoteTerminal {
  NativeTerminal(this.id, this.call);
  final String id;
  final FeatureCall call;
  final _events = StreamController<TerminalUpdate>.broadcast();
  @override
  Stream<TerminalUpdate> get events => _events.stream;
  bool _closed = false;
  void receive(Map<String, dynamic> j) {
    if (_closed) return;
    _events.add(
      TerminalUpdate(
        data: j['data'] == null ? null : base64Decode(j['data'] as String),
        exitCode: j['exit'] as int?,
        error: j['error'] as String?,
      ),
    );
    if (j['exit'] != null) {
      _closed = true;
      unawaited(_events.close());
    }
  }

  @override
  Future<void> write(Uint8List bytes) async {
    await call({'kind': 'terminal_write', 'handle': id, 'data': base64Encode(bytes)});
  }

  @override
  Future<void> resize(int rows, int columns) async {
    await call({'kind': 'terminal_resize', 'handle': id, 'rows': rows, 'columns': columns});
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    await call({'kind': 'terminal_close', 'handle': id});
    dispose();
  }

  void dispose() {
    if (_closed) return;
    _closed = true;
    unawaited(_events.close());
  }
}

class NativePortForward implements RemotePortForward {
  NativePortForward(this.id, this.localAddress, this.call);
  final String id;
  @override
  final String localAddress;
  final FeatureCall call;
  final _changes = StreamController<int>.broadcast();
  int _connections = 0;

  @override
  int get connections => _connections;
  @override
  Stream<int> get connectionChanges => _changes.stream;

  void receive(int connections) {
    if (_connections == connections || _changes.isClosed) return;
    _connections = connections;
    _changes.add(connections);
  }

  @override
  Future<void> close() async {
    await call({'kind': 'forward_close', 'handle': id});
  }

  void dispose() {
    receive(0);
    unawaited(_changes.close());
  }
}

/// Sends feature metadata and terminal bytes; screen pixels use the texture ABI.
Future<dynamic> featureCall(String session, Map<String, Object?> request) async => jsonDecode(
  await nativeCall(() => rust.featureCall(sessionId: session, payload: jsonEncode(request))),
);
