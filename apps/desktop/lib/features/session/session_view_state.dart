import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../shell/settings_controller.dart';
import '../../shell/toolbar_memory.dart';
import 'video_geometry.dart';

/// Presentation state of one session that must survive moving its tab to
/// another window (the page widget is rebuilt there, this object is not).
class SessionViewState extends ChangeNotifier {
  SessionViewState._(this._peerId, this._inputMethodMode) {
    // The display preferences of the settings only seed a new session; from
    // then on the session keeps its own values and never writes them back.
    final defaults = _defaults();
    _scaleMode = switch (defaults.defaultScale) {
      DisplayScale.fit => VideoScaleMode.fit,
      DisplayScale.original => VideoScaleMode.original,
      DisplayScale.stretch => VideoScaleMode.stretch,
    };
    _showRemoteCursor = defaults.showRemoteCursor;
    _swapMouseButtons = defaults.swapMouseButtons;
    // What was chosen for this device last time; the settings' value is the
    // default of a device that has none.
    final choice = ToolbarMemory.instance?.of(_peerId);
    _toolbarPinned = choice?.pinned ?? defaults.toolbarPinned;
    _toolbarCollapsed = choice?.collapsed ?? false;
    _toolbarPosition = defaults.toolbarPosition;
  }

  /// The device on the other side, which the toolbar choices belong to.
  final String _peerId;

  /// The settings controller, or null where none was created (a widget under
  /// test or a preview; the controller is created at start-up).
  static SettingsController? get settingsOrNull {
    try {
      return SettingsController.instance;
    } on Error {
      return null;
    }
  }

  /// The saved settings, or the built-in defaults where none are loaded.
  static AppSettings _defaults() => settingsOrNull?.value ?? const AppSettings();

  static final Expando<SessionViewState> _states = Expando('SessionViewState');

  /// The state belonging to [session], created on first use.
  static SessionViewState of(RemoteSession session) =>
      _states[session] ??= SessionViewState._(session.peerId, session.inputMethodMode);

  static const double minPanelWidth = 260;
  static const double maxPanelWidth = 560;
  static const double minPanelHeight = 180;

  late VideoScaleMode _scaleMode;
  late bool _showRemoteCursor;
  late bool _swapMouseButtons;
  InputMethodMode _inputMethodMode;
  bool _toolbarPinned = false;
  bool _toolbarCollapsed = false;
  double _toolbarPosition = 0.5;
  bool _toolbarHidden = false;
  bool _filesOpen = false;
  bool _chatOpen = false;
  bool _statsOverlay = false;
  bool _gameHud = false;
  double _filesHeight = 320;
  double _chatWidth = 320;
  bool _pendingBlockLocalInput = false;
  bool _restartRequested = false;
  String? _recordingFolder;

  /// This session was opened as the result of swapping who controls whom, and
  /// the note that says so has not been shown yet.
  bool swapNotePending = false;

  /// The suggestion to turn game mode on was put up (or is up) in this
  /// connection; it is made once, however it ended.
  bool gameSuggestionDone = false;

  /// The tip about locking the pointer was told once in this session.
  bool gameLockTipShown = false;

  /// Reasons the user was already told about when the pointer first entered
  /// the picture, so that is said once per reason and session. A reason that
  /// has several causes (the other computer cannot apply input) is told once
  /// per cause: the key is `reason` or `reason:cause`.
  final Set<String> inputHintsShown = {};

  VideoScaleMode get scaleMode => _scaleMode;
  set scaleMode(VideoScaleMode v) => _set(() => _scaleMode = v, _scaleMode != v);

  /// Draw the remote cursor in the picture. Off, the user's own pointer stays
  /// visible over the picture.
  bool get showRemoteCursor => _showRemoteCursor;
  set showRemoteCursor(bool v) => _set(() => _showRemoteCursor = v, _showRemoteCursor != v);

  /// Left and right mouse buttons are exchanged for this session.
  bool get swapMouseButtons => _swapMouseButtons;
  set swapMouseButtons(bool v) => _set(() => _swapMouseButtons = v, _swapMouseButtons != v);

  /// Which computer's input method composes the text typed on the picture. The
  /// session holds the mode too; this copy is what the picture follows, and it
  /// is set once the session has taken the change.
  InputMethodMode get inputMethodMode => _inputMethodMode;
  set inputMethodMode(InputMethodMode v) => _set(() => _inputMethodMode = v, _inputMethodMode != v);

  /// The toolbar stays on screen instead of tucking away. Remembered for the
  /// device on the other side, so every session with it starts that way.
  bool get toolbarPinned => _toolbarPinned;
  set toolbarPinned(bool v) => _set(() {
    _toolbarPinned = v;
    _rememberToolbar();
  }, _toolbarPinned != v);

  /// The toolbar is put away: only its handle shows, and the toolbar is not
  /// brought out at the start of a session. Resting on the handle still shows
  /// it for a while; a click on the handle takes it out of this state.
  /// Remembered for the device on the other side, like [toolbarPinned].
  bool get toolbarCollapsed => _toolbarCollapsed;
  set toolbarCollapsed(bool v) => _set(() {
    _toolbarCollapsed = v;
    _rememberToolbar();
  }, _toolbarCollapsed != v);

  /// Where the toolbar sits along the top edge, from 0 (at the left) to 1 (at
  /// the right). Remembered for every session.
  double get toolbarPosition => _toolbarPosition;
  set toolbarPosition(double v) {
    final next = v.clamp(0.0, 1.0);
    _set(() {
      _toolbarPosition = next;
      _remember((s) => s.copyWith(toolbarPosition: next));
    }, _toolbarPosition != next);
  }

  /// The toolbar and its handle are not shown at all, until it is asked for by
  /// the shortcut or the tab's menu. Only this session is hidden.
  bool get toolbarHidden => _toolbarHidden;
  set toolbarHidden(bool v) => _set(() => _toolbarHidden = v, _toolbarHidden != v);

  /// Takes the toolbar choices that are saved now, for when another session
  /// changed them: the place from the settings, the pin and the collapsing from
  /// what was remembered for this device.
  void adoptToolbarSettings() {
    final position = settingsOrNull?.value.toolbarPosition ?? _toolbarPosition;
    final choice = ToolbarMemory.instance?.of(_peerId);
    final pinned = choice?.pinned ?? _toolbarPinned;
    final collapsed = choice?.collapsed ?? _toolbarCollapsed;
    _set(
      () {
        _toolbarPinned = pinned;
        _toolbarCollapsed = collapsed;
        _toolbarPosition = position;
      },
      _toolbarPinned != pinned || _toolbarCollapsed != collapsed || _toolbarPosition != position,
    );
  }

  bool get filesOpen => _filesOpen;
  set filesOpen(bool v) => _set(() => _filesOpen = v, _filesOpen != v);

  bool get chatOpen => _chatOpen;
  set chatOpen(bool v) => _set(() => _chatOpen = v, _chatOpen != v);

  /// Show the small statistics overlay in a corner of the picture.
  bool get statsOverlay => _statsOverlay;
  set statsOverlay(bool v) => _set(() => _statsOverlay = v, _statsOverlay != v);

  /// Show the small performance overlay (frame rate, latency, bitrate) in a
  /// corner of the picture. It only shows while game mode is on, and starts off.
  bool get gameHud => _gameHud;
  set gameHud(bool v) => _set(() => _gameHud = v, _gameHud != v);

  double get filesHeight => _filesHeight;
  set filesHeight(double v) => _set(() => _filesHeight = v, _filesHeight != v);

  double get chatWidth => _chatWidth;
  set chatWidth(double v) => _set(() => _chatWidth = v, _chatWidth != v);

  /// The "also lock the other computer's keyboard and mouse" choice made while
  /// privacy mode is off, used the next time it is switched on. Once privacy
  /// mode runs, the core's `privacyBlocksInput` is the truth.
  bool get pendingBlockLocalInput => _pendingBlockLocalInput;
  set pendingBlockLocalInput(bool v) =>
      _set(() => _pendingBlockLocalInput = v, _pendingBlockLocalInput != v);

  /// A restart with automatic reconnection was asked for and not finished,
  /// so a timeout means the other computer never came back.
  bool get restartRequested => _restartRequested;
  set restartRequested(bool v) => _set(() => _restartRequested = v, _restartRequested != v);

  /// Folder of the latest recording, offered again next time.
  String? get recordingFolder => _recordingFolder;
  set recordingFolder(String? v) => _set(() => _recordingFolder = v, _recordingFolder != v);

  void _rememberToolbar() => ToolbarMemory.instance?.remember(
    _peerId,
    ToolbarChoice(pinned: _toolbarPinned, collapsed: _toolbarCollapsed),
  );

  /// Writes one change into the saved settings, where there are any.
  void _remember(AppSettings Function(AppSettings current) change) {
    // A preference that cannot be saved is lost on restart and nothing else.
    unawaited(settingsOrNull?.update(change).catchError((Object _) {}));
  }

  void _set(VoidCallback apply, bool changed) {
    if (!changed) return;
    apply();
    notifyListeners();
  }
}
