/// One clickable part of a path.
class PathSegment {
  const PathSegment(this.label, this.path);

  final String label;
  final String path;
}

/// Path arithmetic for one file system, parameterised by its separator
/// (`/` or `\`). Works on strings only; it never touches the disk.
class PathOps {
  const PathOps(this.separator);

  final String separator;

  bool get _windows => separator == r'\';

  static final RegExp _driveRoot = RegExp(r'^[A-Za-z]:$');

  /// Converts foreign separators, drops a trailing separator and makes sure a
  /// bare drive (`C:`) or an empty path becomes a root.
  String normalize(String path) {
    var p = path.trim();
    if (_windows) p = p.replaceAll('/', r'\');
    if (p.isEmpty) return _windows ? r'\' : '/';
    while (p.length > 1 && p.endsWith(separator) && !_isDriveRootWithSep(p)) {
      p = p.substring(0, p.length - 1);
    }
    if (_windows && _driveRoot.hasMatch(p)) return '$p\\';
    return p;
  }

  bool _isDriveRootWithSep(String p) => _windows && RegExp(r'^[A-Za-z]:\\$').hasMatch(p);

  bool isRoot(String path) {
    final p = normalize(path);
    return _windows ? (_isDriveRootWithSep(p) || p == r'\') : p == '/';
  }

  String parent(String path) {
    final p = normalize(path);
    if (isRoot(p)) return p;
    final i = p.lastIndexOf(separator);
    if (i < 0) return _windows ? r'\' : '/';
    if (i == 0) return separator;
    final head = p.substring(0, i);
    if (_windows && _driveRoot.hasMatch(head)) return '$head\\';
    return head;
  }

  String join(String dir, String name) {
    final d = normalize(dir);
    return d.endsWith(separator) ? '$d$name' : '$d$separator$name';
  }

  /// Last segment of [path]; the path itself for a root.
  String basename(String path) {
    final p = normalize(path);
    if (isRoot(p)) return p;
    return p.substring(p.lastIndexOf(separator) + 1);
  }

  /// Breadcrumb parts from the root to [path].
  List<PathSegment> segments(String path) {
    final p = normalize(path);
    final out = <PathSegment>[];
    if (_windows) {
      final parts = p.split(r'\').where((s) => s.isNotEmpty).toList();
      if (parts.isEmpty) return [const PathSegment(r'\', r'\')];
      var acc = '';
      for (var i = 0; i < parts.length; i++) {
        if (i == 0) {
          acc = _driveRoot.hasMatch(parts[0]) ? '${parts[0]}\\' : parts[0];
        } else {
          acc = join(acc, parts[i]);
        }
        out.add(PathSegment(parts[i], acc));
      }
      return out;
    }
    out.add(const PathSegment('/', '/'));
    var acc = '';
    for (final s in p.split('/').where((s) => s.isNotEmpty)) {
      acc = '$acc/$s';
      out.add(PathSegment(s, acc));
    }
    return out;
  }

  /// Basename for a path that may use either separator (job paths come from
  /// both file systems).
  static String basenameAny(String path) {
    var p = path;
    while (p.length > 1 && (p.endsWith('/') || p.endsWith(r'\'))) {
      p = p.substring(0, p.length - 1);
    }
    final i = p.lastIndexOf(RegExp(r'[/\\]'));
    return i < 0 ? p : p.substring(i + 1);
  }

  /// Directory part of a path that may use either separator.
  static String dirnameAny(String path) {
    var p = path;
    while (p.length > 1 && (p.endsWith('/') || p.endsWith(r'\'))) {
      p = p.substring(0, p.length - 1);
    }
    final i = p.lastIndexOf(RegExp(r'[/\\]'));
    if (i < 0) return '';
    if (i == 0) return p.substring(0, 1);
    return p.substring(0, i);
  }
}
