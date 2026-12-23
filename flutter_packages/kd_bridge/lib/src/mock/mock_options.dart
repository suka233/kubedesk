import '../api/app_view.dart';
import '../api/app_view_windows.dart';
import '../api/channels.dart';
import '../api/host_platform.dart';
import '../api/models.dart';
import '../api/windows_install.dart';
import '../api/workspace.dart';
import 'mock_demo.dart';

/// Result simulated when the app requests Windows elevation and installation.
enum MockInstallOutcome {
  success,
  failure,
  cancelled,
  elevationTimeout,
  setupTimeout,
}

/// Windows host behavior during a mock administrator mode request.
enum MockElevationOutcome {
  unavailable,
  granted,
  rejected,
  uacCancelled,
  uacTimeout,
  failed,
  alreadyAdministrator,
}

/// How the simulated host answers requests to show one application.
class MockAppViewOptions {
  const MockAppViewOptions({
    this.supported = true,
    this.apps,
    this.occupantName,
    this.occupantHoldsControl = false,
    this.failureCode,
    this.focusSupported = true,
    this.keyMappingApplies = true,
    this.keyMappingDefault = true,
    this.windowsSupported = true,
    this.quitApplicationSupported = true,
    this.windowChoices,
    this.multiSupported = false,
    this.initialWindows,
    this.nativeTitleBarPx = 0,
    this.windowFontFamily,
    this.chinese = false,
    this.windowCornerRadiusPoints = 16,
    this.windowsDark = false,
  });

  /// Omits the capability, as an older host does.
  final bool supported;

  /// The application catalog; a few well-known applications where null.
  final List<WorkspaceApp>? apps;

  /// Adds a named collaborator who already has the application screen.
  final String? occupantName;

  /// Gives the named occupant control instead of the viewer.
  final bool occupantHoldsControl;

  /// Stable `app_view_*` error code that makes every request fail, or that
  /// the host reports as the reason it cannot start (where it is a permission).
  final String? failureCode;

  /// Whether the host takes the focus report and the key mapping switch (a
  /// host without them answers that the request is not valid).
  final bool focusSupported;

  /// Whether Ctrl is sent as Command on the host for this controller.
  final bool keyMappingApplies;

  /// What the host picks for the key mapping on its own.
  final bool keyMappingDefault;

  /// Whether the host can show each window of the application as a window of its
  /// own, as a host of this version does; off, it only has the one screen.
  final bool windowsSupported;

  /// Whether a view can ask the simulated application to quit.
  final bool quitApplicationSupported;

  /// The windows of each application by its catalog ID, front window first. Null
  /// simulates a host that cannot list them, and shows no applications to phones.
  final Map<int, List<AppViewWindowChoice>>? windowChoices;

  /// Simulates a host that can open several application views on the connection.
  final bool multiSupported;

  /// The windows the host reports when the application is started as windows of
  /// its own. Null: one window of a common size. An empty list: none; a test then
  /// sends its own with `MockRemoteSession.simulateAppViewWindows`.
  final List<AppViewWindow>? initialWindows;

  /// How tall the system title bar of the windows is, in physical pixels, for
  /// `probeAppViewDrag`: a press above this line is on it. Zero: the windows draw
  /// their own title bar, which the host cannot tell from the rest.
  final int nativeTitleBarPx;

  /// The font the pictures of the windows are drawn in; the default one where null.
  final String? windowFontFamily;

  /// The pictures of the windows are drawn in Chinese.
  final bool chinese;

  /// The radius of the corners the simulated windows really have, in points. The
  /// host reports none, so what is outside them in a picture is black, as in a
  /// capture of a real window.
  final double windowCornerRadiusPoints;

  /// The simulated windows are drawn in the dark appearance.
  final bool windowsDark;
}

/// Tuning knobs of the mock implementation.
class MockOptions {
  const MockOptions({
    this.stepDelay = const Duration(milliseconds: 600),
    this.frameRate = 30,
    this.animate = true,
    this.platform = DevicePlatform.macos,
    this.initialSettings = const AppSettings(),
    this.selfSignedTls = false,
    this.holdTransfers = false,
    this.autoApproveGuests = true,
    this.initialAccount = 'alex',
    this.windowsInstalled = false,
    this.windowsInstallAvailable = true,
    this.windowsInstallOutcome = MockInstallOutcome.success,
    this.windowsPortableElevation = false,
    this.elevationOutcome = MockElevationOutcome.unavailable,
    this.windowsSessionSelection = false,
    this.remotePortStatus = RemotePortStatus.open,
    this.workspaceSupported = true,
    this.workspaceClipboardWrite = true,
    this.workspaceVirtualDisplay = false,
    this.multiDisplay = true,
    this.videoCodecSwitch = true,
    this.remoteVirtualDisplays = true,
    this.matchWindowSupported = true,
    this.matchWindowMultiDisplay = true,
    this.matchWindowTakeoverSupported = true,
    this.matchWindowOccupantName,
    this.matchWindowOccupantHoldsControl = false,
    this.matchWindowFailureCode,
    this.appView = const MockAppViewOptions(),
    this.workspaceVirtualDisplayFails = false,
    this.windowsInstallFailureReason = InstallFailureReason.filesInUse,
    this.cursorFollow = false,
    this.remoteCursorMoves = false,
    this.directRoute = DirectRoute.lan,
    this.defaultServer = '',
    this.hostPlatformSupport = const HostPlatformSupport.supported(),
    this.demoData,
  });

  /// Settings for widget and unit tests: every delay is zero and nothing runs
  /// on a timer, so tests never end with pending timers.
  ///
  /// With [holdTransfers] set, file transfers stay in `running` until
  /// `MockFileTransfer.debugAdvance` is called; otherwise they run to
  /// completion (or to the next conflict) on microtasks.
  const MockOptions.test({
    this.platform = DevicePlatform.macos,
    this.initialSettings = const AppSettings(),
    this.selfSignedTls = false,
    this.holdTransfers = false,
    this.autoApproveGuests = false,
    this.initialAccount = 'alex',
    this.windowsInstalled = false,
    this.windowsInstallAvailable = true,
    this.windowsInstallOutcome = MockInstallOutcome.success,
    this.windowsPortableElevation = false,
    this.elevationOutcome = MockElevationOutcome.unavailable,
    this.windowsSessionSelection = false,
    this.remotePortStatus = RemotePortStatus.open,
    this.workspaceSupported = true,
    this.workspaceClipboardWrite = true,
    this.workspaceVirtualDisplay = false,
    this.multiDisplay = true,
    this.videoCodecSwitch = true,
    this.remoteVirtualDisplays = false,
    this.matchWindowSupported = true,
    this.matchWindowMultiDisplay = true,
    this.matchWindowTakeoverSupported = true,
    this.matchWindowOccupantName,
    this.matchWindowOccupantHoldsControl = false,
    this.matchWindowFailureCode,
    this.appView = const MockAppViewOptions(),
    this.workspaceVirtualDisplayFails = false,
    this.windowsInstallFailureReason = InstallFailureReason.filesInUse,
    this.cursorFollow = false,
    this.directRoute = DirectRoute.lan,
    this.defaultServer = '',
    this.hostPlatformSupport = const HostPlatformSupport.supported(),
  }) : stepDelay = Duration.zero,
       frameRate = 30,
       animate = false,
       remoteCursorMoves = false,
       demoData = null;

  /// Uses the shared fictional devices and accounts. The capture clock is
  /// supplied by the caller, or stays at the demo epoch if omitted.
  /// [rasterScale] increases frame image resolution in each axis while remote
  /// display sizes and input coordinates stay in their original pixels.
  /// [appView] says how the pretend host answers requests to show one application.
  MockOptions.demo({
    bool chinese = false,
    bool dark = false,
    DevicePlatform platform = DevicePlatform.macos,
    Duration Function()? elapsed,
    String? fontFamily,
    Duration stepDelay = const Duration(milliseconds: 160),
    bool holdTransfers = false,
    bool remoteVirtualDisplays = false,
    bool multiDisplay = true,
    bool matchWindowMultiDisplay = true,
    int rasterScale = 1,
    MockAppViewOptions appView = const MockAppViewOptions(),
  }) : this(
         holdTransfers: holdTransfers,
         remoteVirtualDisplays: remoteVirtualDisplays,
         multiDisplay: multiDisplay,
         matchWindowMultiDisplay: matchWindowMultiDisplay,
         appView: appView,
         demoData: MockDemo(
           chinese: chinese,
           elapsed: elapsed,
           fontFamily: fontFamily,
           rasterScale: rasterScale,
         ),
         initialSettings: AppSettings(
           serverAddress: 'https://${MockDemo.serverHost}',
           language: chinese ? LanguageSetting.zh : LanguageSetting.en,
           theme: dark ? ThemeSetting.dark : ThemeSetting.light,
         ),
         initialAccount: MockDemo.mia.username,
         platform: platform,
         stepDelay: stepDelay,
         animate: false,
       );

  /// Localized fixture, when a public demo is selected.
  final MockDemo? demoData;

  /// Current mock wall time.
  DateTime now() => switch (demoData) {
    final demo? => MockDemo.wallEpoch.add(demo.elapsed?.call() ?? Duration.zero),
    null => DateTime.now(),
  };

  /// Base delay of one connection or server step.
  final Duration stepDelay;

  /// Frames per second of the fake desktop while somebody watches it.
  final int frameRate;

  /// Whether timers (frames, statistics, transfers, auto replies, expiry) run.
  final bool animate;

  /// Address class of the default direct demo sessions.
  final DirectRoute directRoute;

  /// The server address the simulated build ships with; empty for a build
  /// without one. The mock client reports it as the default server while the
  /// saved server address is the same.
  final String defaultServer;

  /// Hosting support the mock client reports, for Linux session states.
  final HostPlatformSupport hostPlatformSupport;

  /// Simulates a session with negotiated cursor echo suppression.
  final bool cursorFollow;

  /// Lets the remote user move the mouse periodically in animated sessions.
  final bool remoteCursorMoves;

  /// Operating system the local machine pretends to be.
  final DevicePlatform platform;

  /// Settings returned by `loadSettings` before anything was saved. The
  /// default has no server address, which makes the first-run flow show.
  final AppSettings initialSettings;

  /// Whether mock HTTPS discovery uses a certificate bound to the server key.
  final bool selfSignedTls;

  /// See [MockOptions.test].
  final bool holdTransfers;

  /// Whether the pretend receiving host accepts every guest link. Off, the
  /// host declines until `MockClientAssistance.guestApproval` is set.
  final bool autoApproveGuests;

  /// User name of the mock account that is signed in at start, or null for
  /// none (see `MockAccounts`).
  final String? initialAccount;

  /// Whether a stopped Windows service is available to the mock client.
  final bool windowsInstalled;

  /// Whether the mock is running from a launcher that can install the app.
  final bool windowsInstallAvailable;

  /// The outcome of the next mock installation or removal.
  final MockInstallOutcome windowsInstallOutcome;

  /// Enables simultaneous subscriptions in the fake desktop viewer.
  final bool multiDisplay;

  /// Whether the simulated host supports switching codecs during a session.
  final bool videoCodecSwitch;

  /// Allows display creation and window matching on the mock Mac peer.
  /// Enabled in the demo and off by default in test options.
  final bool remoteVirtualDisplays;

  /// Omits the window matching capability when simulating an older host.
  final bool matchWindowSupported;

  /// Allows simultaneous display subscriptions while matching a window.
  final bool matchWindowMultiDisplay;

  /// Whether the host supports taking over a match.
  final bool matchWindowTakeoverSupported;

  /// Adds a named collaborator who already owns the match when the viewer connects.
  final String? matchWindowOccupantName;

  /// Gives the named occupant control instead of the viewer.
  final bool matchWindowOccupantHoldsControl;

  /// Stable error code returned by mock start and resize requests.
  final String? matchWindowFailureCode;

  /// How the host answers requests to show one application.
  final MockAppViewOptions appView;

  /// Makes the local Windows mock advertise the portable host APIs.
  final bool windowsPortableElevation;

  /// Scripts requests to Windows peers and UAC after locally allowed requests.
  final MockElevationOutcome elevationOutcome;

  /// Gives a Windows peer an authenticated console and RDP session inventory.
  final bool windowsSessionSelection;

  /// What a session answers when a port of the other computer is tried.
  final RemotePortStatus remotePortStatus;

  /// Whether the simulated host advertises a window workspace.
  final bool workspaceSupported;

  /// Whether the simulated controller has the clipboard-write grant.
  final bool workspaceClipboardWrite;

  /// Enables the simulated host's experimental virtual display capability.
  final bool workspaceVirtualDisplay;

  /// Simulates a failure to activate the virtual display.
  final bool workspaceVirtualDisplayFails;

  /// Cause reported when [windowsInstallOutcome] is [MockInstallOutcome.failure].
  final String windowsInstallFailureReason;
}

/// Waits for [d]. A zero duration only yields to the microtask queue, so code
/// using it never leaves a timer behind.
Future<void> mockWait(Duration d) =>
    d == Duration.zero ? Future<void>.value() : Future<void>.delayed(d);
