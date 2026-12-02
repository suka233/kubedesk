import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// The signed-in account's address books and the entries of the chosen one.
///
/// Reads keep their problem in [error] and leave what was read before in place, so a page can
/// keep showing the last list; writes rethrow the [KdError] so the sheet that asked can explain
/// it. Either way `not_signed_in` also calls [onNotSignedIn].
class AddressBookController extends ChangeNotifier {
  AddressBookController(this._account, {required this.onNotSignedIn});

  final AccountService _account;
  final VoidCallback onNotSignedIn;

  List<AddressBook>? _books;
  String? _selectedId;
  List<AddressBookEntry>? _entries;
  bool _loading = false;
  KdError? _error;
  bool _disposed = false;
  int _generation = 0;

  /// Null before the first load.
  List<AddressBook>? get books => _books;

  AddressBook? get selected {
    for (final b in _books ?? const <AddressBook>[]) {
      if (b.id == _selectedId) return b;
    }
    return null;
  }

  /// Entries of [selected]; null while they load for the first time.
  List<AddressBookEntry>? get entries => _entries;
  bool get loading => _loading;

  /// The latest read failed.
  KdError? get error => _error;

  /// Whether the latest read failed while there is a list to show: the page keeps it and says so.
  bool get stale => _error != null && _books != null && _entries != null;

  /// Loads the books, then the entries of the one that stays chosen (or of the
  /// first one). A [quiet] load shows no progress. A load that fails keeps what is there.
  Future<void> load({bool quiet = false}) async {
    final generation = ++_generation;
    if (!quiet) {
      _loading = true;
      // With a list on screen the notice above it stays until the answer is in.
      if (!stale) _error = null;
      _notify();
    }
    try {
      final books = await _guard(_account.addressBooks);
      if (_disposed || generation != _generation) return;
      final chosen = books.any((b) => b.id == _selectedId)
          ? _selectedId
          : (books.isEmpty ? null : books.first.id);
      final entries = chosen == null ? null : await _guard(() => _account.entries(chosen));
      if (_disposed || generation != _generation) return;
      _books = books;
      _selectedId = chosen;
      _entries = entries ?? const [];
      _error = null;
    } on KdError catch (e) {
      if (_disposed || generation != _generation) return;
      _error = e;
    } finally {
      if (!_disposed && generation == _generation) {
        _loading = false;
        _notify();
      }
    }
  }

  /// Reads again without showing progress, to keep the online states current. When the first
  /// load never worked there is no book chosen yet, so everything is loaded instead: a failure
  /// does not end the refreshing. A read that fails keeps what is shown and marks it as out of
  /// date.
  Future<void> refreshQuietly() async {
    if (_disposed) return;
    final id = _selectedId;
    if (_books == null || id == null) {
      await load(quiet: true);
      return;
    }
    if (_loading) return;
    final generation = ++_generation;
    try {
      final list = await _guard(() => _account.entries(id));
      if (_disposed || generation != _generation || id != _selectedId) return;
      _entries = list;
      _error = null;
    } on KdError catch (e) {
      if (_disposed || generation != _generation || id != _selectedId) return;
      _error = e;
    }
    _notify();
  }

  /// Chooses [id] and loads its entries.
  Future<void> select(String id) async {
    if (id == _selectedId) return;
    _selectedId = id;
    _entries = null;
    _error = null;
    _notify();
    await _reloadEntries();
  }

  Future<void> _reloadEntries() async {
    final id = _selectedId;
    if (id == null) return;
    try {
      final list = await _guard(() => _account.entries(id));
      if (_disposed || id != _selectedId) return;
      _entries = list;
    } on KdError catch (e) {
      if (_disposed || id != _selectedId) return;
      _error = e;
    }
    _notify();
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
    _entries = _selectedId == null ? const [] : null;
    _notify();
    await _reloadEntries();
  }

  Future<void> addEntry({required String deviceId, String? alias}) async {
    final id = _requireSelected();
    final entry = await _guard(() => _account.addEntry(id, deviceId: deviceId, alias: alias));
    if (_disposed || id != _selectedId) return;
    _entries = [...?_entries, entry];
    _notify();
  }

  /// Saves the alias; an empty one clears it.
  Future<void> setAlias(String entryId, String alias) async {
    final id = _requireSelected();
    final entry = await _guard(() => _account.updateEntry(id, entryId, alias: alias));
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
    super.dispose();
  }
}
