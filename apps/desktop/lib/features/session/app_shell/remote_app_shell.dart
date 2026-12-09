import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../../brand.dart';
import '../../../l10n/l10n.dart';
import '../../../shell/app_desktop_memory.dart';
import '../../../shell/current_l10n.dart';
import '../../../shell/settings_controller.dart';
import '../../../util/labels.dart' show nameOrId;
import '../../../windowing/desktop_integration.dart';
import '../../../windowing/workspace.dart';
import '../session_app_view.dart';
import 'app_target.dart';

/// What the tray menu entries answer with.
const String kTrayOpen = 'open';
const String kTrayQuit = 'quit';
const String kTrayAppPrefix = 'app:';

/// One remote app that is up on this computer, as the shell of the desktop knows it.
class RemoteAppEntry {
  RemoteAppEntry._({
    required this.appView,
    required this.peerId,
    required this.appKey,
    required this.appName,
    required this.deviceName,
    required this.icon,
  });

  final SessionAppView appView;
  final String peerId;
  final String appKey;
  final String appName;
  final String deviceName;

  /// The app's picture, from its list entry or, failing that, from its windows.
  Uint8List? icon;

  /// What the app shows on its icon on the other computer; null where nothing.
  String? badge;

  /// The native views of its top-level windows.
  final Set<int> viewIds = {};
  int _lastSequence = 0;
  final List<StreamSubscription<Object?>> _subscriptions = [];
  VoidCallback? _watch;

  /// The link that opens the app again; null where the names cannot make one.
  Uri? get link => tryBuildAppLink(peerId, appKey);

  /// The name that tells the app and the computer apart from the same app on another.
  String label(AppLocalizations l) => l.appShortcutName(appName, deviceName);

  /// A window of the app is open: a native one for each window of its own, or the one
  /// window the app is shown in where it cannot have more.
  bool get hasWindows => viewIds.isNotEmpty || (!appView.seamless && appView.windowOpen);
}

/// A remote app in use, as the tray menu lists it.
@immutable
class TrayApp {
  const TrayApp({required this.label, required this.link, this.badge});

  /// The app and the computer it runs on.
  final String label;
  final Uri link;

  /// What the app shows as unread; null where nothing.
  final String? badge;
}

/// The menu of the tray for the remote apps in [apps]: the way into KubeDesk, each app in
/// use (with what it shows as unread), and the way out.
List<TrayItem> trayMenuFor(AppLocalizations l, Iterable<TrayApp> apps) => [
  TrayItem(label: l.trayOpenApp(Brand.productName), id: kTrayOpen),
  if (apps.isNotEmpty) ...[
    const TrayItem.separator(),
    TrayItem(label: l.trayRemoteApps, id: 'remote-apps', enabled: false),
    for (final app in apps)
      TrayItem(
        label: app.badge == null ? app.label : l.trayAppUnread(app.label, app.badge!),
        id: '$kTrayAppPrefix${app.link}',
      ),
  ],
  const TrayItem.separator(),
  TrayItem(label: l.trayQuit, id: kTrayQuit),
];

/// Everything about the remote apps that reaches out of their windows onto this
/// computer's desktop: the group each window is in on the task bar, the
/// notifications and the numbers on the icons, the tray, and the shortcuts.
///
/// It is told when an app comes up and goes ([attach] and [detach]) and when one of
/// its windows opens and closes ([windowOpened] and [windowClosed]); the rest it
/// finds out itself, from the other computer's news and the user's choices.
class RemoteAppShell extends ChangeNotifier {
  RemoteAppShell({
    required this.integration,
    required this.memory,
    required this.workspace,
    AppLocalizations Function()? l10n,
    bool? isMac,
  }) : _l10n = l10n ?? currentL10n,
       isMac = isMac ?? workspace.capabilities.isMac;

  /// The one of the process, where there is a native desktop to reach out onto.
  static RemoteAppShell? instance;

  final DesktopIntegration integration;
  final AppDesktopMemory memory;
  final Workspace workspace;
  final AppLocalizations Function() _l10n;

  /// Shortcuts go to Applications, not to the Start menu and the desktop.
  final bool isMac;

  /// Called with the link of an app the person asked for from the tray or a
  /// notification, which may or may not be open now.
  void Function(Uri link)? onOpenLink;

  final Map<SessionAppView, RemoteAppEntry> _entries = {};
  final List<StreamSubscription<Object?>> _subscriptions = [];
  bool _started = false;
  bool _disposed = false;
  bool _trayCreated = false;
  bool? _keepSent;

  /// The apps that are up.
  Iterable<RemoteAppEntry> get entries => _entries.values;

  RemoteAppEntry? entryFor(String peerId, String appKey) {
    for (final entry in _entries.values) {
      if (samePeer(entry.peerId, peerId) && entry.appKey.toLowerCase() == appKey.toLowerCase()) {
        return entry;
      }
    }
    return null;
  }

  // Start and end ---------------------------------------------------------------

  /// Listens to the tray, the notifications and the person's choices.
  void start() {
    if (_started || _disposed) return;
    _started = true;
    // An event the native layer could not give is no reason to stop listening.
    _subscriptions
      ..add(integration.trayActions.listen(_onTrayAction, onError: _ignore))
      ..add(integration.notificationClicks.listen(_onNotificationClick, onError: _ignore));
    memory.addListener(_onMemoryChanged);
    SettingsController.instance.addListener(_syncTray);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    if (_started) {
      memory.removeListener(_onMemoryChanged);
      SettingsController.instance.removeListener(_syncTray);
    }
    for (final entry in _entries.values.toList()) {
      _release(entry);
    }
    _entries.clear();
    if (identical(instance, this)) instance = null;
    super.dispose();
  }

  static void _ignore(Object error) {
    if (kDebugMode) debugPrint('desktop integration event failed: $error');
  }

  void _onMemoryChanged() {
    _syncKeepInTray();
    notifyListeners();
  }

  // Apps -----------------------------------------------------------------------

  /// The app of [appView] is up: its notifications, its number and its windows are
  /// followed from now on, and it is in the tray.
  void attach(SessionAppView appView) {
    if (_disposed || _entries.containsKey(appView)) return;
    final launch = appView.launch;
    final session = appView.session;
    final appKey = launch?.memoryKey ?? appView.appName ?? '';
    final appName = launch?.name ?? appView.appName ?? appKey;
    if (appKey.isEmpty) return;
    final entry = RemoteAppEntry._(
      appView: appView,
      peerId: session.peerId,
      appKey: appKey,
      appName: appName,
      deviceName: nameOrId(session.peerName, session.peerId),
      icon: launch?.icon,
    );
    _entries[appView] = entry;
    memory.noteUsed(
      entry.peerId,
      entry.appKey,
      appName: entry.appName,
      deviceName: entry.deviceName,
      iconPng: entry.icon,
    );
    final activity = session.appViewActivityAccess;
    if (activity != null) {
      final id = appView.appViewId ?? 0;
      entry.badge = activity.appViewBadges[id];
      entry._subscriptions
        ..add(
          activity.appViewNotifications
              .where((notice) => notice.appViewId == id)
              .listen((notice) => _onNotification(entry, notice)),
        )
        ..add(
          activity.appViewBadgesChanges
              .map((badges) => badges[id])
              .distinct()
              .listen((badge) => _onBadge(entry, badge)),
        );
    }
    // The app is over when its screen is gone.
    entry._watch = () {
      if (!appView.active) detach(appView);
    };
    appView.addListener(entry._watch!);
    _syncTray();
    _syncKeepInTray();
    notifyListeners();
  }

  /// The app of [appView] is gone.
  void detach(SessionAppView appView) {
    final entry = _entries.remove(appView);
    if (entry == null) return;
    for (final viewId in entry.viewIds) {
      unawaited(_safe(integration.setBadge(viewId, null)));
    }
    _release(entry);
    _syncTray();
    _syncKeepInTray();
    notifyListeners();
  }

  void _release(RemoteAppEntry entry) {
    for (final subscription in entry._subscriptions) {
      unawaited(subscription.cancel());
    }
    entry._subscriptions.clear();
    if (entry._watch != null) entry.appView.removeListener(entry._watch!);
    entry._watch = null;
  }

  // Windows --------------------------------------------------------------------

  /// A top-level window of the app of [appView] was opened as the native view
  /// [viewId]: it joins the app's group on the task bar, and wears its number.
  ///
  /// [icon] is the picture the other computer sent with its windows, for an app whose
  /// entry in the list had none.
  Future<void> windowOpened(SessionAppView appView, int viewId, {Uint8List? icon}) async {
    attach(appView);
    final entry = _entries[appView];
    if (entry == null) return;
    entry.viewIds.add(viewId);
    if (entry.icon == null && icon != null && icon.isNotEmpty) {
      entry.icon = icon;
      memory.noteUsed(
        entry.peerId,
        entry.appKey,
        appName: entry.appName,
        deviceName: entry.deviceName,
        iconPng: icon,
      );
    }
    _syncKeepInTray();
    final link = entry.link;
    if (link != null) {
      await _safe(
        integration.setWindowGroup(
          viewId,
          AppGroup(
            id: link.toString(),
            name: entry.label(_l10n()),
            iconPng: entry.icon,
            relaunchLink: link,
          ),
        ),
      );
    }
    final badge = entry.badge;
    if (badge != null && entry.viewIds.contains(viewId)) {
      await _safe(integration.setBadge(viewId, badge));
    }
  }

  /// The native view [viewId] of the app of [appView] is gone.
  void windowClosed(SessionAppView appView, int viewId) {
    final entry = _entries[appView];
    if (entry == null || !entry.viewIds.remove(viewId)) return;
    if (entry.badge != null) unawaited(_safe(integration.setBadge(viewId, null)));
    _syncKeepInTray();
  }

  /// The views that carry the app's number: its windows, or the window it is in.
  Iterable<int> _viewsOf(RemoteAppEntry entry) {
    if (entry.viewIds.isNotEmpty) return entry.viewIds.toList();
    if (entry.appView.seamless) return const [];
    final window = workspace.windowOfTab(
      Workspace.appViewTabId(entry.appView.session, catalogId: entry.appView.catalogId),
    );
    return window == null ? const [] : [window.viewId];
  }

  // Notifications and numbers ---------------------------------------------------

  void _onNotification(RemoteAppEntry entry, AppViewNotification notification) {
    if (_disposed || !memory.notificationsOn(entry.peerId, entry.appKey)) return;
    // The same one told twice is shown once; a new connection counts from 1 again, and
    // the entry of the app is new with it.
    if (notification.sequence != 0 && notification.sequence <= entry._lastSequence) return;
    entry._lastSequence = math.max(entry._lastSequence, notification.sequence);
    final l = _l10n();
    final title = notification.title.trim();
    final body = notification.body.trim();
    if (title.isEmpty && body.isEmpty) return;
    final source = l.appNotificationSource(entry.appName, entry.deviceName);
    unawaited(
      _safe(
        integration.showNotification(
          DesktopNotification(
            id: '${entry.link ?? ''}#${notification.sequence}',
            title: title.isEmpty ? entry.appName : title,
            body: [if (body.isNotEmpty) body, source].join('\n'),
            iconPng: entry.icon,
          ),
        ),
      ),
    );
  }

  void _onBadge(RemoteAppEntry entry, String? badge) {
    if (_disposed || entry.badge == badge) return;
    entry.badge = badge;
    for (final viewId in _viewsOf(entry)) {
      unawaited(_safe(integration.setBadge(viewId, badge)));
    }
    _syncTray();
    notifyListeners();
  }

  /// A notification was clicked. Its ID carries the link of the app that showed it, so
  /// the app comes forward where it is open, and is opened again where it is not
  /// (also after this program was quit and started again).
  void _onNotificationClick(String id) {
    final hash = id.lastIndexOf('#');
    final link = parseAppLink(hash < 0 ? id : id.substring(0, hash));
    if (link != null) onOpenLink?.call(link);
  }

  // Bringing an app forward ---------------------------------------------------------

  /// Brings the windows of the app forward if it is up (or opening), and says whether
  /// it was.
  bool activate(String peerId, String appKey) {
    final entry = entryFor(peerId, appKey);
    if (entry == null) return false;
    final appView = entry.appView;
    if (appView.seamless) {
      appView.windows?.bringForward();
    } else if (appView.launch != null) {
      unawaited(
        appView.showWindow(workspace.mainWindow.controls, _l10n().appViewWindowTitle),
      );
    }
    return true;
  }

  // The tray ---------------------------------------------------------------------

  void _onTrayAction(String id) {
    if (_disposed) return;
    switch (id) {
      case kTrayOpen:
        unawaited(_safe(workspace.host.focusWindow(workspace.mainWindow.viewId)));
      case kTrayQuit:
        unawaited(workspace.requestCloseWindow(workspace.mainWindow.viewId));
      case final String action when action.startsWith(kTrayAppPrefix):
        final link = parseAppLink(action.substring(kTrayAppPrefix.length));
        if (link != null) onOpenLink?.call(link);
    }
  }

  /// The tray comes with the first remote app, not before: a person who never uses
  /// one has nothing in the tray. It keeps its menu up to date from then on.
  void _syncTray() {
    if (_disposed || (_entries.isEmpty && !_trayCreated)) return;
    _trayCreated = true;
    final l = _l10n();
    final apps = [
      for (final entry in _entries.values)
        if (entry.link case final link?)
          TrayApp(label: entry.label(l), link: link, badge: entry.badge),
    ];
    unawaited(_safe(integration.setTrayMenu(trayMenuFor(l, apps))));
  }

  /// Closing the main window keeps the program in the tray while a remote app is open
  /// and the person wants that.
  void _syncKeepInTray() {
    if (_disposed) return;
    final keep = memory.keepInTray && _entries.values.any((entry) => entry.hasWindows);
    if (_keepSent == keep) return;
    _keepSent = keep;
    unawaited(_safe(integration.setKeepInTray(keep)));
  }

  // Shortcuts --------------------------------------------------------------------

  /// Where the shortcut of [target] is on this computer.
  ShortcutPlacement shortcutOf(AppTarget target) => memory.shortcutOf(target.peerId, target.appKey);

  /// Puts a shortcut of [target] in the Start menu (on a Mac: in Applications); with
  /// [desktop] on the desktop as well. Returns whether it worked.
  Future<bool> addShortcut(AppTarget target, {bool desktop = false}) async {
    final link = target.link;
    if (link == null || !target.canLink) return false;
    final known = memory.record(target.peerId, target.appKey);
    // The name it was first made with, so that it is the same shortcut again.
    final name = known?.shortcutName ?? _l10n().appShortcutName(target.appName, target.deviceName);
    final onDesktop = desktop && !isMac;
    try {
      await integration.createShortcut(
        AppShortcut(name: name, iconPng: target.iconPng, link: link, desktop: onDesktop),
      );
    } on Object {
      return false;
    }
    final keepsDesktop = known?.shortcut == ShortcutPlacement.menuAndDesktop;
    memory.rememberShortcut(
      target.peerId,
      target.appKey,
      placement: onDesktop || keepsDesktop
          ? ShortcutPlacement.menuAndDesktop
          : ShortcutPlacement.menu,
      name: name,
      appName: target.appName,
      deviceName: target.deviceName,
      iconPng: target.iconPng,
    );
    notifyListeners();
    return true;
  }

  /// Takes the shortcut of [target] away, from wherever it was put. Returns whether it
  /// worked.
  Future<bool> removeShortcut(AppTarget target) async {
    final link = target.link;
    if (link == null) return false;
    final known = memory.record(target.peerId, target.appKey);
    final name = known?.shortcutName ?? _l10n().appShortcutName(target.appName, target.deviceName);
    try {
      await integration.removeShortcut(AppShortcut(name: name, link: link, desktop: true));
    } on Object {
      return false;
    }
    memory.forgetShortcut(target.peerId, target.appKey);
    notifyListeners();
    return true;
  }

  Future<void> _safe(Future<void> work) async {
    try {
      await work;
    } on Object catch (error) {
      if (kDebugMode) debugPrint('desktop integration call failed: $error');
    }
  }
}
