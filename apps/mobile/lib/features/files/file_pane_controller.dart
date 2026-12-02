import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import 'path_ops.dart';

/// State of one side of the file page: current folder, listing and selection.
///
/// Selection is kept as a set of entry names of the current folder; the side
/// is in selection mode while the set is not empty.
class FilePaneController extends ChangeNotifier {
  FilePaneController({required this.listDir, required this.homeDir, required this.ops});

  final Future<List<FileEntry>> Function(String path) listDir;
  final Future<String> Function() homeDir;
  final PathOps ops;

  String _home = '';
  String _path = '';
  List<FileEntry> _entries = const [];
  bool _loading = false;
  bool _loadedOnce = false;
  Object? _error;
  final Set<String> _selection = {};
  int _generation = 0;
  bool _disposed = false;

  /// The folder the side opened in.
  String get home => _home;
  String get path => _path;

  /// Listing in display order: folders first, then by name.
  List<FileEntry> get entries => _entries;
  bool get loading => _loading;

  /// True once the first listing (or error) arrived.
  bool get loadedOnce => _loadedOnce;

  /// The failure of the last listing, or null.
  Object? get error => _error;
  Set<String> get selection => Set.unmodifiable(_selection);
  bool get selecting => _selection.isNotEmpty;

  /// Whether "up" makes sense: not at the root and not at the start folder
  /// (leaving the start folder upwards is done with the path bar).
  bool get canStepUp => _path.isNotEmpty && _path != _home && !ops.isRoot(_path);

  /// Whether a parent folder exists at all.
  bool get hasParent => _path.isNotEmpty && !ops.isRoot(_path);

  List<FileEntry> get selectedEntries => [
    for (final e in _entries)
      if (_selection.contains(e.name)) e,
  ];

  /// Full paths of the selected entries.
  List<String> get selectedPaths => [for (final e in selectedEntries) ops.join(_path, e.name)];

  /// Opens the home folder.
  Future<void> start() async {
    try {
      _home = ops.normalize(await homeDir());
      await _load(_home);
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
      } else {
        _selection.retainAll({for (final e in _entries) e.name});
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
    _loading = false;
    _loadedOnce = true;
    notifyListeners();
  }

  static List<FileEntry> _sorted(List<FileEntry> input) {
    final list = [...input]
      ..sort((a, b) {
        if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
        final c = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        return c != 0 ? c : a.name.compareTo(b.name);
      });
    return list;
  }

  // Selection --------------------------------------------------------------

  void toggle(String name) {
    if (!_selection.remove(name)) _selection.add(name);
    notifyListeners();
  }

  void select(String name) {
    if (_selection.add(name)) notifyListeners();
  }

  void selectAll() {
    _selection
      ..clear()
      ..addAll(_entries.map((e) => e.name));
    notifyListeners();
  }

  void clearSelection() {
    if (_selection.isEmpty) return;
    _selection.clear();
    notifyListeners();
  }

  bool nameExists(String name) => _entries.any((e) => e.name == name);

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
