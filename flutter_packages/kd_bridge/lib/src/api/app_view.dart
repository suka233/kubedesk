import 'package:flutter/foundation.dart';

import 'client.dart';
import 'display.dart';
import 'session.dart';
import 'workspace.dart';

/// The screen that shows one application of the other computer.
@immutable
class AppViewDisplay {
  const AppViewDisplay({
    required this.id,
    required this.width,
    required this.height,
    required this.hiDpi,
    required this.appName,
    this.seamless = false,
  });

  /// Display ID inside the session. It changes when the other computer has to
  /// rebuild the screen, so a caller always goes by the latest one.
  final int id;
  final int width;
  final int height;
  final bool hiDpi;
  final String appName;

  /// The other computer shows each window of the application as a stream of its
  /// own (see [AppViewWindowsAccess]), and this screen is only the stage they
  /// stand on. False where it fell back to one screen that shows the application.
  final bool seamless;

  @override
  bool operator ==(Object other) =>
      other is AppViewDisplay &&
      other.id == id &&
      other.width == width &&
      other.height == height &&
      other.hiDpi == hiDpi &&
      other.appName == appName &&
      other.seamless == seamless;

  @override
  int get hashCode => Object.hash(id, width, height, hiDpi, appName, seamless);
}

/// Whether Ctrl is sent as Command for the application on the screen.
@immutable
class AppViewKeyMapping {
  const AppViewKeyMapping({
    required this.applies,
    required this.enabled,
    required this.defaultEnabled,
  });

  /// The mapping can matter at all: the controller is not a Mac and the other
  /// computer is one.
  final bool applies;

  /// Whether it is on now.
  final bool enabled;

  /// What the other computer picks for this application on its own.
  final bool defaultEnabled;

  @override
  bool operator ==(Object other) =>
      other is AppViewKeyMapping &&
      other.applies == applies &&
      other.enabled == enabled &&
      other.defaultEnabled == defaultEnabled;

  @override
  int get hashCode => Object.hash(applies, enabled, defaultEnabled);
}

/// What the other computer wants the person at the controller to know about.
enum AppViewNoticeKind {
  /// A click landed on something that does not belong to the application, and
  /// was not sent.
  inputBlocked,

  /// Another application came to the front, so keys are not sent.
  foregroundChanged,

  /// A window of the system (a permission or password box) is up where the
  /// application's picture cannot show it.
  systemWindow,
}

/// One reminder from the other computer. A newer one has a greater [seq].
@immutable
class AppViewNotice {
  const AppViewNotice({required this.kind, required this.seq, this.appName, this.owner});

  final AppViewNoticeKind kind;

  /// Increases with every reminder of the screen, which is how a repeat of the
  /// same state is told from the same one delivered twice.
  final int seq;

  /// The application this screen shows, where the other computer named it. It is
  /// the same for every reminder of the screen, so it says nothing about what
  /// caused one.
  final String? appName;

  /// Who the reminder is about: the owner of the window that took the click or the
  /// system dialog, or the application that came to the front. Null or empty where
  /// the other computer did not know.
  final String? owner;

  /// What to call the one the reminder is about: [owner], and null where there is
  /// none (a caller then says it without a name). The application of the screen is
  /// never the answer: the reminder is about something else than it.
  String? get subject => (owner?.isNotEmpty ?? false) ? owner : null;

  @override
  bool operator ==(Object other) =>
      other is AppViewNotice &&
      other.kind == kind &&
      other.seq == seq &&
      other.appName == appName &&
      other.owner == owner;

  @override
  int get hashCode => Object.hash(kind, seq, appName, owner);
}

/// Why an application's screen ended.
enum AppViewEndReason {
  /// This controller asked for it.
  requested,

  /// Another participant took it over.
  takenOver,

  /// The application quit.
  appExited,

  /// The person at the other computer ended it, or revoked a permission.
  hostEnded,

  /// The connection went away.
  disconnected,

  /// It could not go on.
  failed,
}

/// What the other computer says about showing one application.
@immutable
class AppViewState {
  const AppViewState({
    this.supported = false,
    this.windowsSupported = false,
    this.available = false,
    this.display,
    this.unavailableCode,
    this.failureCode,
    this.occupantParticipantId,
    this.takenOverByParticipantId,
    this.endReason,
    this.keyMapping,
    this.notice,
  });

  /// The other computer can do it.
  final bool supported;

  /// Both computers can also show each window of the application as a window of
  /// its own ([AppViewDisplay.seamless]), not only the application on one screen.
  final bool windowsSupported;

  /// It can be started now.
  final bool available;

  /// The screen, while one is up for this session.
  final AppViewDisplay? display;

  /// Why it cannot be started (an `app_view_*` error code), if the other
  /// computer said.
  final String? unavailableCode;

  /// Why the last request did not work (an `app_view_*` error code).
  final String? failureCode;

  /// The participant that has the application screen, where it is not this one.
  final int? occupantParticipantId;

  /// Who took this session's screen over.
  final int? takenOverByParticipantId;

  /// Why the last screen ended; null while one is up or none was.
  final AppViewEndReason? endReason;

  /// The state of the key mapping for the application on the screen.
  final AppViewKeyMapping? keyMapping;

  /// The newest reminder, null where there is none.
  final AppViewNotice? notice;

  bool get active => display != null;
}

/// Showing a single application of the other computer on a screen of its own.
abstract interface class AppViewAccess {
  AppViewState get appViewState;
  Stream<AppViewState> get appViewChanges;

  /// The applications that can be opened, running ones included. The IDs are
  /// local to this session.
  Future<List<WorkspaceApp>> listAppViewApps();

  /// Opens [appId] on a new screen of this size, and returns the screen. With
  /// [seamless] the other computer is asked to show each window of the app as a
  /// stream of its own where it can; [AppViewDisplay.seamless] tells what it did.
  Future<AppViewDisplay> startAppView(int appId, MatchWindowSize size, {bool seamless = false});

  /// The same, ending the screen another participant has first.
  Future<AppViewDisplay> takeOverAppView(int appId, MatchWindowSize size, {bool seamless = false});

  /// Gives the screen another size. The returned ID is the one to use from now
  /// on: it differs where the other computer had to rebuild the screen.
  Future<AppViewDisplay> resizeAppView(MatchWindowSize size);
  Future<void> endAppView();

  /// Tells the other computer which display the person is at, so that keys go to
  /// the application of that display: an application screen, or null where no
  /// window of the session is in front.
  Future<void> focusAppViewDisplay(int? displayId);

  /// Turns the key mapping of the application on the screen on or off, and
  /// returns what it is now.
  Future<AppViewKeyMapping?> setAppViewKeyMapping(bool enabled);
}

extension RemoteSessionAppView on RemoteSession {
  AppViewAccess? get appViewAccess => switch (this) {
    final AppViewAccess access => access,
    _ => null,
  };
}

/// Ends the application screen of an incoming session from the local host panel.
abstract interface class HostAppViewAccess {
  Future<void> endHostAppView(String sessionId);
}

extension KubeDeskHostAppView on KubeDeskClient {
  HostAppViewAccess? get hostAppViewAccess => switch (this) {
    final HostAppViewAccess access => access,
    _ => null,
  };
}
