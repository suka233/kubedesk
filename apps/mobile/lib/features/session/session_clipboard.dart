import 'dart:async';
import 'dart:io' show Platform, Process;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';
import '../../shell/mobile_prefs.dart';

/// Something the phone says about its clipboard, as a short note on the picture.
enum ClipboardNote {
  /// What the other computer copied is on the phone's clipboard now.
  copied,
  writeFailed,

  /// The phone's clipboard went to the other computer.
  sent,
  empty,
  syncOff,
  notAllowed,

  /// The other computer copied something that cannot be synced (files).
  unsupported,
  readFailed,
  imageTooLarge,
  tooLarge,
  busy,
  sendFailed,
}

String clipboardNoteText(AppLocalizations l, ClipboardNote note) => switch (note) {
  ClipboardNote.copied => l.sessionClipCopied,
  ClipboardNote.writeFailed => l.sessionClipWriteFailed,
  ClipboardNote.sent => l.sessionClipSentNote,
  ClipboardNote.empty => l.sessionClipEmpty,
  ClipboardNote.syncOff => l.sessionClipSyncOff,
  ClipboardNote.notAllowed => l.sessionClipNotAllowedNote,
  ClipboardNote.unsupported => l.sessionClipUnsupportedNote,
  ClipboardNote.readFailed => l.sessionClipReadFailed,
  ClipboardNote.imageTooLarge => l.sessionClipImageTooLarge,
  ClipboardNote.tooLarge => l.sessionClipTooLarge,
  ClipboardNote.busy => l.sessionClipBusy,
  ClipboardNote.sendFailed => l.sessionClipSendFailed,
};

/// How long a note stays: the good news briefly, what needs reading longer.
Duration clipboardNoteDuration(ClipboardNote note) => switch (note) {
  ClipboardNote.copied || ClipboardNote.sent => const Duration(milliseconds: 1800),
  ClipboardNote.unsupported => const Duration(seconds: 5),
  _ => const Duration(seconds: 3),
};

/// The Android API level, or null elsewhere or when it cannot be read.
typedef AndroidSdkProbe = Future<int?> Function();

/// Reads the API level from the system property, which needs neither a plugin nor
/// native code of the app. Android 13 (API 33) and later show their own notice when
/// an app writes the clipboard.
Future<int?> readAndroidSdk() async {
  if (kIsWeb || !Platform.isAndroid) return null;
  try {
    final result = await Process.run('getprop', const ['ro.build.version.sdk']);
    return int.tryParse('${result.stdout}'.trim());
  } on Object {
    return null;
  }
}

/// Replaced in tests.
@visibleForTesting
AndroidSdkProbe androidSdkProbe = readAndroidSdk;

/// The phone's own clipboard for one session, when the app reads and writes it
/// ([ClipboardSync.appManaged]).
///
/// What the other computer copies is written to the system clipboard. What is on the
/// phone goes the other way only when the user is at the phone: on returning to the
/// app, with the toolbar button, and before a paste shortcut. [_synced], the last
/// item sent or received and written, keeps the phone from sending back what the
/// other side gave it.
///
/// Listens from construction on, so everything the other side copies after
/// sync is turned on arrives; [end] (the session is over) and [dispose] stop it.
///
/// Sync switches itself on once the session is up and the other side allows the
/// clipboard (see [autoStart]), unless the user switched it off for that device.
class SessionClipboard extends ChangeNotifier {
  SessionClipboard(
    this.clipboard, {
    required this.peerId,
    required this.prefs,
    required this.mayStart,
    required this.writeAllowed,
    required this.onNote,
  }) {
    if (!managed) return;
    _subs = [
      clipboard.incoming.listen((c) => unawaited(_exclusive(() => _apply(c)))),
      clipboard.events.listen(_onEvent),
      clipboard.enabledChanges.listen((_) => notifyListeners()),
    ];
    autoStart();
  }

  final ClipboardSync clipboard;

  /// The device on the other side, which the user's choice is kept for.
  final String peerId;
  final MobilePrefs prefs;

  /// The session is up and the other side allows the clipboard in some direction:
  /// the time to switch sync on by itself.
  final bool Function() mayStart;

  /// The other side lets the phone send its clipboard, and the session is up.
  final bool Function() writeAllowed;
  final void Function(ClipboardNote note) onNote;

  List<StreamSubscription<Object?>> _subs = const [];
  ClipboardContent? _synced;

  /// What the other side refused for its size when it was sent on its own.
  ClipboardContent? _tooLarge;
  bool _busy = false;
  bool _ended = false;
  bool _away = false;
  bool _active = true;

  /// Sync was switched on (or the user chose, or the device is remembered as off)
  /// already; it is not switched on again by itself in this session.
  bool _decided = false;
  Future<int?>? _sdk;
  Future<void> _tail = Future.value();

  bool get managed => clipboard.appManaged;
  bool get enabled => clipboard.enabled;

  /// Whether the phone reads its clipboard by itself on returning to the app. Only
  /// Android does: an iPhone asks the user for permission at every read, so there
  /// it is read only for the toolbar button and a paste shortcut.
  static bool get readsOnReturn => defaultTargetPlatform == TargetPlatform.android;

  /// Whether this session is the one on screen. The phone has a single clipboard, which the
  /// others leave alone. Coming back is a return to this computer: on Android, send what
  /// changed (it may come from the computer that was on screen before).
  set active(bool value) {
    if (_active == value) return;
    _active = value;
    if (value && readsOnReturn) unawaited(sendIfChanged());
  }

  /// The toolbar button is sending.
  bool get busy => _busy;

  /// Why nothing can be sent now; null when something can.
  ClipboardNote? get blocked {
    if (_ended) return ClipboardNote.sendFailed;
    if (!clipboard.enabled) return ClipboardNote.syncOff;
    if (!writeAllowed()) return ClipboardNote.notAllowed;
    return null;
  }

  /// Switches sync on when the session is up and the other side allows the
  /// clipboard, unless the user switched it off for this device. Called again when
  /// the session state or the permissions change; it acts once.
  void autoStart() {
    if (!managed || _ended || _decided || !mayStart()) return;
    _decided = true;
    if (prefs.clipboardOffFor(peerId) || clipboard.enabled) return;
    unawaited(clipboard.setEnabled(true).catchError((Object _) {}));
  }

  /// Switches sync on or off because the user asked, and remembers it for this
  /// device: off is kept, on forgets it. Throws what the session throws; nothing is
  /// remembered then.
  Future<void> setEnabled(bool on) async {
    _decided = true;
    await clipboard.setEnabled(on);
    await prefs.setClipboardOff(peerId, !on);
  }

  void _onEvent(ClipboardEvent event) {
    notifyListeners();
    if (event.direction == ClipboardDirection.received && !event.supported) {
      _note(ClipboardNote.unsupported);
    }
  }

  // Phone to computer ---------------------------------------------------------

  /// The toolbar button: sends what is on the phone, also what was sent before.
  Future<void> sendNow() async {
    if (_busy || !managed) return;
    final why = blocked;
    if (why != null) return _note(why);
    _setBusy(true);
    try {
      await _exclusive(() async {
        final ClipboardContent? content;
        try {
          content = await _readPhone();
        } on Object catch (e) {
          return _note(_readFailure(e));
        }
        if (content == null) return _note(ClipboardNote.empty);
        try {
          await clipboard.send(content);
        } on Object catch (e) {
          return _note(_sendFailure(e));
        }
        _synced = content;
        _note(ClipboardNote.sent);
      });
    } finally {
      _setBusy(false);
    }
  }

  /// Sends what is on the phone unless the other side has it already. Quiet when
  /// there is nothing to send or the other side does not allow it.
  Future<void> sendIfChanged() => _exclusive(() async {
    if (_ended || !_active || blocked != null) return;
    final ClipboardContent? content;
    try {
      content = await _readPhone();
    } on Object {
      return;
    }
    if (content == null || content == _synced || content == _tooLarge) return;
    try {
      await clipboard.send(content);
    } on Object catch (e) {
      final note = _sendFailure(e);
      // Said once; the same item is not tried again at every return to the app.
      if (note == ClipboardNote.tooLarge) _tooLarge = content;
      if (note != ClipboardNote.notAllowed) _note(note);
      return;
    }
    _synced = content;
    _note(ClipboardNote.sent);
  });

  /// Runs before a paste shortcut goes to the other computer, so that it pastes what
  /// the phone has. Gives up waiting after a few seconds; the shortcut is sent either way.
  Future<void> beforePaste() async {
    if (!managed || _ended || blocked != null) return;
    await sendIfChanged().timeout(const Duration(seconds: 3), onTimeout: () {});
  }

  /// A return from the background is a return to the phone's user: on Android, send
  /// what changed. A system dialog (inactive, then resumed again) is not a return.
  void onLifecycle(AppLifecycleState state) {
    if (!managed) return;
    switch (state) {
      case AppLifecycleState.paused || AppLifecycleState.hidden || AppLifecycleState.detached:
        _away = true;
      case AppLifecycleState.resumed:
        if (!_away) return;
        _away = false;
        if (readsOnReturn) unawaited(sendIfChanged());
      case AppLifecycleState.inactive:
        break;
    }
  }

  // Computer to phone ---------------------------------------------------------

  Future<void> _apply(ClipboardContent content) async {
    if (!_active) return;
    try {
      switch (content) {
        case ClipboardText(:final text):
          // An empty copy (rich content without a text form) must not wipe the clipboard.
          if (text.isEmpty) return;
          await Clipboard.setData(ClipboardData(text: text));
        case ClipboardPng(:final bytes):
          await SystemClipboardImages.writePng(bytes);
      }
    } on Object {
      _note(ClipboardNote.writeFailed);
      return;
    }
    _synced = content;
    if (!await _systemShowsCopy()) _note(ClipboardNote.copied);
  }

  /// Android 13 and later put up their own notice for what an app copies. Where the
  /// version cannot be read the app says it itself, rather than not at all.
  Future<bool> _systemShowsCopy() async {
    if (defaultTargetPlatform != TargetPlatform.android) return false;
    final sdk = await (_sdk ??= androidSdkProbe());
    return sdk != null && sdk >= 33;
  }

  // Helpers --------------------------------------------------------------------

  /// Text first, then an image.
  Future<ClipboardContent?> _readPhone() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (text != null && text.isNotEmpty) return ClipboardContent.text(text);
    final png = await SystemClipboardImages.readPng();
    return png == null || png.isEmpty ? null : ClipboardContent.png(png);
  }

  ClipboardNote _readFailure(Object e) => e is PlatformException && e.code == 'image_too_large'
      ? ClipboardNote.imageTooLarge
      : ClipboardNote.readFailed;

  ClipboardNote _sendFailure(Object e) => switch (e) {
    KdError(code: KdErrorCode.permissionDenied) => ClipboardNote.notAllowed,
    KdError(code: KdErrorCode.invalidArgument) => ClipboardNote.tooLarge,
    KdError(code: KdErrorCode.rateLimited) => ClipboardNote.busy,
    _ => ClipboardNote.sendFailed,
  };

  /// One clipboard job at a time, in the order they came: a write finishes before the
  /// next read, so [_synced] is the truth when a read compares with it.
  Future<T> _exclusive<T>(Future<T> Function() job) {
    final run = _tail.then((_) => job());
    _tail = run.then((_) {}, onError: (_) {});
    return run;
  }

  void _setBusy(bool value) {
    if (_busy == value || _ended) return;
    _busy = value;
    notifyListeners();
  }

  void _note(ClipboardNote note) {
    if (!_ended) onNote(note);
  }

  /// The session is over: stops listening.
  void end() {
    if (_ended) return;
    _ended = true;
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _subs = const [];
  }

  @override
  void dispose() {
    end();
    super.dispose();
  }
}
