import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'session.dart';

/// What a window of the remote application is.
enum AppViewWindowKind {
  /// An ordinary window of the application.
  normal,

  /// A dialog or settings window with a title of its own.
  dialog,

  /// A sheet that hangs from a window.
  sheet,

  /// A menu, drop-down list or tool tip: no window of its own, it is part of the
  /// picture of the window it belongs to.
  popup;

  static AppViewWindowKind fromWire(Object? value) => switch (value) {
    'dialog' => dialog,
    'sheet' => sheet,
    'popup' => popup,
    _ => normal,
  };
}

/// One entry of the list of windows the other computer sends: a window of the
/// application, or a menu or sheet that belongs to one.
///
/// Sizes in pixels are the pixels of the other computer's screen and of the picture;
/// positions and sizes in points are the ones its system lays windows out in. The
/// ratio of the two is [pixelsPerPoint].
@immutable
class AppViewWindow {
  const AppViewWindow({
    required this.windowId,
    required this.kind,
    this.parentWindowId,
    this.title = '',
    required this.widthPx,
    required this.heightPx,
    this.widthPoints = 0,
    this.heightPoints = 0,
    this.xPoints = 0,
    this.yPoints = 0,
    this.zOrder = 0,
    this.active = false,
    this.cornerRadiusPoints = 0,
    this.streamId,
    this.captureXPx = 0,
    this.captureYPx = 0,
    this.captureWidthPx = 0,
    this.captureHeightPx = 0,
    this.titleBar,
    this.windowButtons,
    this.stageCrop,
    this.layoutGeneration = 0,
  });

  factory AppViewWindow.fromJson(Map<String, dynamic> json) => AppViewWindow(
    windowId: json['window_id'] as int,
    kind: AppViewWindowKind.fromWire(json['kind']),
    parentWindowId: json['parent_window_id'] as int?,
    title: json['title'] as String? ?? '',
    widthPx: (json['width_px'] as num?)?.toInt() ?? 0,
    heightPx: (json['height_px'] as num?)?.toInt() ?? 0,
    widthPoints: (json['width_points'] as num?)?.toDouble() ?? 0,
    heightPoints: (json['height_points'] as num?)?.toDouble() ?? 0,
    xPoints: (json['x_points'] as num?)?.toDouble() ?? 0,
    yPoints: (json['y_points'] as num?)?.toDouble() ?? 0,
    zOrder: (json['z_order'] as num?)?.toInt() ?? 0,
    active: json['active'] as bool? ?? false,
    cornerRadiusPoints: (json['corner_radius_points'] as num?)?.toDouble() ?? 0,
    streamId: (json['stream_id'] as num?)?.toInt(),
    captureXPx: (json['capture_x_px'] as num?)?.toInt() ?? 0,
    captureYPx: (json['capture_y_px'] as num?)?.toInt() ?? 0,
    captureWidthPx: (json['capture_width_px'] as num?)?.toInt() ?? 0,
    captureHeightPx: (json['capture_height_px'] as num?)?.toInt() ?? 0,
    titleBar: _pointRect(json['title_bar']),
    windowButtons: _pointRect(json['window_buttons']),
    stageCrop: _pointRect(json['stage_crop']),
    layoutGeneration: (json['stage_crop'] as Map?)?['layout_generation'] as int? ?? 0,
  );

  static Rect? _pointRect(Object? value) {
    if (value case {'x': num x, 'y': num y, 'width': num width, 'height': num height}
        when x.isFinite &&
            y.isFinite &&
            x >= 0 &&
            y >= 0 &&
            width.isFinite &&
            height.isFinite &&
            width > 0 &&
            height > 0) {
      return Rect.fromLTWH(x.toDouble(), y.toDouble(), width.toDouble(), height.toDouble());
    }
    return null;
  }

  /// Identifies the window for as long as it lives on the other computer.
  final int windowId;
  final AppViewWindowKind kind;

  /// The window a menu or sheet belongs to; null for a window of its own.
  final int? parentWindowId;
  final String title;

  /// The size of the window's content in physical pixels.
  final int widthPx;
  final int heightPx;
  final double widthPoints;
  final double heightPoints;

  /// Where the window stands on the other computer's stage, in points.
  final double xPoints;
  final double yPoints;

  /// Smaller is nearer to the front.
  final int zOrder;

  /// The window the other computer's keyboard goes to.
  final bool active;

  /// The radius of the window's corners as the other computer reports it; zero
  /// where it does not know.
  final double cornerRadiusPoints;

  /// The stream that carries the picture of the window and of its menus (a menu
  /// names the stream of the window it belongs to). Null while the window has no
  /// stream: the other computer keeps a limited number running.
  final int? streamId;

  /// Which rectangle of the window's own pixel space the stream's picture shows.
  /// The origin is the top-left corner of the window's content; the rectangle is
  /// larger than the window where a menu reaches out of it. All zero where the other
  /// computer does not say, which means the picture is the window and nothing else.
  final int captureXPx;
  final int captureYPx;
  final int captureWidthPx;
  final int captureHeightPx;

  /// The system title bar in points from the uncropped window's top-left corner.
  final Rect? titleBar;

  /// Bounds enclosing the system window buttons, in the same points as [titleBar].
  final Rect? windowButtons;

  /// Bounds in the shared stage texture, in physical pixels.
  final Rect? stageCrop;

  /// Layout code required to show [stageCrop].
  final int layoutGeneration;

  /// A window of its own (not a menu or sheet that belongs to another).
  bool get isTopLevel => parentWindowId == null;

  /// A window of its own that has no stream now: its picture is not there until
  /// the person goes to it and the other computer takes it up again.
  bool get paused => isTopLevel && streamId == null;

  /// Pixels of the other computer's screen per point.
  double get pixelsPerPoint {
    if (widthPoints > 0 && widthPx > 0) return widthPx / widthPoints;
    if (heightPoints > 0 && heightPx > 0) return heightPx / heightPoints;
    return 1;
  }

  /// The window's own content, from the top-left corner.
  Rect get contentRect => Rect.fromLTWH(0, 0, widthPx.toDouble(), heightPx.toDouble());

  /// What the stream's picture shows, in the pixel space of the window's content.
  Rect get captureRect => captureWidthPx > 0 && captureHeightPx > 0
      ? Rect.fromLTWH(
          captureXPx.toDouble(),
          captureYPx.toDouble(),
          captureWidthPx.toDouble(),
          captureHeightPx.toDouble(),
        )
      : contentRect;

  /// Where [child] (a menu or sheet) lies in the pixel space of this window's
  /// content.
  Rect contentRectOf(AppViewWindow child) {
    final scale = pixelsPerPoint;
    return Rect.fromLTWH(
      (child.xPoints - xPoints) * scale,
      (child.yPoints - yPoints) * scale,
      child.widthPx.toDouble(),
      child.heightPx.toDouble(),
    );
  }

  /// The same window with what is given changed. [streamId] is a function so that the
  /// stream can be given as none.
  AppViewWindow copyWith({
    String? title,
    int? widthPx,
    int? heightPx,
    double? widthPoints,
    double? heightPoints,
    bool? active,
    int? Function()? streamId,
    int? captureXPx,
    int? captureYPx,
    int? captureWidthPx,
    int? captureHeightPx,
  }) => AppViewWindow(
    windowId: windowId,
    kind: kind,
    parentWindowId: parentWindowId,
    title: title ?? this.title,
    widthPx: widthPx ?? this.widthPx,
    heightPx: heightPx ?? this.heightPx,
    widthPoints: widthPoints ?? this.widthPoints,
    heightPoints: heightPoints ?? this.heightPoints,
    xPoints: xPoints,
    yPoints: yPoints,
    zOrder: zOrder,
    active: active ?? this.active,
    cornerRadiusPoints: cornerRadiusPoints,
    streamId: streamId == null ? this.streamId : streamId(),
    captureXPx: captureXPx ?? this.captureXPx,
    captureYPx: captureYPx ?? this.captureYPx,
    captureWidthPx: captureWidthPx ?? this.captureWidthPx,
    captureHeightPx: captureHeightPx ?? this.captureHeightPx,
    titleBar: titleBar,
    windowButtons: windowButtons,
    stageCrop: stageCrop,
    layoutGeneration: layoutGeneration,
  );

  @override
  bool operator ==(Object other) =>
      other is AppViewWindow &&
      other.windowId == windowId &&
      other.kind == kind &&
      other.parentWindowId == parentWindowId &&
      other.title == title &&
      other.widthPx == widthPx &&
      other.heightPx == heightPx &&
      other.widthPoints == widthPoints &&
      other.heightPoints == heightPoints &&
      other.xPoints == xPoints &&
      other.yPoints == yPoints &&
      other.zOrder == zOrder &&
      other.active == active &&
      other.cornerRadiusPoints == cornerRadiusPoints &&
      other.streamId == streamId &&
      other.captureXPx == captureXPx &&
      other.captureYPx == captureYPx &&
      other.captureWidthPx == captureWidthPx &&
      other.captureHeightPx == captureHeightPx &&
      other.titleBar == titleBar &&
      other.windowButtons == windowButtons &&
      other.stageCrop == stageCrop &&
      other.layoutGeneration == layoutGeneration;

  @override
  int get hashCode => Object.hash(
    windowId,
    kind,
    parentWindowId,
    title,
    widthPx,
    heightPx,
    widthPoints,
    heightPoints,
    xPoints,
    yPoints,
    zOrder,
    active,
    Object.hash(
      cornerRadiusPoints,
      streamId,
      captureXPx,
      captureYPx,
      captureWidthPx,
      captureHeightPx,
      titleBar,
      windowButtons,
      stageCrop,
      layoutGeneration,
    ),
  );
}

/// The whole list of windows of the remote application, as the other computer
/// last sent it. A new one replaces the old.
@immutable
class AppViewWindows {
  const AppViewWindows({
    required this.displayId,
    required this.windows,
    this.subscribedDisplayIds = const [],
    this.iconPng,
    this.appViewId = 0,
    this.streamLimitReached = false,
  });

  /// The stage the windows stand on (the screen [AppViewDisplay.id] names).
  final int displayId;
  final List<AppViewWindow> windows;
  final int appViewId;

  /// Some windows are listed without capture because the session reached its stream limit.
  final bool streamLimitReached;

  /// The streams the other computer has subscribed this session to.
  final List<int> subscribedDisplayIds;

  /// The picture of the application's icon, in PNG; null while the other computer
  /// has not sent one. It is sent once and kept for the following lists.
  final Uint8List? iconPng;

  /// The windows of their own, the first of them the one in front.
  List<AppViewWindow> get topLevel {
    final list = [
      for (final w in windows)
        if (w.isTopLevel) w,
    ];
    return list..sort((a, b) => a.zOrder.compareTo(b.zOrder));
  }

  /// The menus and sheets that belong to window [id].
  List<AppViewWindow> childrenOf(int id) => [
    for (final w in windows)
      if (w.parentWindowId == id) w,
  ];

  AppViewWindow? byId(int id) {
    for (final w in windows) {
      if (w.windowId == id) return w;
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is AppViewWindows &&
      other.displayId == displayId &&
      other.appViewId == appViewId &&
      other.streamLimitReached == streamLimitReached &&
      listEquals(other.windows, windows) &&
      listEquals(other.subscribedDisplayIds, subscribedDisplayIds) &&
      other.iconPng == iconPng;

  @override
  int get hashCode => Object.hash(
    displayId,
    appViewId,
    streamLimitReached,
    Object.hashAll(windows),
    Object.hashAll(subscribedDisplayIds),
    iconPng,
  );
}

/// How far a drag of a window that the other computer carries out has come.
/// Presentation tier of a controller window.
enum AppViewWindowPresence { foreground, background, hidden }

/// What can be asked of a window of the remote application.
enum AppViewWindowAction {
  /// Gives the window the content size of `widthPx` by `heightPx`.
  resize,

  /// Brings the window to the front and gives it the keyboard.
  activate,

  /// Closes it as its close button would. It may stay, to ask whether to save.
  close,

  /// Maximises it: `widthPx` by `heightPx` is the size it got here.
  zoom,

  /// Tells that the window was minimised here. It stays where it is there.
  minimize,

  /// Requests normal termination of the application view. Use window ID zero.
  quitApplication,
}

/// One input at a position in a window: a move, a button or the wheel.
sealed class AppViewPointerEvent {
  const AppViewPointerEvent({this.windowId});

  /// Top-level input target when several windows use the same stream.
  final int? windowId;
}

class AppViewPointerMove extends AppViewPointerEvent {
  const AppViewPointerMove({super.windowId});
}

class AppViewPointerButton extends AppViewPointerEvent {
  const AppViewPointerButton(this.button, {required this.down, super.windowId});

  final MouseButton button;
  final bool down;
}

class AppViewPointerWheel extends AppViewPointerEvent {
  const AppViewPointerWheel(this.dx, this.dy, {this.pixels = true, super.windowId});

  final double dx;
  final double dy;

  /// The deltas are pixels; otherwise lines.
  final bool pixels;
}

/// The windows of the remote application one by one, and the input that goes to
/// them: what a session that shows an application as windows of its own offers.
abstract interface class AppViewWindowsAccess {
  /// The windows now; null while there is no remote application.
  AppViewWindows? get appViewWindows;

  /// Each new list of windows, and null when the remote application ended.
  Stream<AppViewWindows?> get appViewWindowChanges;

  /// Current window lists indexed by view ID, or zero on a single-app connection.
  Map<int, AppViewWindows> get appViewWindowLists;

  /// Replacement lists for all current views.
  Stream<Map<int, AppViewWindows>> get appViewWindowListChanges;

  /// Asks for [action] on a window. The answer is the window as it is afterwards,
  /// null where it is gone. For [AppViewWindowAction.resize] and
  /// [AppViewWindowAction.zoom] the size is [widthPx] by [heightPx] in physical
  /// pixels, and the answer says what the application made of it.
  Future<AppViewWindow?> operateAppViewWindow(
    int windowId,
    AppViewWindowAction action, {
    int? widthPx,
    int? heightPx,
    int? appViewId,
  });

  /// Asks whether a press of the main button at ([x], [y]) of the window of stream
  /// [streamId] is on the window's own title bar, which this side then drags with
  /// the system, so that the press is not sent. Reads, changes nothing.
  Future<bool> probeAppViewDrag(int streamId, int x, int y, {int? windowId});

  /// Reports whether a native top-level window has any visible content.
  Future<void> reportAppViewWindowVisibility(
    int windowId,
    int streamId,
    bool visible, {
    AppViewWindowPresence? presence,
  });

  /// Changes video subscriptions for windows in one view.
  Future<void> setAppViewWindowsSubscribed(
    List<int> windowIds, {
    int? appViewId,
    required bool subscribed,
  });

  /// Requests a fresh keyframe for this window stream.
  Future<void> refreshAppViewWindow(int streamId);

  /// Sends [event] at ([x], [y]) of the window of stream [streamId]: physical
  /// pixels from the top-left corner of the window's content. A menu is part of the
  /// window's picture and has its position in the same pixels, possibly negative.
  Future<void> sendAppViewPointer(int streamId, int x, int y, AppViewPointerEvent event);
}

extension RemoteSessionAppViewWindows on RemoteSession {
  AppViewWindowsAccess? get appViewWindowsAccess => switch (this) {
    final AppViewWindowsAccess access => access,
    _ => null,
  };
}

/// Crops of one stage frame that has been submitted to the native texture.
@immutable
class AppViewStageFrame {
  const AppViewStageFrame({
    required this.textureId,
    required this.generation,
    required this.size,
    required this.crops,
  });

  final int textureId;
  final int generation;
  final Size size;
  final Map<int, Rect> crops;

  factory AppViewStageFrame.fromJson(Map<String, dynamic> value) => AppViewStageFrame(
    textureId: value['texture_id'] as int,
    generation: value['layout_generation'] as int,
    size: Size((value['width'] as num).toDouble(), (value['height'] as num).toDouble()),
    crops: Map.unmodifiable({
      for (final entry in (value['crops'] as Map<String, dynamic>).entries)
        if (entry.value case [final num x, final num y, final num w, final num h])
          int.parse(entry.key): Rect.fromLTWH(
            x.toDouble(),
            y.toDouble(),
            w.toDouble(),
            h.toDouble(),
          ),
    }),
  );
}

/// Shared application textures carry their own presentation geometry.
abstract interface class AppViewStagePresentation {
  AppViewStageFrame? appStageFrame(int streamId);
  Stream<void> get appStageFrameChanges;
}
