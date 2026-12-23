import 'dart:async';
import 'dart:ui' show FlutterView;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../features/camera/camera_page.dart';
import '../features/connect/connection_tab.dart';
import '../features/connect/guest_link_route.dart';
import '../features/home/home_page.dart';
import '../features/nearby/cast_view_page.dart';
import '../features/nearby/second_screen_view_page.dart';
import '../features/onboarding/mac_permission_guide.dart';
import '../features/onboarding/permission_guide_panel.dart';
import '../features/onboarding/permission_guide_resume.dart';
import '../features/session/app_windows/app_window_registry.dart';
import '../features/session/session_page.dart';
import '../shell/kd_app.dart';
import '../shell/settings_controller.dart';
import 'shortcuts.dart';
import 'window_chrome.dart';
import 'window_controls.dart';
import 'window_shell.dart';
import 'workspace.dart';

/// Root of the application: one Flutter view per native window, all in the
/// same isolate, each with its own [KdApp].
///
/// Pass it to `runWidget`. Views that the native layer created but the
/// workspace or the remote app registry does not know yet render nothing.
class MultiViewApp extends StatefulWidget {
  const MultiViewApp({
    super.key,
    required this.workspace,
    this.homeBuilder,
    this.sessionBuilder,
    this.cameraBuilder,
    this.displayBuilder,
    this.bannerBuilder,
    this.controlNoteBuilder,
    this.launchArguments,
  });

  final Workspace workspace;

  /// Content of the home tab; defaults to [HomePage].
  final WidgetBuilder? homeBuilder;

  /// Content of a session tab; defaults to [SessionPage].
  final Widget Function(BuildContext context, RemoteSession session)? sessionBuilder;

  /// Content of a camera tab; defaults to [CameraPage].
  final Widget Function(BuildContext context, RemoteSession session)? cameraBuilder;

  /// Content of a tab that shows one display; defaults to [SessionPage] on that
  /// display.
  final Widget Function(BuildContext context, RemoteSession session, int displayId)? displayBuilder;

  /// Bar shown above the content of every tabbed window.
  final WidgetBuilder? bannerBuilder;

  /// Tells in every window but the small auxiliary ones that somebody controls
  /// this computer.
  final ControlNoteBuilder? controlNoteBuilder;
  final List<String>? launchArguments;

  @override
  State<MultiViewApp> createState() => _MultiViewAppState();
}

class _MultiViewAppState extends State<MultiViewApp> with WidgetsBindingObserver {
  late final TabShortcuts _shortcuts = TabShortcuts(widget.workspace);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _shortcuts.install();
    SettingsController.instance.addListener(_syncAppearance);
    _syncAppearance();
  }

  @override
  void dispose() {
    _shortcuts.uninstall();
    SettingsController.instance.removeListener(_syncAppearance);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Native title bars follow the theme chosen in the settings.
  void _syncAppearance() {
    final value = switch (SettingsController.instance.value.theme) {
      ThemeSetting.system => 'system',
      ThemeSetting.light => 'light',
      ThemeSetting.dark => 'dark',
    };
    unawaited(widget.workspace.host.setAppearance(value));
  }

  /// Views appear and disappear together with a metrics change.
  @override
  void didChangeMetrics() => setState(() {});

  Widget _tabContent(BuildContext context, TabState tab) => switch (tab.kind) {
    TabKind.home => widget.homeBuilder?.call(context) ?? const HomePage(),
    TabKind.connecting => ConnectionTabPage(
      connection: tab.connection!,
      onClose: () => unawaited(widget.workspace.closeTab(tab.id)),
    ),
    TabKind.session when tab.cast != null => CastViewPage(cast: tab.cast!),
    TabKind.session when tab.secondScreen != null => SecondScreenViewPage(
      screen: tab.secondScreen!,
    ),
    TabKind.session =>
      widget.sessionBuilder?.call(context, tab.session!) ??
          SessionPage(
            session: tab.session!,
            loadingKey: tab.loadingKey,
            approvalSeen: tab.approvalSeen,
          ),
    TabKind.camera =>
      widget.cameraBuilder?.call(context, tab.session!) ?? CameraPage(session: tab.session!),
    TabKind.display when tab.appView => SessionPage(
      session: tab.session!,
      appView: true,
      appCatalogId: tab.appCatalogId,
    ),
    TabKind.display =>
      widget.displayBuilder?.call(context, tab.session!, tab.displayId!) ??
          SessionPage(session: tab.session!, displayId: tab.displayId),
  };

  @override
  Widget build(BuildContext context) {
    final ws = widget.workspace;
    final appViews = RemoteAppViewRegistry.instance;
    final permissionGuide = MacPermissionGuide.instance.updates;
    return ListenableBuilder(
      listenable: Listenable.merge([ws, appViews, permissionGuide]),
      builder: (context, _) {
        final views = <Widget>[];
        final tip = permissionGuide.value;
        for (final FlutterView view in WidgetsBinding.instance.platformDispatcher.views) {
          final window = ws.windowByView(view.viewId);
          final aux = ws.auxWindows[view.viewId];
          final content = aux?.builder ?? appViews.builderFor(view.viewId);
          if (window != null) {
            views.add(
              View(
                key: ValueKey('view-${view.viewId}'),
                view: view,
                // A window that is not on screen keeps its state but runs no animation.
                child: ListenableBuilder(
                  listenable: window,
                  builder: (context, home) => TickerMode(enabled: window.visible, child: home!),
                  child: KdApp(
                    home: WindowScope(
                      controls: window.controls,
                      child: _TabbedWindow(
                        workspace: ws,
                        window: window,
                        tabBuilder: _tabContent,
                        bannerBuilder: widget.bannerBuilder,
                        controlNoteBuilder: widget.controlNoteBuilder,
                        launchArguments: window.isMain ? widget.launchArguments : null,
                      ),
                    ),
                  ),
                ),
              ),
            );
          } else if (tip != null && tip.viewId == view.viewId) {
            views.add(
              View(
                key: ValueKey('view-${view.viewId}'),
                view: view,
                // The panel stands beside System Settings, which follows the system theme.
                child: KdApp(followSystemTheme: true, home: PermissionGuidePanel(update: tip)),
              ),
            );
          } else if (content != null) {
            final note = aux == null && !appViews.isPopup(view.viewId)
                ? widget.controlNoteBuilder
                : null;
            final app = KdApp(
              home: note == null
                  ? Builder(builder: content)
                  : Stack(
                      fit: StackFit.expand,
                      children: [
                        Builder(builder: content),
                        // The top of the picture has the app's own title bar.
                        Positioned(
                          left: KdTokens.s12,
                          bottom: KdTokens.s12,
                          child: Builder(
                            builder: (context) => note(context, ControlNotePlace.floating),
                          ),
                        ),
                      ],
                    ),
            );
            views.add(
              View(
                key: ValueKey('view-${view.viewId}'),
                view: view,
                child: aux == null
                    ? app
                    : ValueListenableBuilder(
                        valueListenable: aux.visible,
                        builder: (context, visible, home) =>
                            TickerMode(enabled: visible, child: home!),
                        child: app,
                      ),
              ),
            );
          }
        }
        return ViewCollection(views: views);
      },
    );
  }
}

class _TabbedWindow extends StatelessWidget {
  const _TabbedWindow({
    required this.workspace,
    required this.window,
    required this.tabBuilder,
    this.bannerBuilder,
    this.controlNoteBuilder,
    this.launchArguments,
  });

  final Workspace workspace;
  final WindowState window;
  final TabContentBuilder tabBuilder;
  final WidgetBuilder? bannerBuilder;
  final ControlNoteBuilder? controlNoteBuilder;
  final List<String>? launchArguments;

  @override
  Widget build(BuildContext context) {
    final settings = SettingsController.instance;
    final shell = ListenableBuilder(
      listenable: settings,
      builder: (context, _) => WindowShell(
        workspace: workspace,
        window: window,
        tabBarPosition: settings.value.tabBarPosition,
        tabBuilder: tabBuilder,
        bannerBuilder: bannerBuilder,
        controlNoteBuilder: controlNoteBuilder,
      ),
    );
    final arguments = launchArguments;
    return arguments == null
        ? shell
        : PermissionGuideResumeRoute(
            child: GuestLinkRoute(arguments: arguments, child: shell),
          );
  }
}
