import 'dart:typed_data';

/// Operations implemented by the host. The session's current grants still apply.
enum WorkspaceCapability {
  list,
  select,
  resize,
  openApp,
  newWindow,
  closeWindow,
  quitApp,
  screenshot,
  clipboard,
  zoom,
  virtualDisplay,
}

/// The source of the current workspace video.
enum WorkspaceCaptureMode { window, virtualDisplay, virtualDisplayFallback }

/// Orientation of the controller when it measured the usable viewport.
enum WorkspaceOrientation { portrait, landscape }

/// Available area on the controller in physical pixels.
class WorkspaceScreen {
  const WorkspaceScreen({
    required this.width,
    required this.height,
    required this.scale,
    required this.orientation,
  });

  final int width;
  final int height;
  final double scale;
  final WorkspaceOrientation orientation;
}

/// Result reported by the host for an individual operation.
enum WorkspaceStatus {
  success,
  unsupported,
  permissionDenied,
  windowNotFound,
  appNotFound,
  systemDenied,
  invalidRequest,
  busy,
  confirmationRequired,
  unavailable,
  timeout,
}

/// Application from the host's current catalog. Its ID is local to this session.
class WorkspaceApp {
  const WorkspaceApp({
    required this.id,
    required this.name,
    required this.running,
    required this.launchable,
    this.iconPng,
    this.identifier,
  });

  final int id;
  final String name;
  final bool running;
  final bool launchable;
  final Uint8List? iconPng;

  /// macOS bundle ID or lowercase Windows executable basename, when known.
  final String? identifier;
}

/// Top-level window with a reference to its catalog application.
class WorkspaceWindow {
  const WorkspaceWindow({
    required this.id,
    required this.appId,
    required this.title,
    this.minimized,
  });

  final int id;
  final int appId;
  final String title;

  /// Null when the operating system does not disclose this state.
  final bool? minimized;
}

/// Replacement snapshot returned by a manual refresh.
class WorkspaceCatalog {
  WorkspaceCatalog({
    required Iterable<WorkspaceApp> apps,
    required Iterable<WorkspaceWindow> windows,
  }) : apps = List.unmodifiable(apps),
       windows = List.unmodifiable(windows);

  final List<WorkspaceApp> apps;
  final List<WorkspaceWindow> windows;
}

/// Window currently carried by the session's existing texture or frame stream.
class WorkspaceTarget {
  const WorkspaceTarget({
    required this.window,
    required this.inputId,
    required this.width,
    required this.height,
    required this.adjusted,
    this.captureMode = WorkspaceCaptureMode.window,
    this.zoom,
  });

  final WorkspaceWindow window;

  /// Changes with each activation. Native pointer input uses this automatically.
  final int inputId;

  /// Native capture dimensions in physical pixels.
  final int width;
  final int height;
  final bool adjusted;
  final WorkspaceCaptureMode captureMode;
  final WorkspaceZoomState? zoom;
}

/// Host-confirmed shortcut steps applied to the selected app.
class WorkspaceZoomState {
  const WorkspaceZoomState({required this.appIdentifier, required this.level});

  final String appIdentifier;
  final int level;
}

/// Zoom controls for known workspace apps. Calls require the input grant.
abstract interface class WorkspaceZoom {
  /// Null when the current target has no supported shortcut.
  WorkspaceZoomState? get current;
  Future<WorkspaceResult> zoomIn();
  Future<WorkspaceResult> zoomOut();

  /// Undoes the applied steps and clears the saved preference for this app.
  Future<WorkspaceResult> restore();
}

/// Individual operation response. Transport or local bridge failures throw a
/// KdError. A successfully captured window can have a separate resize failure.
class WorkspaceResult {
  const WorkspaceResult(
    this.status, {
    this.resizeStatus,
    this.focusStatus,
    this.catalog,
    this.png,
    this.zoom,
    this.zoomStatus,
  });

  final WorkspaceStatus status;
  final WorkspaceStatus? resizeStatus;
  final WorkspaceStatus? focusStatus;
  final WorkspaceCatalog? catalog;
  final WorkspaceZoomState? zoom;

  /// Outcome of automatically applying remembered zoom on selection.
  final WorkspaceStatus? zoomStatus;

  /// Original-resolution PNG for a successful controller screenshot.
  final Uint8List? png;

  bool get succeeded => status == WorkspaceStatus.success;
}

/// Local host panel metadata while a window has a saved original placement.
class HostWorkspaceAdjustment {
  const HostWorkspaceAdjustment({
    required this.windowId,
    required this.title,
    required this.appName,
    this.virtualDisplay = false,
  });

  final int windowId;
  final String title;
  final String appName;
  final bool virtualDisplay;
}

/// Controls the negotiated window workspace within a remote session.
abstract interface class SessionWorkspace {
  Set<WorkspaceCapability> get capabilities;
  WorkspaceTarget? get currentTarget;
  Stream<WorkspaceTarget?> get targetChanges;
  WorkspaceZoom get zoom;

  /// Reports the viewport on entry, rotation, or a change in available size.
  Future<WorkspaceResult> reportScreen(WorkspaceScreen screen);
  Future<WorkspaceResult> refresh();
  Future<WorkspaceResult> selectWindow(int windowId);
  Future<WorkspaceResult> leave();
  Future<WorkspaceResult> openApp(int appId);
  Future<WorkspaceResult> newWindow(int appId);
  Future<WorkspaceResult> closeWindow(int windowId);

  /// Pass true only after the controller UI has confirmed quitting the app.
  Future<WorkspaceResult> quitApp(int appId, {required bool confirmed});

  /// Captures the active window. Writing the host clipboard requires its
  /// separate clipboard-write grant.
  Future<WorkspaceResult> screenshot({bool toHostClipboard = false});
}
