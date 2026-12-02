import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// Tells the open address-book views that a book changed elsewhere (for
/// example from the recent connections), so they reload their entries.
abstract final class AddressBookSync {
  static final ValueNotifier<int> revision = ValueNotifier(0);

  static void changed() => revision.value++;
}

/// The signed-in account's address books and the entries of the chosen one.
///
/// Read methods keep their problem in [error]; the write methods rethrow the
/// [KdError] so that the dialog that asked can explain it. Either way a
/// `not_signed_in` also calls [onNotSignedIn].
class AddressBookController extends ChangeNotifier {
  AddressBookController(this._account, {required this.onNotSignedIn}) {
    AddressBookSync.revision.addListener(_changedElsewhere);
  }

  final AccountService _account;
  final VoidCallback onNotSignedIn;

  List<AddressBook>? _books;
  String? _selectedId;
  List<AddressBookEntry>? _entries;
  bool _loadingBooks = false;
  bool _loadingEntries = false;
  KdError? _error;
  bool _stale = false;
  bool _disposed = false;

  /// Null before the first load.
  List<AddressBook>? get books => _books;
  AddressBook? get selected {
    for (final b in _books ?? const <AddressBook>[]) {
      if (b.id == _selectedId) return b;
    }
    return null;
  }

  /// Entries of [selected]; null while they are loading for the first time.
  List<AddressBookEntry>? get entries => _entries;
  bool get loading => _loadingBooks || _loadingEntries;
  bool get loadingBooks => _loadingBooks;

  /// Why a read failed that left nothing to show.
  KdError? get error => _error;

  /// The last read failed while older books and entries are on screen.
  bool get stale => _stale;

  void _changedElsewhere() {
    if (_books != null && !_disposed) unawaited(_loadEntries());
  }

  /// Loads the books, then the entries of the one that stays chosen (or of the
  /// first one). A [quiet] load shows no progress and, when it fails, keeps
  /// what is shown.
  Future<void> load({bool quiet = false}) async {
    if (_loadingBooks) return;
    _loadingBooks = !quiet;
    if (!quiet) {
      _error = null;
      _notify();
    }
    try {
      final books = await _guard(_account.addressBooks);
      if (_disposed) return;
      _books = books;
      _error = null;
      _stale = false;
      if (!books.any((b) => b.id == _selectedId)) {
        _selectedId = books.isEmpty ? null : books.first.id;
        _entries = null;
      }
    } on KdError catch (e) {
      if (_disposed) return;
      _failed(e, hasContent: _books != null);
      _loadingBooks = false;
      _notify();
      return;
    }
    _loadingBooks = false;
    _notify();
    await _loadEntries(quiet: quiet);
  }

  /// Reads again what the periodic refresh should keep current: the whole
  /// list when the first load never worked, else the entries (their online
  /// states). Shows no progress, and a failure keeps what is on screen.
  Future<void> refreshQuietly() => _books == null ? load(quiet: true) : _loadEntries(quiet: true);

  /// Chooses [id] and loads its entries.
  Future<void> select(String id) async {
    if (id == _selectedId) return;
    _selectedId = id;
    _entries = null;
    _error = null;
    _notify();
    await _loadEntries();
  }

  /// Reads the entries again. A [quiet] read (the periodic refresh that keeps
  /// the online states current) shows no progress and, when it fails, keeps
  /// the list that is there.
  Future<void> reloadEntries({bool quiet = false}) => _loadEntries(quiet: quiet);

  Future<void> _loadEntries({bool quiet = false}) async {
    final id = _selectedId;
    if (id == null) {
      _entries = null;
      _notify();
      return;
    }
    if (!quiet) {
      _loadingEntries = true;
      _error = null;
      _notify();
    }
    try {
      final list = await _guard(() => _account.entries(id));
      if (_disposed || id != _selectedId) return;
      _entries = list;
      _error = null;
      _stale = false;
    } on KdError catch (e) {
      if (_disposed || id != _selectedId) return;
      _failed(e, hasContent: _entries != null);
    } finally {
      if (!_disposed && id == _selectedId) {
        if (!quiet) _loadingEntries = false;
        _notify();
      }
    }
  }

  /// A read failed: with something on screen the content stays and is marked
  /// stale; with nothing the error is what the view shows.
  void _failed(KdError error, {required bool hasContent}) {
    if (hasContent) {
      _stale = true;
    } else {
      _error = error;
    }
  }

  /// Creates a book and chooses it.
  Future<void> create(String name) async {
    final book = await _guard(() => _account.createAddressBook(name));
    if (_disposed) return;
    _books = [...?_books, book];
    _selectedId = book.id;
    _entries = const [];
    _error = null;
    _notify();
  }

  /// Deletes the chosen book; the first remaining one is chosen afterwards.
  Future<void> deleteSelected() async {
    final id = _selectedId;
    if (id == null) return;
    await _guard(() => _account.deleteAddressBook(id));
    if (_disposed) return;
    _books = [
      for (final b in _books ?? const <AddressBook>[])
        if (b.id != id) b,
    ];
    _selectedId = _books!.isEmpty ? null : _books!.first.id;
    _entries = null;
    _notify();
    await _loadEntries();
  }

  Future<void> addEntry({
    required String deviceId,
    String? alias,
    List<String> tags = const [],
    String? note,
  }) async {
    final id = _requireSelected();
    final entry = await _guard(
      () => _account.addEntry(id, deviceId: deviceId, alias: alias, tags: tags, note: note),
    );
    if (_disposed || id != _selectedId) return;
    _entries = [...?_entries, entry];
    _notify();
  }

  /// Saves what the user typed; an empty alias, note or list clears the field.
  Future<void> updateEntry(
    String entryId, {
    required String alias,
    required List<String> tags,
    required String note,
  }) async {
    final id = _requireSelected();
    final entry = await _guard(
      () => _account.updateEntry(id, entryId, alias: alias, tags: tags, note: note),
    );
    if (_disposed || id != _selectedId) return;
    _entries = [
      for (final e in _entries ?? const <AddressBookEntry>[]) e.id == entryId ? entry : e,
    ];
    _notify();
  }

  Future<void> removeEntry(String entryId) async {
    final id = _requireSelected();
    await _guard(() => _account.removeEntry(id, entryId));
    if (_disposed || id != _selectedId) return;
    _entries = [
      for (final e in _entries ?? const <AddressBookEntry>[])
        if (e.id != entryId) e,
    ];
    _notify();
  }

  String _requireSelected() {
    final id = _selectedId;
    if (id == null) throw const KdError(KdErrorCode.notFound, 'No address book is chosen');
    return id;
  }

  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on Object catch (e) {
      final error = e is KdError ? e : KdError('unknown', '$e');
      if (error.code == KdErrorCode.notSignedIn && !_disposed) onNotSignedIn();
      throw error;
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    AddressBookSync.revision.removeListener(_changedElsewhere);
    super.dispose();
  }
}
