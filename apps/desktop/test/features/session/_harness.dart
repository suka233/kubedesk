import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

/// A session that records every call made on it.
class FakeRemoteSession implements RemoteSession {
  FakeRemoteSession({
    List<RemoteDisplay>? displays,
    SessionState state = const SessionState(SessionStateKind.connected),
    this.peerName = 'Office PC',
  }) : _displays =
           displays ??
           const [
             RemoteDisplay(
               id: 1,
               name: 'Display 1',
               width: 1920,
               height: 1080,
               primary: true,
             ),
           ] {
    _state = state;
    _activeDisplay = _displays.first.id;
  }

  /// Calls in order, for example `move 960.0,540.0` or `button left down`.
  final List<String> log = [];

  List<RemoteDisplay> _displays;
  late SessionState _state;
  int? _activeDisplay;
  QualityPreset _quality = QualityPreset.auto;
  bool _viewOnly = false;
  KeyboardMode _keyboardMode = KeyboardMode.mapped;
  SessionStats _stats = const SessionStats(
    fps: 30,
    bitrateKbps: 4200,
    rttMs: 18,
    codec: 'VP9',
    decodeMs: 2.1,
  );
  RemoteCursor _cursor = const RemoteCursor(position: ui.Offset(100, 100));

  final _stateC = StreamController<SessionState>.broadcast();
  final _statsC = StreamController<SessionStats>.broadcast();
  final _displaysC = StreamController<List<RemoteDisplay>>.broadcast();
  final _activeC = StreamController<int?>.broadcast();
  final _cursorC = StreamController<RemoteCursor>.broadcast();
  final _viewOnlyC = StreamController<bool>.broadcast();
  final _framesC = StreamController<ui.Image>.broadcast();
  ui.Image? frame;

  /// The other computer's displays changed.
  void emitDisplays(List<RemoteDisplay> displays) {
    _displays = displays;
    _displaysC.add(displays);
  }

  void emitState(SessionState s) {
    _state = s;
    _stateC.add(s);
  }

  void emitCursor(RemoteCursor c) {
    _cursor = c;
    _cursorC.add(c);
  }

  void emitStats(SessionStats s) {
    _stats = s;
    _statsC.add(s);
  }

  int count(String prefix) => log.where((e) => e.startsWith(prefix)).length;

  @override
  bool get peerCanBeSecondScreen => false;
  @override
  Stream<bool> get peerSecondScreenChanges => const Stream.empty();
  @override
  Future<void> setPeerAlsoSecondScreen(bool on, {SecondScreenSide? side}) async {}

  @override
  final String peerName;
  @override
  String get sessionId => 'fake-1';
  @override
  String get peerId => 'office-pc';
  @override
  DevicePlatform get peerPlatform => DevicePlatform.windows;
  @override
  String get sas => 'A1-B2-C3';
  @override
  bool get passwordSaved => false;

  @override
  Stream<SessionState> get state => _stateC.stream;
  @override
  SessionState get currentState => _state;
  @override
  Stream<SessionStats> get stats => _statsC.stream;
  @override
  SessionStats get currentStats => _stats;
  @override
  Stream<List<RemoteDisplay>> get displays => _displaysC.stream;
  @override
  List<RemoteDisplay> get currentDisplays => _displays;
  @override
  int? get activeDisplayId => _activeDisplay;
  @override
  Stream<int?> get activeDisplayChanges => _activeC.stream;
  @override
  int? get textureId => null;
  @override
  Stream<ui.Image>? get frames => _framesC.stream;
  @override
  ui.Image? get latestFrame => frame;
  @override
  Stream<RemoteCursor> get cursor => _cursorC.stream;
  @override
  RemoteCursor get currentCursor => _cursor;

  @override
  Future<void> selectDisplay(int displayId) async {
    log.add('select $displayId');
    _activeDisplay = displayId;
    _activeC.add(displayId);
  }

  @override
  Future<void> setQuality(QualityPreset preset) async {
    log.add(
      'quality ${preset.kind.name} ${preset.fps ?? ''} ${preset.kbps ?? ''}'.trim(),
    );
    _quality = preset;
  }

  @override
  QualityPreset get quality => _quality;
  @override
  Future<void> setViewOnly(bool viewOnly) async {
    log.add('viewOnly $viewOnly');
    _viewOnly = viewOnly;
    _viewOnlyC.add(viewOnly);
  }

  @override
  bool get viewOnly => _viewOnly;
  @override
  Stream<bool> get viewOnlyChanges => _viewOnlyC.stream;
  @override
  KeyboardMode get keyboardMode => _keyboardMode;
  @override
  Future<void> setKeyboardMode(KeyboardMode mode) async {
    log.add('keyboardMode ${mode.name}');
    _keyboardMode = mode;
  }

  @override
  void sendMouseMove(double x, double y) => log.add('move $x,$y');
  @override
  void sendMouseButton(MouseButton button, bool down) =>
      log.add('button ${button.name} ${down ? 'down' : 'up'}');
  @override
  void sendMouseWheel(double dx, double dy, {bool pixels = true}) => log.add('wheel $dx,$dy');

  @override
  void sendScroll(
    double dx,
    double dy, {
    ScrollPhase? phase,
    MomentumPhase? momentum,
  }) => sendMouseWheel(dx, dy);
  @override
  void sendKey(int hidUsage, bool down, {String? character}) => log.add(
    'key $hidUsage ${down ? 'down' : 'up'}${character == null ? '' : ' char=$character'}',
  );
  @override
  void sendText(String text) => log.add('text $text');
  @override
  Future<void> sendCtrlAltDel() async => log.add('ctrlAltDel');
  @override
  Future<void> releaseAllKeys() async => log.add('releaseAll');

  @override
  final ClipboardSync clipboard = FakeClipboard();
  @override
  final FileTransfer files = FakeFiles();
  @override
  final FakeChat chat = FakeChat();

  @override
  Future<void> close() async {
    log.add('close');
    emitState(
      const SessionState(SessionStateKind.closed, closeReason: 'local'),
    );
  }
}

class FakeClipboard implements ClipboardSync {
  bool _enabled = true;
  final _c = StreamController<bool>.broadcast();
  @override
  bool get enabled => _enabled;
  @override
  Stream<bool> get enabledChanges => _c.stream;
  @override
  Future<void> setEnabled(bool enabled) async {
    _enabled = enabled;
    _c.add(enabled);
  }

  @override
  ClipboardEvent? get last => null;
  @override
  Stream<ClipboardEvent> get events => const Stream.empty();
}

class FakeChat implements Chat {
  final List<ChatMessage> _messages = [];
  final _c = StreamController<List<ChatMessage>>.broadcast();
  @override
  List<ChatMessage> get messages => List.unmodifiable(_messages);
  @override
  Stream<List<ChatMessage>> get changes => _c.stream;
  @override
  Future<void> send(String text) async {}

  void receive(String text) {
    _messages.add(
      ChatMessage(
        id: 'm${_messages.length}',
        text: text,
        fromMe: false,
        at: DateTime(2026),
      ),
    );
    _c.add(messages);
  }
}

class FakeFiles implements FileTransfer {
  List<TransferJob> jobs0 = const [];
  @override
  List<TransferJob> get currentJobs => jobs0;
  @override
  Stream<List<TransferJob>> get jobs => const Stream.empty();
  @override
  String get remoteSeparator => '/';
  @override
  String get localSeparator => '/';
  @override
  Future<List<FileEntry>> listRemote(String path) async => const [];
  @override
  Future<List<FileEntry>> listLocal(String path) async => const [];
  @override
  Future<String> remoteHome() async => '/';
  @override
  Future<String> localHome() async => '/';
  @override
  Future<TransferJob> upload(
    List<String> localPaths,
    String remoteDir, {
    ConflictPolicy policy = ConflictPolicy.ask,
  }) => throw UnimplementedError();
  @override
  Future<TransferJob> download(
    List<String> remotePaths,
    String localDir, {
    ConflictPolicy policy = ConflictPolicy.ask,
  }) => throw UnimplementedError();
  @override
  Future<void> pause(String jobId) async {}
  @override
  Future<void> resume(String jobId) async {}
  @override
  Future<void> cancel(String jobId) async {}
  @override
  Future<void> resolveConflict(
    String jobId,
    ConflictPolicy policy, {
    bool applyToAll = false,
  }) async {}
  @override
  Future<void> mkdirRemote(String path) async {}
  @override
  Future<void> removeRemote(String path) async {}
  @override
  Future<void> renameRemote(String from, String to) async {}
}

/// Window controls whose state tests can change.
class FakeWindowControls implements WindowControls {
  final ValueNotifier<bool> focusedValue = ValueNotifier(true);
  final ValueNotifier<bool> fullscreenValue = ValueNotifier(false);
  final List<String> closedTabs = [];

  /// The camera tabs that were asked for: `title`, and the session they show.
  final List<(RemoteSession, String)> cameraTabs = [];
  final List<FutureOr<void> Function()> cameraTabClosers = [];

  /// The display windows that were asked for: the session, the display and the
  /// title. [displayWindowClosers] holds what closing each of them runs.
  final List<(RemoteSession, int, String)> displayWindows = [];
  final List<FutureOr<void> Function()> displayWindowClosers = [];
  final List<(RemoteSession, int, String)> displayTabs = [];

  /// The remote app windows that were asked for: the session and the title.
  /// [appViewWindowClosers] holds what closing each of them runs.
  final List<(RemoteSession, String)> appViewWindows = [];
  final List<FutureOr<void> Function()> appViewWindowClosers = [];

  /// The sessions whose own tab was asked to come forward.
  final List<RemoteSession> shownSessionTabs = [];

  /// Whether this fake can open a window.
  bool canOpenWindows = true;

  @override
  int get viewId => 0;
  @override
  ValueListenable<bool> get focused => focusedValue;
  @override
  ValueListenable<bool> get fullscreen => fullscreenValue;
  @override
  Future<void> setFullscreen(bool value) async => fullscreenValue.value = value;
  @override
  void closeTab(String tabId) => closedTabs.add(tabId);
  @override
  void openCameraTab(
    RemoteSession session, {
    required String title,
    required FutureOr<void> Function() onClose,
  }) {
    cameraTabs.add((session, title));
    cameraTabClosers.add(onClose);
  }

  @override
  Future<bool> openDisplayWindow(
    RemoteSession session, {
    required int displayId,
    required String title,
    required FutureOr<void> Function() onClose,
  }) async {
    if (!canOpenWindows) return false;
    displayWindows.add((session, displayId, title));
    displayWindowClosers.add(onClose);
    return true;
  }

  @override
  Future<bool> openDisplayTab(
    RemoteSession session, {
    required int displayId,
    required String title,
    required FutureOr<void> Function() onClose,
    required bool activate,
  }) async {
    displayTabs.add((session, displayId, title));
    return true;
  }

  @override
  Future<bool> openAppViewWindow(
    RemoteSession session, {
    required String title,
    Uint8List? icon,
    int? catalogId,
    required FutureOr<void> Function() onClose,
  }) async {
    if (!canOpenWindows) return false;
    appViewWindows.add((session, title));
    appViewWindowClosers.add(onClose);
    return true;
  }

  @override
  void showSessionTab(RemoteSession session) => shownSessionTabs.add(session);
}

/// Wraps [child] in the theme, localisation and window scopes of the app.
class SessionHarness extends StatelessWidget {
  const SessionHarness({
    super.key,
    required this.child,
    this.controls,
    this.tab,
    this.tabActive = true,
    this.brightness = Brightness.light,
    this.locale = const Locale('en'),
  });

  final Widget child;
  final WindowControls? controls;
  final TabState? tab;
  final bool tabActive;
  final Brightness brightness;
  final Locale locale;

  @override
  Widget build(BuildContext context) {
    Widget body = child;
    if (tab != null) body = TabScope(tab: tab!, active: tabActive, child: body);
    if (controls != null) body = WindowScope(controls: controls!, child: body);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: KdTheme.light(),
      darkTheme: KdTheme.dark(),
      themeMode: brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: Scaffold(body: body),
    );
  }
}

/// Pumps [child] in a window of [size].
Future<void> pumpSession(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(1000, 600),
  WindowControls? controls,
  TabState? tab,
  bool tabActive = true,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    SessionHarness(
      controls: controls,
      tab: tab,
      tabActive: tabActive,
      brightness: brightness,
      locale: locale,
      child: child,
    ),
  );
  await tester.pump();
}

/// Gives [session] a first picture so that the "waiting for the picture"
/// spinner (which never settles) is not shown.
Future<void> giveFrame(WidgetTester tester, FakeRemoteSession session) async {
  session.frame = await tester.runAsync(
    () => createTestImage(width: 16, height: 9),
  );
}

/// Drops layout-overflow reports for the rest of the test. Used where the
/// files and chat panels (which have their own tests) are only opened, so that
/// the session page tests do not depend on how their contents lay out in a
/// small box.
void ignorePanelOverflow() {
  final old = FlutterError.onError;
  FlutterError.onError = (details) {
    if (details.exceptionAsString().contains('overflowed')) return;
    old?.call(details);
  };
  addTearDown(() => FlutterError.onError = old);
}

/// Opens the "More" menu of the session toolbar and lets it finish opening.
Future<void> openToolbarMore(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.more_horiz_rounded));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

/// Opens the "More" menu and chooses the entry with [label]. A submenu opens
/// and needs one more tap. The menu is the last thing in the overlay, so a
/// label that the picture also shows (a badge) means the entry.
Future<void> chooseFromToolbarMore(WidgetTester tester, String label) async {
  await openToolbarMore(tester);
  await tester.tap(find.text(label).last);
  // The menu closes, then a dialog or submenu opens on a later frame.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 350));
  // Whatever the dialog loads when it opens needs one more frame to show.
  await tester.pump();
}
