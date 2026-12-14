import 'dart:async';
import 'dart:ui' as ui;

import 'package:kd_bridge/kd_bridge.dart';

import '_seamless_harness.dart';

/// A mock Mac whose windows have no picture until the test says they do, as a real one has
/// none until the first frame of a stream is decoded; and that offers other windows of the
/// app to open, and records what it is asked to open.
class LateMac extends SeamlessMac implements SessionFramePresentation {
  LateMac({
    super.appView,
    super.peerId,
    super.peerName,
    super.titleBar,
    this.pictures = false,
    this.catalog = const AppViewWindowCatalog(),
  });

  /// The pictures of the streams come.
  bool pictures;

  /// The other windows of the app the menu of the island offers.
  AppViewWindowCatalog catalog;

  /// What was asked of the other computer to bring into the view, in order.
  final additions = <(int, AppViewWindowSelection)>[];

  /// What the app was started with, in order.
  final selections = <AppViewWindowSelection>[];

  /// A request for more windows waits for this, once it is set.
  Completer<void>? additionGate;

  /// A request for more windows fails with this, once it is set.
  KdError? additionError;

  final _frames = <int, StreamController<ui.Image>>{};
  final _presented = <int>{};
  final _presentation = StreamController<void>.broadcast();

  StreamController<ui.Image> _framesOf(int id) =>
      _frames.putIfAbsent(id, StreamController<ui.Image>.broadcast);

  @override
  ui.Image? latestFrameForDisplay(int displayId) =>
      pictures ? super.latestFrameForDisplay(displayId) : null;

  @override
  Stream<ui.Image>? framesForDisplay(int displayId) =>
      pictures ? super.framesForDisplay(displayId) : _framesOf(displayId).stream;

  /// The pictures begin: the first frame of [stream] is decoded and comes through as an image.
  void pictureComes(int stream) {
    pictures = true;
    final image = super.latestFrameForDisplay(stream);
    if (image != null) _framesOf(stream).add(image);
  }

  /// A frame of [stream], made by the test, comes through.
  void frameArrives(int stream, ui.Image image) => _framesOf(stream).add(image);

  @override
  bool? hasPresentedFrame({int? displayId}) => _presented.contains(displayId);

  @override
  Stream<void> get framePresentationChanges => _presentation.stream;

  /// The texture of [stream] presents its first frame.
  void presentFrame(int stream) {
    _presented.add(stream);
    _presentation.add(null);
  }

  @override
  AppViewState get appViewState {
    final s = super.appViewState;
    return AppViewState(
      supported: s.supported,
      windowsSupported: s.windowsSupported,
      windowChoiceSupported: true,
      quitApplicationSupported: s.quitApplicationSupported,
      multiSupported: s.multiSupported,
      views: s.views,
      windowCatalogs: {if (s.display case final display?) display.appViewId: catalog},
      available: s.available,
      display: s.display,
      unavailableCode: s.unavailableCode,
      failureCode: s.failureCode,
      occupantParticipantId: s.occupantParticipantId,
      takenOverByParticipantId: s.takenOverByParticipantId,
      endReason: s.endReason,
      keyMapping: s.keyMapping,
      notice: s.notice,
    );
  }

  @override
  Future<AppViewWindowCatalog> listAppViewChoices(int appId) async => catalog;

  @override
  Future<AppViewDisplay> startAppViewSelected(
    int appId,
    MatchWindowSize size,
    AppViewWindowSelection selection, {
    bool seamless = false,
    bool takeOver = false,
  }) {
    selections.add(selection);
    return startAppView(appId, size, seamless: seamless);
  }

  @override
  Future<void> openAppViewWindows(int appViewId, AppViewWindowSelection selection) async {
    additions.add((appViewId, selection));
    await additionGate?.future;
    final error = additionError;
    if (error != null) throw error;
  }

  @override
  Future<void> close() async {
    await super.close();
    for (final controller in _frames.values) {
      unawaited(controller.close());
    }
    unawaited(_presentation.close());
  }
}
