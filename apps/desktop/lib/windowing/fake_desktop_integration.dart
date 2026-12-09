import 'dart:async';

import 'desktop_integration.dart';

/// Stores shell state in memory and allows tests to simulate native actions.
class FakeDesktopIntegration implements DesktopIntegration {
  FakeDesktopIntegration({String? initialLink}) {
    if (initialLink != null) openLink(initialLink);
  }

  List<TrayItem> trayMenu = const [];
  bool keepInTray = false;
  final windowGroups = <int, AppGroup>{};
  final badges = <int, String>{};
  final notifications = <DesktopNotification>[];
  final shortcuts = <(Uri, String), AppShortcut>{};

  final _tray = _FakeEvents<String>();
  final _clicks = _FakeEvents<String>();
  final _links = _FakeEvents<Uri>();

  @override
  Stream<String> get trayActions => _tray.stream;

  @override
  Stream<String> get notificationClicks => _clicks.stream;

  @override
  Stream<Uri> get openLinks => _links.stream;

  @override
  Future<void> setTrayMenu(List<TrayItem> items) async => trayMenu = List.unmodifiable(items);

  @override
  Future<void> setKeepInTray(bool value) async => keepInTray = value;

  @override
  Future<void> setWindowGroup(int viewId, AppGroup group) async {
    _validLink(group.relaunchLink);
    windowGroups[viewId] = group;
  }

  @override
  Future<void> setBadge(int viewId, String? label) async {
    if (label == null || label.isEmpty) {
      badges.remove(viewId);
    } else {
      badges[viewId] = label;
    }
  }

  @override
  Future<void> showNotification(DesktopNotification notification) async =>
      notifications.add(notification);

  @override
  Future<void> createShortcut(AppShortcut shortcut) async {
    final link = _validLink(shortcut.link);
    shortcuts[(link, shortcut.name)] = shortcut;
  }

  @override
  Future<void> removeShortcut(AppShortcut shortcut) async =>
      shortcuts.remove((_validLink(shortcut.link), shortcut.name));

  Uri _validLink(Uri link) =>
      parseAppLink(link.toString()) ?? (throw ArgumentError.value(link, 'link'));

  /// Simulates selection of an enabled action in the current tray menu.
  void tapTrayItem(String id) {
    if (trayMenu.any((item) => !item.separator && item.enabled && item.id == id)) _tray.add(id);
  }

  /// Simulates a click, including an activation of a previously posted notification.
  void clickNotification(String id) => _clicks.add(id);

  /// Simulates a system URL event or a command line link.
  void openLink(String link) {
    final parsed = parseAppLink(link);
    if (parsed != null) _links.add(parsed);
  }

  /// Releases the simulated event streams.
  Future<void> dispose() async {
    await Future.wait([_tray.dispose(), _clicks.dispose(), _links.dispose()]);
  }
}

class _FakeEvents<T> {
  final _pending = <T>[];
  late final StreamController<T> _controller = StreamController<T>.broadcast(
    onListen: () {
      _pending.forEach(_controller.add);
      _pending.clear();
    },
  );

  Stream<T> get stream => _controller.stream;

  void add(T event) {
    if (_controller.hasListener) {
      _controller.add(event);
    } else {
      _pending.add(event);
    }
  }

  Future<void> dispose() => _controller.close();
}
