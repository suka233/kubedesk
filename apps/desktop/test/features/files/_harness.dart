import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

/// Hosts [child] with the real theme and localisations.
Widget harness(
  Widget child, {
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: KdTheme.light(),
    darkTheme: KdTheme.dark(),
    themeMode: brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
    locale: locale,
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    home: Scaffold(body: child),
  );
}

/// Sets the logical window size of a widget test.
void setTestSize(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

FileEntry file(String name, int size, {DateTime? modified}) => FileEntry(
  name: name,
  isDir: false,
  size: size,
  modified: modified ?? DateTime(2026, 11, 10, 9, 30),
);

FileEntry dir(String name, {DateTime? modified}) => FileEntry(
  name: name,
  isDir: true,
  size: 0,
  modified: modified ?? DateTime(2026, 11, 9, 18, 5),
);

/// One recorded call to [FakeFileTransfer].
class TransferCall {
  TransferCall(this.op, this.paths, this.dir);

  final String op;
  final List<String> paths;
  final String dir;

  @override
  String toString() => '$op($paths -> $dir)';
}

/// Deterministic [FileTransfer] with a tiny local and remote tree.
class FakeFileTransfer implements FileTransfer {
  FakeFileTransfer() {
    local = {
      '/home/demo': [
        dir('Documents'),
        dir('Downloads'),
        file('notes.txt', 1200),
        file('photo.jpg', 2400000),
        file('report.pdf', 310000),
      ],
      '/home/demo/Documents': [
        file('contract.docx', 52000),
        file('budget.xlsx', 18000),
      ],
      '/home/demo/Downloads': [],
      '/home': [dir('demo')],
      '/': [dir('home')],
    };
    remote = {
      r'C:\Users\demo': [
        dir('Desktop'),
        dir('Projects'),
        file('build.zip', 48000000),
        file('readme.md', 900),
        file('server.log', 7300),
      ],
      r'C:\Users\demo\Desktop': [file('todo.txt', 80)],
      r'C:\Users\demo\Projects': [],
      r'C:\Users': [dir('demo')],
      r'C:\': [dir('Users')],
    };
  }

  late final Map<String, List<FileEntry>> local;
  late final Map<String, List<FileEntry>> remote;
  final List<TransferCall> calls = [];
  final List<String> jobCalls = [];
  final List<(String, ConflictPolicy, bool)> resolutions = [];
  final StreamController<List<TransferJob>> _jobs = StreamController.broadcast();
  List<TransferJob> _current = const [];
  bool failRemoteOps = false;

  /// Replaces the job list and notifies listeners.
  void emitJobs(List<TransferJob> jobs) {
    _current = jobs;
    _jobs.add(jobs);
  }

  @override
  Future<List<FileEntry>> listLocal(String path) async => _list(local, path);

  @override
  Future<List<FileEntry>> listRemote(String path) async => _list(remote, path);

  List<FileEntry> _list(Map<String, List<FileEntry>> tree, String path) {
    final l = tree[path];
    if (l == null) throw const KdError(KdErrorCode.notFound);
    return [...l];
  }

  @override
  Future<String> localHome() async => '/home/demo';

  @override
  Future<String> remoteHome() async => r'C:\Users\demo';

  @override
  String get localSeparator => '/';

  @override
  String get remoteSeparator => r'\';

  @override
  Stream<List<TransferJob>> get jobs => _jobs.stream;

  @override
  List<TransferJob> get currentJobs => _current;

  TransferJob _newJob(TransferDirection d, String source, String target) => TransferJob(
    id: 'job-${calls.length}',
    direction: d,
    source: source,
    target: target,
    totalBytes: 1000,
    doneBytes: 0,
    state: TransferState.queued,
  );

  @override
  Future<TransferJob> upload(
    List<String> localPaths,
    String remoteDir, {
    ConflictPolicy policy = ConflictPolicy.ask,
  }) async {
    calls.add(TransferCall('upload', localPaths, remoteDir));
    return _newJob(TransferDirection.upload, localPaths.first, remoteDir);
  }

  @override
  Future<TransferJob> download(
    List<String> remotePaths,
    String localDir, {
    ConflictPolicy policy = ConflictPolicy.ask,
  }) async {
    calls.add(TransferCall('download', remotePaths, localDir));
    return _newJob(TransferDirection.download, remotePaths.first, localDir);
  }

  @override
  Future<void> pause(String jobId) async => jobCalls.add('pause:$jobId');

  @override
  Future<void> resume(String jobId) async => jobCalls.add('resume:$jobId');

  @override
  Future<void> cancel(String jobId) async => jobCalls.add('cancel:$jobId');

  @override
  Future<void> resolveConflict(
    String jobId,
    ConflictPolicy policy, {
    bool applyToAll = false,
  }) async {
    resolutions.add((jobId, policy, applyToAll));
  }

  void _checkRemoteOp() {
    if (failRemoteOps) throw const KdError(KdErrorCode.network);
  }

  @override
  Future<void> mkdirRemote(String path) async {
    _checkRemoteOp();
    calls.add(TransferCall('mkdir', [path], ''));
    final i = path.lastIndexOf(r'\');
    remote[path.substring(0, i)]!.add(dir(path.substring(i + 1)));
    remote[path] = [];
  }

  @override
  Future<void> removeRemote(String path) async {
    _checkRemoteOp();
    calls.add(TransferCall('remove', [path], ''));
    final i = path.lastIndexOf(r'\');
    remote[path.substring(0, i)]!.removeWhere(
      (e) => e.name == path.substring(i + 1),
    );
  }

  @override
  Future<void> renameRemote(String from, String to) async {
    _checkRemoteOp();
    calls.add(TransferCall('rename', [from, to], ''));
    final i = from.lastIndexOf(r'\');
    final list = remote[from.substring(0, i)]!;
    final idx = list.indexWhere((e) => e.name == from.substring(i + 1));
    final old = list[idx];
    list[idx] = FileEntry(
      name: to.substring(to.lastIndexOf(r'\') + 1),
      isDir: old.isDir,
      size: old.size,
      modified: old.modified,
    );
  }
}

class FakeChat implements Chat {
  FakeChat([List<ChatMessage> initial = const []]) : _messages = [...initial];

  final List<ChatMessage> _messages;
  final StreamController<List<ChatMessage>> _changes = StreamController.broadcast();
  final List<String> sent = [];
  bool failNext = false;

  @override
  List<ChatMessage> get messages => List.unmodifiable(_messages);

  @override
  Stream<List<ChatMessage>> get changes => _changes.stream;

  @override
  Future<void> send(String text) async {
    if (failNext) {
      failNext = false;
      throw const KdError(KdErrorCode.network);
    }
    sent.add(text);
    receive(
      ChatMessage(
        id: 'm${_messages.length}',
        text: text,
        fromMe: true,
        at: DateTime.now(),
      ),
    );
  }

  /// Adds a message as if it arrived from the peer (or was sent by us).
  void receive(ChatMessage m) {
    _messages.add(m);
    _changes.add(List.unmodifiable(_messages));
  }
}

/// A [RemoteSession] that only knows what the file and chat panels use.
class FakeSession implements RemoteSession {
  FakeSession({FileTransfer? files, Chat? chat, this.peerName = 'Office PC'})
    : files = files ?? FakeFileTransfer(),
      chat = chat ?? FakeChat();

  @override
  final FileTransfer files;
  @override
  final Chat chat;
  @override
  final String peerName;

  @override
  String get sessionId => 'fake-session';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

TransferJob job(
  String id, {
  TransferState state = TransferState.running,
  TransferDirection direction = TransferDirection.upload,
  String source = '/home/demo/photo.jpg',
  String target = r'C:\Users\demo\photo.jpg',
  int total = 10000000,
  int done = 4000000,
  int rate = 2000000,
  String? error,
  TransferConflict? conflict,
}) => TransferJob(
  id: id,
  direction: direction,
  source: source,
  target: target,
  totalBytes: total,
  doneBytes: done,
  state: state,
  error: error,
  conflict: conflict,
  bytesPerSecond: rate,
);

TransferConflict conflictFor(String name) => TransferConflict(
  fileName: name,
  existingSize: 1200000,
  existingModified: DateTime(2026, 11, 1, 8, 0),
  incomingSize: 1500000,
  incomingModified: DateTime(2026, 11, 12, 16, 45),
);

/// Lets animations finish without waiting for endless ones (the pulsing
/// "transferring" dot never settles, so `pumpAndSettle` would spin).
Future<void> settle(WidgetTester tester) async {
  // Stream events reach widgets one frame after they are emitted, so build a
  // few frames first, then let animations (200-320 ms) run to the end.
  await tester.pump();
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}
