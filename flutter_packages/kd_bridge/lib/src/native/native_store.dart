import 'dart:convert';
import 'dart:io';

import '../../kd_bridge.dart';
import '../recent_targets.dart';

/// Desktop preferences are separate from the SDK's identity and verifier files.
class NativeStore {
  NativeStore(this.directory);
  final Directory directory;
  AppSettings settings = const AppSettings(otpLength: 12);
  final Map<String, String> pins = {};
  final Map<String, String> aliases = {};
  final List<RecentConnection> recent = [];
  bool hasFixedPassword = false;
  bool agentEnabled = false;
  bool lanDiscovery = false;
  bool autoCheckForUpdates = true;
  bool autoInstallWhenIdle = true;
  DateTime? lastCheckedAt;
  String? lastRunVersion;
  bool upgradeNotesPending = false;
  bool hadInstallationData = false;
  final Map<String, String> updateReleaseNotes = {};
  final Set<String> dismissedReleaseNotes = {};
  Future<void> _writes = Future.value();

  Future<void> load() async {
    await directory.create(recursive: true);
    final file = File('${directory.path}/desktop.json');
    if (!await file.exists()) {
      // The core creates its identity later in startup.
      final core = '${directory.path}/core';
      hadInstallationData =
          await File('$core/identity.key').exists() ||
          await File('$core/settings.toml').exists() ||
          await File('$core/embedding/identity.key').exists() ||
          await File('$core/embedding/settings.toml').exists();
      return;
    }
    hadInstallationData = true;
    final value = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    final storedSettings = (value['settings'] as Map<String, dynamic>?) ?? {};
    settings = decodeSettings(storedSettings);
    pins.addAll(
      Map<String, String>.from((value['pins'] as Map<String, dynamic>?) ?? {}),
    );
    aliases.addAll(
      Map<String, String>.from((value['localAliases'] as Map<String, dynamic>?) ?? {}),
    );
    hasFixedPassword = value['hasFixedPassword'] as bool? ?? false;
    agentEnabled = value['agentEnabled'] as bool? ?? false;
    lanDiscovery = value['lanDiscovery'] as bool? ?? false;
    autoCheckForUpdates = value['autoCheckForUpdates'] as bool? ?? true;
    autoInstallWhenIdle = value['autoInstallWhenIdle'] as bool? ?? true;
    if (value['lastCheckedAt'] case final String at) {
      lastCheckedAt = DateTime.tryParse(at)?.toUtc();
    }
    lastRunVersion = value['lastRunVersion'] as String?;
    upgradeNotesPending = value['upgradeNotesPending'] as bool? ?? false;
    updateReleaseNotes.addAll(
      ((value['updateReleaseNotes'] as Map<String, dynamic>?) ?? {}).cast<String, String>(),
    );
    dismissedReleaseNotes.addAll(
      ((value['dismissedReleaseNotes'] as List<dynamic>?) ?? []).cast<String>(),
    );
    for (final item in (value['recent'] as List<dynamic>?) ?? <dynamic>[]) {
      final entry = item as Map<String, dynamic>;
      final id = entry['id'] as String;
      recent.add(
        RecentConnection(
          peerId: id,
          name: entry['name'] as String,
          platform: _enum(DevicePlatform.values, entry['platform'], DevicePlatform.unknown),
          lastConnectedAt: DateTime.parse(entry['at'] as String),
          alias: aliases[recentKey(id)] ?? '',
          pinned: entry['pinned'] as bool? ?? false,
        ),
      );
    }
    recent.sort(compareRecents);
    if (storedSettings.containsKey('requireConfirm')) await save();
  }

  Future<void> save() {
    final data = jsonEncode({
      'settings': encodeSettings(settings),
      'pins': pins,
      'localAliases': aliases,
      'hasFixedPassword': hasFixedPassword,
      'agentEnabled': agentEnabled,
      'lanDiscovery': lanDiscovery,
      'autoCheckForUpdates': autoCheckForUpdates,
      'autoInstallWhenIdle': autoInstallWhenIdle,
      if (lastCheckedAt case final at?) 'lastCheckedAt': at.toIso8601String(),
      'lastRunVersion': ?lastRunVersion,
      if (upgradeNotesPending) 'upgradeNotesPending': true,
      if (updateReleaseNotes.isNotEmpty) 'updateReleaseNotes': updateReleaseNotes,
      if (dismissedReleaseNotes.isNotEmpty) 'dismissedReleaseNotes': dismissedReleaseNotes.toList(),
      'recent': recent
          .map(
            (entry) => {
              'id': entry.peerId,
              'name': entry.name,
              if (entry.platform != DevicePlatform.unknown) 'platform': entry.platform.name,
              'at': entry.lastConnectedAt.toIso8601String(),
              'pinned': entry.pinned,
            },
          )
          .toList(),
    });
    final next = _writes.catchError((Object _) {}).then((_) async {
      final temporary = File('${directory.path}/.desktop.json.tmp');
      await temporary.writeAsString(data, flush: true);
      await temporary.rename('${directory.path}/desktop.json');
    });
    _writes = next;
    return next;
  }
}

Map<String, Object?> encodeSettings(AppSettings settings) => {
  'serverAddress': settings.serverAddress,
  'proxy': {
    'kind': settings.proxy.kind.name,
    'host': settings.proxy.host,
    'port': settings.proxy.port,
    'username': settings.proxy.username,
    'password': settings.proxy.password,
  },
  'theme': settings.theme.name,
  'language': settings.language.name,
  'tabBarPosition': settings.tabBarPosition.name,
  'quality': settings.defaultQuality.kind.name,
  'fps': settings.defaultQuality.fps,
  'kbps': settings.defaultQuality.kbps,
  'keyboardMode': settings.keyboardMode.name,
  'macShortcutMapping': settings.macShortcutMapping,
  'defaultScale': settings.defaultScale.name,
  'showRemoteCursor': settings.showRemoteCursor,
  'swapMouseButtons': settings.swapMouseButtons,
  'openDisplayTabs': settings.openDisplayTabs,
  'approvalMode': settings.approvalMode.name,
  'permissions': settings.defaultPermissions.map((permission) => permission.name).toList(),
  'otpLength': settings.otpLength,
  'launchAtLogin': settings.launchAtLogin,
  'toolbarPinned': settings.toolbarPinned,
  'toolbarPosition': settings.toolbarPosition,
  'privacyNoticeDismissed': settings.privacyNoticeDismissed,
  'remoteDesktopExplained': settings.remoteDesktopExplained,
};

T _enum<T extends Enum>(List<T> values, Object? name, T fallback) =>
    values.where((value) => value.name == name).firstOrNull ?? fallback;

ProxySettings _decodeProxy(Map<String, dynamic>? json) => json == null
    ? const ProxySettings()
    : ProxySettings(
        kind: ProxyKind.values.byName(json['kind'] as String),
        host: json['host'] as String? ?? '',
        port: json['port'] as int? ?? 0,
        username: json['username'] as String? ?? '',
        password: json['password'] as String? ?? '',
      );

AppSettings decodeSettings(Map<String, dynamic> json) => AppSettings(
  serverAddress: json['serverAddress'] as String? ?? '',
  proxy: _decodeProxy(json['proxy'] as Map<String, dynamic>?),
  theme: _enum(ThemeSetting.values, json['theme'], ThemeSetting.system),
  language: _enum(
    LanguageSetting.values,
    json['language'],
    LanguageSetting.system,
  ),
  tabBarPosition: _enum(
    TabBarPosition.values,
    json['tabBarPosition'],
    TabBarPosition.top,
  ),
  defaultQuality: switch (json['quality']) {
    'speed' => QualityPreset.speed,
    'balanced' => QualityPreset.balanced,
    'quality' => QualityPreset.quality,
    'custom' => QualityPreset.custom(
      fps: json['fps'] as int,
      kbps: json['kbps'] as int,
    ),
    _ => QualityPreset.auto,
  },
  keyboardMode: _enum(
    KeyboardMode.values,
    json['keyboardMode'],
    KeyboardMode.mapped,
  ),
  macShortcutMapping: json['macShortcutMapping'] as bool? ?? true,
  defaultScale: _enum(DisplayScale.values, json['defaultScale'], DisplayScale.fit),
  showRemoteCursor: json['showRemoteCursor'] as bool? ?? true,
  swapMouseButtons: json['swapMouseButtons'] as bool? ?? false,
  openDisplayTabs: json['openDisplayTabs'] as bool? ?? true,
  approvalMode: _enum(
    ApprovalMode.values,
    json['approvalMode'],
    json['requireConfirm'] == false
        ? ApprovalMode.passwordDirect
        : ApprovalMode.fixedPasswordDirect,
  ),
  defaultPermissions: json['permissions'] == null
      ? const {Permission.view, Permission.input}
      : Permission.values
            .where(
              (permission) => (json['permissions'] as List<dynamic>).contains(
                permission.name,
              ),
            )
            .toSet(),
  otpLength: json['otpLength'] as int? ?? 12,
  launchAtLogin: json['launchAtLogin'] as bool? ?? false,
  toolbarPinned: json['toolbarPinned'] as bool? ?? false,
  toolbarPosition: ((json['toolbarPosition'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
  privacyNoticeDismissed: json['privacyNoticeDismissed'] as bool? ?? false,
  remoteDesktopExplained: json['remoteDesktopExplained'] as bool? ?? false,
);
