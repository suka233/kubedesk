import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import 'path_ops.dart';

enum FileSortColumn { name, size, modified }

/// State of one file pane: current folder, listing, selection and sorting.
///
/// Selection is kept as a set of entry names of the current folder.
class FilePaneController extends ChangeNotifier {
  FilePaneController({
    required this.listDir,
    required this.homeDir,
    required this.ops,
  });

  final Future<List<FileEntry>> Function(String path) listDir;
  final Future<String> Function() homeDir;
  final PathOps ops;

  String _path = '';
  List<FileEntry> _entries = const [];
  bool _loading = false;
  bool _loadedOnce = false;
  Object? _error;
  final Set<String> _selection = {};
  String? _anchor;
  String? _cursor;
  FileSortColumn _sortColumn = FileSortColumn.name;
  bool _ascending = true;
  int _generation = 0;
  bool _disposed = false;

  String get path => _path;

  /// Listing in display order (folders first, then by the sort column).
  List<FileEntry> get entries => _entries;
  bool get loading => _loading;

  /// True once the first listing (or error) arrived.
  bool get loadedOnce => _loadedOnce;

  /// The failure of the last listing, or null.
  Object? get error => _error;
  Set<String> get selection => Set.unmodifiable(_selection);
  String? get cursor => _cursor;
  FileSortColumn get sortColumn => _sortColumn;
  bool get ascending => _ascending;
  bool get canGoUp => _path.isNotEmpty && !ops.isRoot(_path);

  List<FileEntry> get selectedEntries => [
    for (final e in _entries)
      if (_selection.contains(e.name)) e,
  ];

  /// Full paths of the selected entries.
  List<String> get selectedPaths => [
    for (final e in selectedEntries) ops.join(_path, e.name),
  ];

  /// Opens the home folder.
  Future<void> start() async {
    try {
      await _load(await homeDir());
    } catch (e) {
      _fail('', e);
    }
  }

  /// Opens [target], keeping the old listing visible until the new one is in.
  Future<void> open(String target) => _load(ops.normalize(target));

  Future<void> openEntry(FileEntry entry) async {
    if (entry.isDir) await open(ops.join(_path, entry.name));
  }

  Future<void> up() async {
    if (_path.isEmpty) return;
    // Going up from a folder that failed to open is allowed: it is how the
    // user leaves a path that no longer exists.
    final next = ops.parent(_path);
    if (next == _path) return;
    await open(next);
  }

  Future<void> refresh() => _load(_path, keepSelection: true);

  Future<void> _load(String target, {bool keepSelection = false}) async {
    final gen = ++_generation;
    _loading = true;
    notifyListeners();
    try {
      final list = await listDir(target);
      if (_disposed || gen != _generation) return;
      final pathChanged = target != _path;
      _path = target;
      _entries = _sorted(list);
      _error = null;
      if (pathChanged || !keepSelection) {
        _selection.clear();
        _anchor = null;
        _cursor = null;
      } else {
        final names = {for (final e in _entries) e.name};
        _selection.retainAll(names);
        if (!names.contains(_anchor)) _anchor = null;
        if (!names.contains(_cursor)) _cursor = null;
      }
    } catch (e) {
      if (_disposed || gen != _generation) return;
      _fail(target, e);
      return;
    }
    _loading = false;
    _loadedOnce = true;
    notifyListeners();
  }

  void _fail(String target, Object e) {
    _path = target;
    _entries = const [];
    _error = e;
    _selection.clear();
    _anchor = null;
    _cursor = null;
    _loading = false;
    _loadedOnce = true;
    notifyListeners();
  }

  // Sorting ----------------------------------------------------------------

  void sortBy(FileSortColumn column) {
    if (_sortColumn == column) {
      _ascending = !_ascending;
    } else {
      _sortColumn = column;
      _ascending = true;
    }
    _entries = _sorted(_entries);
    notifyListeners();
  }

  List<FileEntry> _sorted(List<FileEntry> input) {
    final list = [...input];
    list.sort((a, b) {
      if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
      var c = switch (_sortColumn) {
        FileSortColumn.name => _byName(a, b),
        FileSortColumn.size => a.size.compareTo(b.size),
        FileSortColumn.modified => a.modified.compareTo(b.modified),
      };
      if (c == 0) c = _byName(a, b);
      return _ascending ? c : -c;
    });
    return list;
  }

  static int _byName(FileEntry a, FileEntry b) {
    final c = a.name.toLowerCase().compareTo(b.name.toLowerCase());
    return c != 0 ? c : a.name.compareTo(b.name);
  }

  // Selection --------------------------------------------------------------

  int _indexOf(String? name) => name == null ? -1 : _entries.indexWhere((e) => e.name == name);

  /// Plain click: only [name] stays selected.
  void selectOnly(String name) {
    _selection
      ..clear()
      ..add(name);
    _anchor = name;
    _cursor = name;
    notifyListeners();
  }

  /// Ctrl/Cmd-click: flips [name].
  void toggle(String name) {
    if (!_selection.remove(name)) _selection.add(name);
    _anchor = name;
    _cursor = name;
    notifyListeners();
  }

  /// Shift-click: selects from the anchor to [name].
  void selectRange(String name) {
    final a = _indexOf(_anchor);
    final b = _indexOf(name);
    if (a < 0 || b < 0) {
      selectOnly(name);
      return;
    }
    final lo = a < b ? a : b;
    final hi = a < b ? b : a;
    _selection
      ..clear()
      ..addAll(_entries.sublist(lo, hi + 1).map((e) => e.name));
    _cursor = name;
    notifyListeners();
  }

  void selectAll() {
    _selection
      ..clear()
      ..addAll(_entries.map((e) => e.name));
    _anchor ??= _entries.isEmpty ? null : _entries.first.name;
    notifyListeners();
  }

  void clearSelection() {
    if (_selection.isEmpty) return;
    _selection.clear();
    notifyListeners();
  }

  /// Moves the keyboard cursor by [delta] rows; with [extend] the selection
  /// grows from the anchor, otherwise it follows the cursor.
  void moveCursor(int delta, {bool extend = false}) {
    if (_entries.isEmpty) return;
    final from = _indexOf(_cursor);
    final to = (from < 0 ? (delta > 0 ? 0 : _entries.length - 1) : from + delta).clamp(
      0,
      _entries.length - 1,
    );
    final name = _entries[to].name;
    if (extend) {
      _anchor ??= _entries[from < 0 ? to : from].name;
      selectRange(name);
    } else {
      selectOnly(name);
    }
  }

  /// Jumps the cursor to the first or last row.
  void moveCursorTo({required bool last, bool extend = false}) {
    if (_entries.isEmpty) return;
    final name = (last ? _entries.last : _entries.first).name;
    if (extend) {
      _anchor ??= name;
      selectRange(name);
    } else {
      selectOnly(name);
    }
  }

  bool nameExists(String name) => _entries.any((e) => e.name == name);

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
