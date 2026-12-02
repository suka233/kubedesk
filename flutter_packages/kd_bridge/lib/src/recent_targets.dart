import '../kd_bridge.dart';

String recentKey(String id) => id.trim().toLowerCase();

int compareRecents(RecentConnection a, RecentConnection b) {
  if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
  return b.lastConnectedAt.compareTo(a.lastConnectedAt);
}

/// Recent matches stay usable while the account is signed out or unreachable.
Future<List<ConnectCandidate>> resolveTargets(
  String text,
  Map<String, String> aliases,
  List<RecentConnection> recent,
  AccountService account,
) async {
  final query = recentKey(text);
  if (query.isEmpty) return [];
  final targets = <String, _Target>{};
  _Target target(String id) => targets.putIfAbsent(recentKey(id), () => _Target(id));
  for (final entry in aliases.entries) {
    target(entry.key).localAlias = entry.value;
  }
  for (final entry in recent) {
    target(entry.peerId).recent = entry;
  }
  if (account.currentUser != null) {
    final devices = _available(account.devices);
    final books = await _available(account.addressBooks);
    final entries = await Future.wait(
      books.map((book) => _available(() => account.entries(book.id))),
    );
    for (final entry in entries.expand((book) => book)) {
      final item = target(entry.deviceId);
      if (entry.alias case final String alias when alias.trim().isNotEmpty) {
        item.addressAliases.add(alias);
      }
      if (entry.deviceName case final String name when name.trim().isNotEmpty) {
        item.addressNames.add(name);
      }
      item.addressPlatform ??= entry.platform;
      item.addressOnline ??= entry.online;
    }
    for (final device in await devices) {
      target(device.id).accountDevice = device;
    }
  }
  final ranked = targets.values.map((item) => item.match(query)).nonNulls.toList()
    ..sort((a, b) {
      final byRank = a.rank.compareTo(b.rank);
      return byRank == 0
          ? recentKey(a.candidate.deviceId).compareTo(recentKey(b.candidate.deviceId))
          : byRank;
    });
  return [for (final match in ranked) match.candidate];
}

Future<List<T>> _available<T>(Future<List<T>> Function() load) async {
  try {
    return await load();
  } on KdError {
    return [];
  }
}

class _Target {
  _Target(this.id);

  final String id;
  String? localAlias;
  final addressAliases = <String>{};
  final addressNames = <String>{};
  DevicePlatform? addressPlatform;
  bool? addressOnline;
  AccountDevice? accountDevice;
  RecentConnection? recent;

  ({int rank, ConnectCandidate candidate})? match(String query) {
    final fields = <(String, List<(ConnectMatchField, String?)>)>[
      ('id', [(ConnectMatchField.deviceId, id)]),
      ('alias', [(ConnectMatchField.alias, localAlias)]),
      (
        'addressBook',
        [
          for (final alias in addressAliases) (ConnectMatchField.alias, alias),
          for (final name in addressNames)
            if (recentKey(name) != recentKey(accountDevice?.name ?? ''))
              (ConnectMatchField.deviceName, name),
        ],
      ),
      (
        'myDevice',
        [
          (ConnectMatchField.deviceName, accountDevice?.name),
          (ConnectMatchField.alias, accountDevice?.alias),
        ],
      ),
      ('recent', [(ConnectMatchField.deviceName, recent?.name)]),
    ];
    for (final exact in [true, false]) {
      for (var i = 0; i < fields.length; i++) {
        final (source, names) = fields[i];
        final matched = names.where((entry) {
          final (_, name) = entry;
          if (name == null) return false;
          final key = recentKey(name);
          return exact ? key == query : key.startsWith(query);
        }).firstOrNull;
        if (matched == null) continue;
        final (field, value) = matched;
        final label = [
          localAlias,
          if (source == 'addressBook' && field == ConnectMatchField.alias) value,
          ...addressAliases,
          accountDevice?.alias,
          accountDevice?.name,
          ...addressNames,
          recent?.name,
          id,
        ].whereType<String>().firstWhere((name) => name.trim().isNotEmpty);
        return (
          rank: exact ? i : i + fields.length,
          candidate: ConnectCandidate(
            deviceId: id,
            label: label,
            source: source,
            online: accountDevice?.online ?? addressOnline ?? recent?.online,
            matchKind: exact ? ConnectMatchKind.exact : ConnectMatchKind.prefix,
            matchField: field,
            platform:
                DevicePlatform.fromName(accountDevice?.platform) ??
                addressPlatform ??
                DevicePlatform.fromName(recent?.platform.name),
          ),
        );
      }
    }
    return null;
  }
}
