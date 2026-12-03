import 'dart:async';
import 'dart:math' as math;

import '../api/errors.dart';
import '../api/files.dart';
import '../api/models.dart';
import 'mock_demo.dart';
import 'mock_options.dart';

class _Node {
  _Node(this.name, {required this.isDir, this.size = 0, DateTime? modified})
    : modified = modified ?? DateTime.now(),
      children = isDir ? <String, _Node>{} : null;

  String name;
  final bool isDir;
  int size;
  DateTime modified;
  final Map<String, _Node>? children;

  int get totalSize {
    if (!isDir) return size;
    var sum = 0;
    for (final c in children!.values) {
      sum += c.totalSize;
    }
    return sum;
  }
}

/// One file or directory found below a transfer source.
class MockFlatItem {
  MockFlatItem(this.relative, this.isDir, this.size, this.modified);

  /// Path below the transfer root, starting with the root's own name.
  final List<String> relative;
  final bool isDir;
  final int size;
  final DateTime modified;
}

/// Which family of operating system a [MockFileSystem] imitates.
enum MockFsFlavor { mac, linux, windows }

/// In-memory file system with POSIX or Windows path syntax.
class MockFileSystem {
  MockFileSystem({required this.flavor, this._homeDirectory}) : _root = _Node('', isDir: true);

  /// A file system for the public demonstration: the folders of a fictional
  /// working day, named in the selected language and dated from [now].
  factory MockFileSystem.demo(
    MockFsFlavor flavor, {
    required bool chinese,
    required DateTime now,
    required String user,
  }) {
    final home = switch (flavor) {
      MockFsFlavor.mac => '/Users/$user',
      MockFsFlavor.linux => '/home/$user',
      MockFsFlavor.windows => 'C:\\Users\\$user',
    };
    final fs = MockFileSystem(flavor: flavor, homeDirectory: home).._createdAt = now;
    String t(String zh, String en) => chinese ? zh : en;
    void file(String rel, int size, double daysAgo) => fs.addFile(
      _relJoin(fs, home, rel),
      size: size,
      modified: now.subtract(Duration(minutes: (daysAgo * 24 * 60).round())),
    );
    final launch = t('图片/发布会素材', 'Pictures/Launch assets');
    for (final (i, item) in mockDemoLaunchFiles.indexed) {
      final name = chinese ? item.zh : item.en;
      switch (item.kind) {
        case MockDemoFileKind.image:
          file('$launch/$name.png', item.bytes, 0.3 + i * 0.4);
        case MockDemoFileKind.folder:
          for (var n = 1; n <= 3; n++) {
            file('$launch/$name/${t('照片', 'Photo')} 0$n.jpg', 4118320 + n * 91200, 1.5);
          }
        case MockDemoFileKind.document:
          file('$launch/$name.pdf', item.bytes, 2 + i * 0.3);
        case MockDemoFileKind.sheet:
          file('$launch/$name.xlsx', item.bytes, 1.2);
      }
    }
    file('${t('文档', 'Documents')}/${t('会议纪要 11月', 'Meeting notes November')}.md', 8421, 1.1);
    file(
      '${t('文档', 'Documents')}/${t('合同', 'Contracts')}/${t('供应商协议', 'Supplier agreement')}.pdf',
      886231,
      22,
    );
    file('${t('文档', 'Documents')}/${t('预算 2027', 'Budget 2027')}.csv', 52340, 5.4);
    if (user == MockDemo.mia.username) {
      // What the designer has at hand on her own computer, to send over.
      file('${t('下载', 'Downloads')}/${t('字体包', 'Font pack')}.zip', 28450117, 4);
      file('${t('下载', 'Downloads')}/${t('发票 11月', 'Invoice November')}.pdf', 204412, 3);
      file('${t('发布会彩排', 'Launch rehearsal')}.mov', 86420913, 0.2);
      file('${t('主视觉 v4', 'Key visual v4')}.png', 2931204, 0.1);
    } else {
      file('${t('桌面', 'Desktop')}/${t('发布会流程', 'Run of show')}.docx', 235880, 0.6);
      file('${t('桌面', 'Desktop')}/${t('待办', 'To do')}.txt', 912, 0.1);
    }
    return fs;
  }

  final String? _homeDirectory;

  /// Time stamped on folders made without one; the real clock when null.
  DateTime? _createdAt;

  /// A file system filled with a believable home directory.
  factory MockFileSystem.seeded(MockFsFlavor flavor) {
    final fs = MockFileSystem(flavor: flavor);
    _seed(fs);
    return fs;
  }

  final MockFsFlavor flavor;
  final _Node _root;

  bool get windowsStyle => flavor == MockFsFlavor.windows;
  String get separator => windowsStyle ? r'\' : '/';

  String get home =>
      _homeDirectory ??
      switch (flavor) {
        MockFsFlavor.mac => '/home/demo',
        MockFsFlavor.linux => '/home/demo',
        MockFsFlavor.windows => r'C:\Users\demo',
      };

  /// Splits [path] into components; the root has none.
  List<String> parts(String path) {
    final pattern = windowsStyle ? RegExp(r'[\\/]+') : RegExp('/+');
    return path.split(pattern).where((s) => s.isNotEmpty).toList();
  }

  String format(List<String> parts) {
    if (windowsStyle) {
      if (parts.isEmpty) return '';
      if (parts.length == 1) return '${parts.first}\\';
      return parts.join('\\');
    }
    return '/${parts.join('/')}';
  }

  String join(String dir, String name) => format([...parts(dir), name]);

  String parentOf(String path) {
    final p = parts(path);
    if (p.isEmpty) return format(p);
    return format(p.sublist(0, p.length - 1));
  }

  String nameOf(String path) {
    final p = parts(path);
    return p.isEmpty ? '' : p.last;
  }

  _Node? _node(List<String> parts) {
    var node = _root;
    for (final p in parts) {
      final next = node.children?[p];
      if (next == null) return null;
      node = next;
    }
    return node;
  }

  bool exists(String path) => _node(parts(path)) != null;
  bool isDirectory(String path) => _node(parts(path))?.isDir ?? false;

  /// Size and modification time of a file or directory, or null.
  FileEntry? stat(String path) {
    final n = _node(parts(path));
    if (n == null) return null;
    return FileEntry(
      name: n.name,
      isDir: n.isDir,
      size: n.isDir ? 0 : n.size,
      modified: n.modified,
    );
  }

  /// Lists directory [path]; throws [KdError] `not_found` when it is missing.
  List<FileEntry> list(String path) {
    final n = _node(parts(path));
    if (n == null || !n.isDir) {
      throw KdError(KdErrorCode.notFound, path);
    }
    final entries = [
      for (final c in n.children!.values)
        FileEntry(name: c.name, isDir: c.isDir, size: c.isDir ? 0 : c.size, modified: c.modified),
    ];
    entries.sort((a, b) {
      if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return entries;
  }

  _Node _ensureDir(List<String> parts) {
    var node = _root;
    for (final p in parts) {
      node = node.children!.putIfAbsent(p, () => _Node(p, isDir: true, modified: _createdAt));
    }
    return node;
  }

  /// Creates directory [path] below an existing parent.
  void mkdir(String path) {
    final p = parts(path);
    if (p.isEmpty) throw KdError(KdErrorCode.notFound, path);
    final parent = _node(p.sublist(0, p.length - 1));
    if (parent == null || !parent.isDir) throw KdError(KdErrorCode.notFound, path);
    if (parent.children!.containsKey(p.last)) throw const KdError(KdErrorCode.exists);
    parent.children![p.last] = _Node(p.last, isDir: true, modified: _createdAt);
  }

  /// Creates directories along [path] as needed.
  void ensureDirectory(String path) => _ensureDir(parts(path));

  /// Adds a file (creating parent directories) or replaces an existing one.
  void addFile(String path, {required int size, DateTime? modified}) {
    final p = parts(path);
    final dir = _ensureDir(p.sublist(0, p.length - 1));
    dir.children![p.last] = _Node(p.last, isDir: false, size: size, modified: modified);
  }

  void remove(String path) {
    final p = parts(path);
    final parent = p.isEmpty ? null : _node(p.sublist(0, p.length - 1));
    if (parent == null || parent.children?.remove(p.last) == null) {
      throw KdError(KdErrorCode.notFound, path);
    }
  }

  /// Renames or moves [from] to the full path [to].
  void rename(String from, String to) {
    final f = parts(from);
    final t = parts(to);
    final node = f.isEmpty ? null : _node(f);
    final fromParent = node == null ? null : _node(f.sublist(0, f.length - 1));
    if (node == null || fromParent == null || t.isEmpty) throw KdError(KdErrorCode.notFound, from);
    final toParent = _node(t.sublist(0, t.length - 1));
    if (toParent == null || !toParent.isDir) throw KdError(KdErrorCode.notFound, to);
    if (toParent.children!.containsKey(t.last)) throw const KdError(KdErrorCode.exists);
    fromParent.children!.remove(f.last);
    node.name = t.last;
    toParent.children![t.last] = node;
  }

  /// Depth-first listing of [path] and everything below it.
  List<MockFlatItem> flatten(String path) {
    final p = parts(path);
    final root = _node(p);
    if (root == null) throw KdError(KdErrorCode.notFound, path);
    final out = <MockFlatItem>[];
    void walk(_Node n, List<String> rel) {
      out.add(MockFlatItem(rel, n.isDir, n.isDir ? 0 : n.size, n.modified));
      if (n.isDir) {
        final kids = n.children!.values.toList()..sort((a, b) => a.name.compareTo(b.name));
        for (final c in kids) {
          walk(c, [...rel, c.name]);
        }
      }
    }

    walk(root, [p.last]);
    return out;
  }

  /// Total bytes below [path].
  int sizeOf(String path) => _node(parts(path))?.totalSize ?? 0;

  /// `name (1).ext` style alternative that does not exist in [dir] yet.
  String uniqueName(String dir, String name) {
    if (!exists(join(dir, name))) return name;
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    for (var i = 1; ; i++) {
      final candidate = '$stem ($i)$ext';
      if (!exists(join(dir, candidate))) return candidate;
    }
  }

  static void _seed(MockFileSystem fs) {
    final base = DateTime.now();
    final home = fs.home;
    void file(String rel, int size, double daysAgo) {
      fs.addFile(
        _relJoin(fs, home, rel),
        size: size,
        modified: base.subtract(Duration(minutes: (daysAgo * 24 * 60).round())),
      );
    }

    void dir(String rel) => fs.ensureDirectory(_relJoin(fs, home, rel));

    file('welcome.txt', 1840, 12);
    file('周报 草稿.md', 5210, 2);
    file('Documents/Quarterly report.xlsx', 482113, 3.2);
    file('Documents/Meeting notes 2026-11.md', 8421, 1.1);
    file('Documents/项目计划.docx', 235880, 9.5);
    file('Documents/Budget 2027.csv', 52340, 5.4);
    file('Documents/Contracts/NDA signed.pdf', 1204552, 40);
    file('Documents/Contracts/Vendor agreement v2.pdf', 886231, 22);
    file('Documents/Contracts/合同扫描件.pdf', 3120874, 61);
    file('Pictures/设计稿 final.png', 3482091, 2.3);
    file('Pictures/IMG_2041.jpg', 4118320, 14);
    file('Pictures/Screenshots/Screenshot 1.png', 612044, 6);
    file('Pictures/Screenshots/Screenshot 2.png', 588120, 6);
    file('Pictures/Holiday 2026/beach.jpg', 5230411, 80);
    file('Pictures/Holiday 2026/sunset.jpg', 4471002, 80);
    file('Downloads/archive.zip', 128450117, 4);
    file(
      fs.windowsStyle ? 'Downloads/setup.exe' : 'Downloads/installer.dmg',
      84220913,
      11,
    );
    file('Downloads/screen recording.mov', 342881204, 1.2);
    file('Downloads/broken-sync.dat', 2048000, 1);
    file('Downloads/readme.txt', 1204, 30);
    file('Desktop/todo.txt', 912, 0.1);
    file('Desktop/Projects/demo-app/src/main.dart', 6204, 2);
    file('Desktop/Projects/demo-app/pubspec.yaml', 812, 2);
    file('Desktop/Projects/demo-app/README.md', 1950, 2);
    file('Desktop/Projects/demo-app/notes/ideas 草稿.txt', 3344, 7);
    dir('Music');
    dir('Videos');

    switch (fs.flavor) {
      case MockFsFlavor.mac:
        fs.ensureDirectory('/home/shared');
        fs.addFile('/Applications/Notes.app/Contents/Info.plist', size: 2048);
        fs.addFile('/Applications/Safari.app/Contents/Info.plist', size: 2048);
        fs.ensureDirectory('/tmp');
        fs.addFile('$home/Library/Preferences/demo.plist', size: 1234);
      case MockFsFlavor.linux:
        fs.addFile('/etc/hostname', size: 12);
        fs.addFile('/var/log/syslog', size: 1843201);
        fs.ensureDirectory('/tmp');
        fs.addFile(
          '$home/Backups/db-2026-11-10.sql',
          size: 91820113,
          modified: base.subtract(const Duration(days: 6)),
        );
      case MockFsFlavor.windows:
        fs.addFile(r'C:\Windows\notepad.exe', size: 201216);
        fs.addFile(r'C:\Program Files\Demo\demo.exe', size: 5120000);
        fs.addFile(r'D:\Data\inventory.xlsx', size: 733184);
        fs.addFile(r'D:\Data\Reports\2026-10.pdf', size: 2188310);
    }
  }

  static String _relJoin(MockFileSystem fs, String home, String rel) =>
      fs.format([...fs.parts(home), ...rel.split('/')]);
}

class _Item {
  _Item(this.rel, this.isDir, this.size, this.modified);

  final List<String> rel;
  final bool isDir;
  final int size;
  final DateTime modified;

  /// Name chosen when a conflict is resolved by renaming.
  String? renamedTo;
  bool started = false;
}

class _Job {
  _Job({
    required this.id,
    required this.direction,
    required this.source,
    required this.target,
    required this.destDir,
    required this.src,
    required this.dst,
    required this.items,
    required this.rate,
    required this.policy,
  }) : total = items.fold(0, (a, b) => a + b.size);

  final String id;
  final TransferDirection direction;
  final String source;
  final String target;
  final String destDir;
  final MockFileSystem src;
  final MockFileSystem dst;
  final List<_Item> items;
  final int rate;
  final int total;

  /// Policy remembered for the rest of the job ([ConflictPolicy.ask] = ask).
  ConflictPolicy policy;
  ConflictPolicy? itemPolicy;
  int index = 0;
  int itemDone = 0;
  int doneBytes = 0;
  TransferState state = TransferState.queued;
  TransferState? statePausedFrom;
  String? error;
  TransferConflict? conflict;
  bool get broken => source.contains('broken');
}

/// Mock [FileTransfer] over two in-memory file systems.
class MockFileTransfer implements FileTransfer {
  MockFileTransfer({
    required this.options,
    required this.local,
    required this.remote,
    math.Random? random,
  }) : _random = random ?? math.Random(7);

  final MockOptions options;

  /// The fake local file system (also reachable from tests).
  final MockFileSystem local;

  /// The fake remote file system.
  final MockFileSystem remote;
  final math.Random _random;

  final List<_Job> _jobs = [];
  final StreamController<List<TransferJob>> _controller = StreamController.broadcast();
  Timer? _timer;
  bool _closed = false;
  int _seq = 0;

  @override
  String get remoteSeparator => remote.separator;
  @override
  String get localSeparator => local.separator;

  Duration get _listDelay => options.stepDelay ~/ 6;

  @override
  Future<String> localHome() async => local.home;
  @override
  Future<String> remoteHome() async => remote.home;

  @override
  Future<List<FileEntry>> listLocal(String path) async {
    await mockWait(_listDelay);
    return local.list(path);
  }

  @override
  Future<List<FileEntry>> listRemote(String path) async {
    await mockWait(_listDelay);
    return remote.list(path);
  }

  @override
  Future<void> mkdirRemote(String path) async {
    await mockWait(_listDelay);
    remote.mkdir(path);
  }

  @override
  Future<void> removeRemote(String path) async {
    await mockWait(_listDelay);
    remote.remove(path);
  }

  @override
  Future<void> renameRemote(String from, String to) async {
    await mockWait(_listDelay);
    remote.rename(from, to);
  }

  @override
  Stream<List<TransferJob>> get jobs => _controller.stream;

  @override
  List<TransferJob> get currentJobs => List.unmodifiable(_jobs.map(_snapshot));

  @override
  Future<TransferJob> upload(
    List<String> localPaths,
    String remoteDir, {
    ConflictPolicy policy = ConflictPolicy.ask,
  }) => _start(TransferDirection.upload, localPaths, remoteDir, policy);

  @override
  Future<TransferJob> download(
    List<String> remotePaths,
    String localDir, {
    ConflictPolicy policy = ConflictPolicy.ask,
  }) => _start(TransferDirection.download, remotePaths, localDir, policy);

  Future<TransferJob> _start(
    TransferDirection direction,
    List<String> paths,
    String destDir,
    ConflictPolicy policy,
  ) async {
    final up = direction == TransferDirection.upload;
    final src = up ? local : remote;
    final dst = up ? remote : local;
    if (!dst.isDirectory(destDir)) throw KdError(KdErrorCode.notFound, destDir);
    for (final p in paths) {
      if (!src.exists(p)) throw KdError(KdErrorCode.notFound, p);
    }
    final created = <_Job>[];
    for (final p in paths) {
      final items = [
        for (final f in src.flatten(p)) _Item(f.relative, f.isDir, f.size, f.modified),
      ];
      final job = _Job(
        id: 'job-${++_seq}',
        direction: direction,
        source: p,
        target: dst.join(destDir, src.nameOf(p)),
        destDir: destDir,
        src: src,
        dst: dst,
        items: items,
        rate: 6000000 + _random.nextInt(6000000),
        policy: policy,
      );
      _jobs.add(job);
      created.add(job);
    }
    _afterChange();
    return _snapshot(created.first);
  }

  @override
  Future<void> pause(String jobId) async {
    final j = _find(jobId);
    if (j.state == TransferState.running || j.state == TransferState.queued) {
      j.statePausedFrom = j.state;
      j.state = TransferState.paused;
      _afterChange();
    }
  }

  @override
  Future<void> resume(String jobId) async {
    final j = _find(jobId);
    if (j.state == TransferState.paused) {
      j.state = TransferState.queued;
      _afterChange();
    }
  }

  @override
  Future<void> cancel(String jobId) async {
    final j = _find(jobId);
    if (j.state == TransferState.done || j.state == TransferState.failed) return;
    j.state = TransferState.failed;
    j.error = 'cancelled';
    j.conflict = null;
    _afterChange();
  }

  @override
  Future<void> resolveConflict(
    String jobId,
    ConflictPolicy policy, {
    bool applyToAll = false,
  }) async {
    final j = _find(jobId);
    if (j.state != TransferState.conflict || policy == ConflictPolicy.ask) return;
    j.itemPolicy = policy;
    if (applyToAll) j.policy = policy;
    j.conflict = null;
    j.state = TransferState.queued;
    _afterChange();
  }

  _Job _find(String id) {
    for (final j in _jobs) {
      if (j.id == id) return j;
    }
    throw KdError(KdErrorCode.notFound, id);
  }

  TransferJob _snapshot(_Job j) => TransferJob(
    id: j.id,
    direction: j.direction,
    source: j.source,
    target: j.target,
    totalBytes: j.total,
    doneBytes: j.doneBytes,
    state: j.state,
    error: j.error,
    conflict: j.conflict,
    bytesPerSecond: j.state == TransferState.running ? j.rate : 0,
  );

  void _emit() {
    if (!_closed) _controller.add(List.unmodifiable(_jobs.map(_snapshot)));
  }

  bool get _hasRunning => _jobs.any((j) => j.state == TransferState.running);

  /// Called after every state change from outside the tick loop.
  void _afterChange() {
    _promote();
    if (options.animate) {
      _timer ??= Timer.periodic(const Duration(milliseconds: 100), (_) => _onTimer());
    } else if (!options.holdTransfers) {
      // Run to completion (or to the next conflict) without timers.
      var guard = 0;
      while (guard++ < 100000) {
        _promote();
        if (!_hasRunning) break;
        _tick(const Duration(seconds: 1));
      }
    }
    _emit();
  }

  void _onTimer() {
    _promote();
    _tick(const Duration(milliseconds: 100));
    _promote();
    _emit();
    if (!_hasRunning) {
      _timer?.cancel();
      _timer = null;
    }
  }

  /// Starts the next queued job when nothing is running.
  void _promote() {
    final busy = _jobs.any(
      (j) => j.state == TransferState.running || j.state == TransferState.conflict,
    );
    if (busy) return;
    for (final j in _jobs) {
      if (j.state == TransferState.queued) {
        j.state = TransferState.running;
        return;
      }
    }
  }

  /// Advances running transfers as if [elapsed] had passed. Tests created with
  /// `holdTransfers` drive transfers with this.
  void debugAdvance([Duration elapsed = const Duration(seconds: 1)]) {
    _promote();
    _tick(elapsed);
    _emit();
  }

  void _tick(Duration dt) {
    for (final j in _jobs) {
      if (j.state != TransferState.running) continue;
      var budget = j.rate * dt.inMilliseconds ~/ 1000;
      while (j.state == TransferState.running) {
        if (j.index >= j.items.length) {
          j.state = TransferState.done;
          j.doneBytes = j.total;
          break;
        }
        final item = j.items[j.index];
        if (!item.started) {
          if (!_begin(j, item)) {
            if (j.state != TransferState.running) break;
            continue;
          }
        }
        final need = item.size - j.itemDone;
        final take = math.min(need, budget);
        j.itemDone += take;
        j.doneBytes += take;
        budget -= take;
        if (j.broken && j.total > 0 && j.doneBytes >= j.total * 0.3) {
          j.state = TransferState.failed;
          j.error = KdErrorCode.network;
          break;
        }
        if (j.itemDone >= item.size) {
          _commit(j, item);
          j.index++;
          j.itemDone = 0;
        } else {
          break;
        }
      }
    }
  }

  /// Prepares [item]; returns false when the loop must re-evaluate (item was
  /// skipped, or the job entered conflict).
  bool _begin(_Job j, _Item item) {
    final destParts = [...j.dst.parts(j.destDir), ...item.rel];
    final destPath = j.dst.format(destParts);
    if (item.isDir) {
      j.dst.ensureDirectory(destPath);
      item.started = true;
      j.index++;
      return false;
    }
    if (j.dst.exists(destPath) && item.renamedTo == null) {
      final policy = j.itemPolicy ?? j.policy;
      switch (policy) {
        case ConflictPolicy.ask:
          final existing = j.dst.stat(destPath)!;
          j.conflict = TransferConflict(
            fileName: item.rel.join(j.src.separator),
            existingSize: existing.size,
            existingModified: existing.modified,
            incomingSize: item.size,
            incomingModified: item.modified,
          );
          j.state = TransferState.conflict;
          return false;
        case ConflictPolicy.overwrite:
          j.dst.remove(destPath);
        case ConflictPolicy.skip:
          j.doneBytes += item.size;
          item.started = true;
          j.index++;
          j.itemPolicy = null;
          return false;
        case ConflictPolicy.rename:
          final dir = j.dst.format(destParts.sublist(0, destParts.length - 1));
          item.renamedTo = j.dst.uniqueName(dir, item.rel.last);
      }
      j.itemPolicy = null;
    }
    item.started = true;
    return true;
  }

  void _commit(_Job j, _Item item) {
    if (item.isDir) return;
    final rel = [...item.rel];
    if (item.renamedTo != null) rel[rel.length - 1] = item.renamedTo!;
    final path = j.dst.format([...j.dst.parts(j.destDir), ...rel]);
    j.dst.addFile(path, size: item.size, modified: options.now());
  }

  /// Stops timers and closes the job stream.
  void dispose() {
    _closed = true;
    _timer?.cancel();
    _timer = null;
    unawaited(_controller.close());
  }
}
