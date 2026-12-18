import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

import 'remote_app_demo.dart' show DemoIconKind, kDemoFont, paintDemoIcon;

// The fictional devices of the cast scene: a Windows laptop that shows a slide deck, a
// big screen in a meeting room that receives, and what goes between them. The deck is
// drawn here once, as vector paths, and used twice: as a window of the laptop's desktop
// and as the pictures the cast sends, so that the two agree at any zoom of the camera.
// The cast interfaces are the demonstration's own (the shared mock cannot take a code
// that its receiver shows, nor give the two sides different devices).

/// Everything the scene writes, in the language of the recording.
class CastWords {
  const CastWords._(this.zh);

  static const chinese = CastWords._(true);
  static const english = CastWords._(false);

  final bool zh;

  String _t(String zhText, String enText) => zh ? zhText : enText;

  // The devices.
  String get laptopName => _t('我的笔记本', 'My Laptop');
  String get screenName => _t('会议室大屏', 'Meeting Room Display');
  String get tabletName => _t('客厅平板', 'Living Room Tablet');
  String get macName => _t('书房的 Mac', 'Study Mac');

  // What can be cast.
  String get displaySource => _t('主显示器', 'Main display');
  String get slidesWindow => _t('季度回顾', 'Quarterly Review');
  String get notesWindow => _t('会议纪要', 'Meeting notes');

  // The deck.
  String get deckTitle => _t('季度回顾', 'Quarterly Review');
  String get deckSub => _t('第三季度 · 产品与增长', 'Q3 · Product and growth');
  String get deckTag => _t('2026 年 11 月', 'November 2026');
  String get chartTitle => _t('用户增长', 'User growth');
  String get chartBadge => _t('同比 +38%', '+38% year on year');
  List<String> get quarters => const ['Q1', 'Q2', 'Q3', 'Q4'];
  List<(String, String)> get stats => zh
      ? const [('12.4 万', '新增用户'), ('82%', '次月留存'), ('4.7', '满意度')]
      : const [('124K', 'New users'), ('82%', 'Retention'), ('4.7', 'Satisfaction')];
  String get appLabel => _t('演示文稿', 'Slides');

  // The stage.
  String get laptopTitle => _t('你的 Windows 笔记本', 'Your Windows laptop');
  String get laptopRole => _t('发送端', 'Sender');
  String get screenTitle => _t('会议室的 Mac 大屏', 'Meeting-room Mac screen');
  String get screenRole => _t('接收端', 'Receiver');
  String get linkLine1 => _t('同一局域网', 'Same network');
  String get linkLine2 => _t('无需登录', 'No sign-in');
  String get sayReceive =>
      _t('大屏上打开「接收投屏」，出现 6 位投屏码', 'Receive casts is on: the screen shows a 6-digit code');
  String get sayPick => _t('在「附近设备」里选中它，输入投屏码', 'Pick it under Nearby devices and enter the code');
  String get sayLive => _t('大屏自动全屏，显示你选的窗口', 'The screen goes full screen with your window');
  String get sayFlip => _t('翻一页，大屏同步翻页', 'Turn a page and the screen follows');
  String get caption => _t('输个码，就投到旁边的屏幕上', 'Enter a code. Show it on the screen beside you.');
  String get clockDate => _t('2026/11/24', '11/24/2026');
}

// ---------------------------------------------------------------------------------
// The deck

/// The window of the slide app, in logical pixels: 16:9, so that the picture of it fills a
/// 16:9 screen.
const kSlideWindow = Size(768, 432);

/// The pixels of the cast's picture per logical pixel of the window.
const kSlidePicture = 2.5;

/// The height of the title bar of the window.
const kSlideBar = 28.0;

final _texts = <String, TextPainter>{};

TextPainter _painter(String text, double size, Color color, FontWeight weight, double? maxWidth) =>
    _texts.putIfAbsent('$text|$size|${color.toARGB32()}|${weight.value}|$maxWidth', () {
      return TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontFamily: kDemoFont,
            fontSize: size,
            color: color,
            fontWeight: weight,
            height: 1.15,
            decoration: TextDecoration.none,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: maxWidth ?? double.infinity);
    });

/// Writes [text] with its left edge at [at], centred vertically on it (or with its middle
/// at [at] with [center]).
void writeText(
  Canvas canvas,
  String text,
  Offset at, {
  required double size,
  required Color color,
  FontWeight weight = FontWeight.w400,
  double? maxWidth,
  bool center = false,
  bool right = false,
}) {
  final painter = _painter(text, size, color, weight, maxWidth);
  var dx = at.dx;
  if (center) dx -= painter.width / 2;
  if (right) dx -= painter.width;
  painter.paint(canvas, Offset(dx, at.dy - painter.height / 2));
}

double textWidth(String text, double size, FontWeight weight) =>
    _painter(text, size, Colors.black, weight, null).width;

const _ink = Color(0xFF12214A);
const _teal = Color(0xFF35E8C4);
const _blue = Color(0xFF6A7DFF);
const _violet = Color(0xFF9A7DFF);

/// Draws the slide window at the origin, at its own size. [position] is the page that shows:
/// 0 is the title slide, 1 the chart, and in between one pushes the other out.
void paintSlideWindow(Canvas canvas, CastWords words, double position) {
  final shape = RRect.fromRectAndRadius(Offset.zero & kSlideWindow, const Radius.circular(10));
  canvas
    ..save()
    ..clipRRect(shape, doAntiAlias: true)
    ..drawRect(Offset.zero & kSlideWindow, Paint()..color = Colors.white);
  // The title bar: the app's tile, the name of the deck, and three plain controls.
  const bar = Rect.fromLTWH(0, 0, 768, kSlideBar);
  canvas
    ..drawRect(bar, Paint()..color = const Color(0xFFF1F3F8))
    ..drawRect(
      const Rect.fromLTWH(0, kSlideBar - 1, 768, 1),
      Paint()..color = const Color(0xFFD9DDE8),
    );
  paintDemoIcon(
    canvas,
    const Rect.fromLTWH(10, 6, 16, 16),
    DemoIconKind.other,
    tint: const Color(0xFFF08A6B),
  );
  writeText(
    canvas,
    '${words.deckTitle} — ${words.appLabel}',
    const Offset(384, kSlideBar / 2),
    size: 12.5,
    color: const Color(0xFF4A5470),
    weight: FontWeight.w500,
    center: true,
  );
  final control = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.3
    ..strokeCap = StrokeCap.round
    ..color = const Color(0xFF6B7490);
  canvas
    ..drawLine(const Offset(708, 14), const Offset(718, 14), control)
    ..drawRect(const Rect.fromLTWH(728, 9, 9, 9), control)
    ..drawLine(const Offset(747, 9), const Offset(756, 18), control)
    ..drawLine(const Offset(756, 9), const Offset(747, 18), control);
  // The pages, side by side, pushed along.
  const area = Rect.fromLTWH(0, kSlideBar, 768, 404);
  canvas
    ..save()
    ..clipRect(area)
    ..translate(-position * area.width, kSlideBar);
  _titleSlide(canvas, words, area.size);
  canvas
    ..translate(area.width, 0)
    ..drawRect(
      Rect.fromLTWH(-14, 0, 14, area.height),
      Paint()
        ..shader = ui.Gradient.linear(const Offset(-14, 0), Offset.zero, const [
          Color(0x00101C3C),
          Color(0x26101C3C),
        ]),
    );
  _chartSlide(canvas, words, area.size);
  canvas.restore();
  // The dots that say which page this is.
  final active = position.clamp(0.0, 1.0);
  for (var i = 0; i < 2; i++) {
    final near = i == 0 ? 1 - active : active;
    canvas.drawCircle(
      Offset(384 + (i - 0.5) * 16, 417),
      3 + near * 1.2,
      Paint()
        ..color = Color.lerp(
          const Color(0x66808CB0),
          position < 0.5 ? const Color(0xFFFFFFFF) : _blue,
          near,
        )!,
    );
  }
  canvas.restore();
  canvas.drawRRect(
    shape.deflate(0.5),
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = const Color(0x33000000),
  );
}

void _titleSlide(Canvas canvas, CastWords words, Size size) {
  final rect = Offset.zero & size;
  canvas.drawRect(
    rect,
    Paint()
      ..shader = ui.Gradient.linear(
        rect.topLeft,
        rect.bottomRight,
        const [
          Color(0xFF0E1B45),
          Color(0xFF2A3C93),
          Color(0xFF5B49C9),
        ],
        const [0, 0.62, 1],
      ),
  );
  void glow(Offset at, double radius, Color color) => canvas.drawCircle(
    at,
    radius,
    Paint()
      ..color = color
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, radius * 0.45),
  );
  glow(const Offset(670, 90), 150, const Color(0x6635E8C4));
  glow(const Offset(130, 400), 140, const Color(0x559A7DFF));
  final ring = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2
    ..color = const Color(0x33FFFFFF);
  canvas
    ..drawCircle(const Offset(650, 230), 120, ring)
    ..drawCircle(const Offset(650, 230), 80, ring)
    ..drawCircle(const Offset(650, 230), 40, ring..color = const Color(0x55FFFFFF))
    ..drawCircle(const Offset(650, 230), 10, Paint()..color = _teal);
  canvas.drawRRect(
    RRect.fromRectAndRadius(const Rect.fromLTWH(56, 128, 44, 6), const Radius.circular(3)),
    Paint()..color = _teal,
  );
  writeText(
    canvas,
    words.deckTitle,
    const Offset(56, 186),
    size: words.zh ? 58 : 48,
    color: Colors.white,
    weight: FontWeight.w700,
    maxWidth: 520,
  );
  writeText(
    canvas,
    words.deckSub,
    const Offset(56, 244),
    size: 21,
    color: const Color(0xE6FFFFFF),
    weight: FontWeight.w500,
    maxWidth: 520,
  );
  writeText(
    canvas,
    words.deckTag,
    const Offset(56, 356),
    size: 14,
    color: const Color(0x99FFFFFF),
    weight: FontWeight.w500,
  );
}

void _chartSlide(Canvas canvas, CastWords words, Size size) {
  canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFFF7F8FC));
  writeText(
    canvas,
    words.chartTitle,
    const Offset(44, 52),
    size: 32,
    color: _ink,
    weight: FontWeight.w700,
  );
  final badgeWidth = textWidth(words.chartBadge, 13.5, FontWeight.w600) + 22;
  final badge = RRect.fromRectAndRadius(
    Rect.fromLTWH(44 + textWidth(words.chartTitle, 32, FontWeight.w700) + 16, 40, badgeWidth, 25),
    const Radius.circular(13),
  );
  canvas.drawRRect(badge, Paint()..color = const Color(0xFFD5F8EF));
  writeText(
    canvas,
    words.chartBadge,
    badge.center,
    size: 13.5,
    color: const Color(0xFF0B6B4A),
    weight: FontWeight.w600,
    center: true,
  );
  // The chart: four bars on a baseline, the last one lit.
  const base = 340.0;
  const left = 56.0;
  const heights = [96.0, 138.0, 188.0, 252.0];
  const barWidth = 62.0;
  const gap = 34.0;
  for (var i = 1; i <= 4; i++) {
    final y = base - i * 62;
    canvas.drawLine(
      Offset(left - 10, y),
      Offset(left + 4 * barWidth + 3 * gap + 10, y),
      Paint()
        ..strokeWidth = 1
        ..color = const Color(0x1A12214A),
    );
  }
  for (var i = 0; i < 4; i++) {
    final x = left + i * (barWidth + gap);
    final bar = RRect.fromRectAndCorners(
      Rect.fromLTWH(x, base - heights[i], barWidth, heights[i]),
      topLeft: const Radius.circular(8),
      topRight: const Radius.circular(8),
    );
    canvas.drawRRect(
      bar,
      Paint()
        ..shader = i == 3
            ? ui.Gradient.linear(bar.outerRect.topCenter, bar.outerRect.bottomCenter, const [
                _teal,
                _blue,
              ])
            : null
        ..color = i == 3 ? Colors.white : const Color(0xFFC7CEEB),
    );
    writeText(
      canvas,
      words.quarters[i],
      Offset(x + barWidth / 2, base + 20),
      size: 14,
      color: i == 3 ? _ink : const Color(0xFF6B7490),
      weight: i == 3 ? FontWeight.w700 : FontWeight.w500,
      center: true,
    );
  }
  canvas.drawLine(
    const Offset(left - 14, base),
    const Offset(left + 4 * barWidth + 3 * gap + 14, base),
    Paint()
      ..strokeWidth = 1.6
      ..color = const Color(0x4412214A),
  );
  // The three figures beside it.
  for (var i = 0; i < 3; i++) {
    final (figure, label) = words.stats[i];
    final card = RRect.fromRectAndRadius(
      Rect.fromLTWH(468, 104 + i * 86.0, 256, 72),
      const Radius.circular(12),
    );
    canvas
      ..drawRRect(
        card.shift(const Offset(0, 2)),
        Paint()
          ..color = const Color(0x1412214A)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      )
      ..drawRRect(card, Paint()..color = Colors.white)
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(card.left, card.top + 14, 4, card.height - 28),
          const Radius.circular(2),
        ),
        Paint()..color = const [_teal, _blue, _violet][i],
      );
    writeText(
      canvas,
      figure,
      Offset(card.left + 24, card.top + 26),
      size: 28,
      color: _ink,
      weight: FontWeight.w700,
    );
    writeText(
      canvas,
      label,
      Offset(card.left + 24, card.top + 54),
      size: 13.5,
      color: const Color(0xFF6B7490),
      weight: FontWeight.w500,
    );
  }
}

/// The picture that the cast sends: the window at [kSlidePicture] pixels to the logical
/// pixel.
ui.Image slidePicture(CastWords words, double position) {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..scale(kSlidePicture);
  paintSlideWindow(canvas, words, position);
  final picture = recorder.endRecording();
  final image = picture.toImageSync(
    (kSlideWindow.width * kSlidePicture).round(),
    (kSlideWindow.height * kSlidePicture).round(),
  );
  picture.dispose();
  return image;
}

// ---------------------------------------------------------------------------------
// The picture the big screen receives

/// The session of the cast on the receiving side: it has one picture, the deck, and keeps it
/// back until the script says the first frame has come.
class CastDemoSession extends MockRemoteSession {
  CastDemoSession({
    required super.options,
    required this.words,
    super.sessionId = 'cast-demo',
    super.peerId = 'w23456789',
    super.peerName = '',
  }) : super(peerPlatform: DevicePlatform.windows, viewOnly: true);

  final CastWords words;
  final _controller = StreamController<ui.Image>.broadcast();
  ui.Image? _latest;
  ui.Image? _older;
  double _position = 0;
  double? _drawn;
  bool _released = false;

  /// The first frame has come.
  void showPicture() {
    _released = true;
    _draw();
  }

  /// The page the deck is on, as the sender has it now.
  set position(double value) {
    _position = value;
    if (_released) _draw();
  }

  void _draw() {
    if (_drawn != null && (_drawn! - _position).abs() < 0.002) return;
    _drawn = _position;
    final image = slidePicture(words, _position);
    _older?.dispose();
    _older = _latest;
    _latest = image;
    if (!_controller.isClosed) _controller.add(image);
  }

  @override
  ui.Image? get latestFrame => _released ? _latest : null;

  @override
  Stream<ui.Image>? get frames => _controller.stream;

  @override
  void debugRenderFrame() {}

  // The cast shows a picture of the window and no pointer of the other computer.
  @override
  Stream<RemoteCursor> get cursor => const Stream<RemoteCursor>.empty();

  @override
  RemoteCursor get currentCursor => const RemoteCursor(visible: false);

  @override
  Future<void> close() async {
    await super.close();
    unawaited(_controller.close());
  }
}

// ---------------------------------------------------------------------------------
// The two ends of the cast

/// A cast that this computer sends, as the interface has it.
class DemoSending implements CastSending {
  DemoSending(this.id, this.target, this.source, this._stop);

  @override
  final String id;
  @override
  final CastTarget target;
  @override
  final CastSource source;
  final Future<void> Function() _stop;
  final _changes = StreamController<CastSendingState>.broadcast();
  CastSendingState _current = const CastSendingState(CastSendingPhase.connecting);

  @override
  CastScreen? receiverScreen;

  @override
  CastSendingState get currentState => _current;

  @override
  Stream<CastSendingState> get state => Stream<CastSendingState>.multi((output) {
    final subscription = _changes.stream.listen(
      output.add,
      onDone: output.close,
      onError: output.addError,
    );
    output.add(_current);
    output.onCancel = subscription.cancel;
  });

  void update(CastSendingPhase phase, {String? reason}) {
    if (_current.phase == CastSendingPhase.ended) return;
    _current = CastSendingState(phase, reason: reason);
    _changes.add(_current);
    if (phase == CastSendingPhase.ended) unawaited(_changes.close());
  }

  @override
  Future<void> stop() => _current.phase == CastSendingPhase.ended ? Future.value() : _stop();
}

/// One device's side of casting: what it could cast to and what it can cast, and the code it
/// shows while it receives. The two devices of the scene are linked, so that the code typed
/// on one is checked against the code the other shows.
class DemoCast implements CastApi {
  DemoCast({
    required this.options,
    required this.words,
    this.targetList = const [],
    this.sourceList = const [],
    this.code,
    this.qrPayload,
    this.targetsAfter = const Duration(milliseconds: 650),
    this.connectFor = const Duration(milliseconds: 900),
    this.screen,
  }) : _receiver = CastReceiverState(
         receiving: code != null,
         code: code,
         qrPayload: qrPayload,
       );

  final MockOptions options;
  final CastWords words;
  final List<CastTarget> targetList;
  final List<CastSource> sourceList;

  /// The code this device shows while it receives; null when it does not receive.
  String? code;
  final String? qrPayload;

  /// How long the list of devices takes to come, and how long connecting takes.
  final Duration targetsAfter;
  final Duration connectFor;

  /// What this device's screen is, as the sender is told.
  final CastScreen? screen;

  /// The device the code is checked on.
  DemoCast? peer;

  /// The session of the cast this device receives, once it has come.
  CastDemoSession? incomingSession;

  /// Called when a cast is received.
  void Function(IncomingCast cast)? onIncoming;

  final _receivers = StreamController<CastReceiverState>.broadcast();
  final _sending = StreamController<List<CastSending>>.broadcast();
  final _active = <String, DemoSending>{};
  CastReceiverState _receiver;
  int _sequence = 0;

  @override
  CastReceiverState get currentReceiverState => _receiver;

  @override
  Stream<CastReceiverState> get receiverState => Stream<CastReceiverState>.multi((output) {
    final subscription = _receivers.stream.listen(output.add, onDone: output.close);
    output.add(_receiver);
    output.onCancel = subscription.cancel;
  });

  @override
  Stream<CastOffer> get offers => const Stream.empty();

  @override
  Future<void> setReceiving(bool on) async {}

  @override
  Future<void> setTrustedDirect(bool on) async {}

  @override
  Stream<List<CastTarget>> get targets =>
      Stream.fromFuture(Future.delayed(targetsAfter, () => targetList));

  @override
  Future<List<CastSource>> sources() async => sourceList;

  @override
  Stream<List<CastSending>> get sending => Stream<List<CastSending>>.multi((output) {
    final subscription = _sending.stream.listen(output.add, onDone: output.close);
    output.add(currentSending);
    output.onCancel = subscription.cancel;
  });

  @override
  List<CastSending> get currentSending => List.unmodifiable(_active.values);

  @override
  ClientAttempt<CastSending> startCast(CastTarget target, CastOptions options, {String? code}) {
    final id = 'demo-cast-${++_sequence}';
    final terminal = Completer<void>();
    void end(String reason) {
      final cast = _active.remove(id);
      if (cast == null) return;
      cast.update(CastSendingPhase.ended, reason: reason);
      if (!terminal.isCompleted) terminal.complete();
      _sending.add(currentSending);
      if (reason == 'local') unawaited(peer?._stopIncoming());
    }

    final cast = DemoSending(id, target, options.source, () async => end('local'));
    _active[id] = cast;
    _sending.add(currentSending);
    Future<CastSending> connect() async {
      cast.update(CastSendingPhase.connecting);
      await Future.any([Future<void>.delayed(connectFor), terminal.future]);
      if (terminal.isCompleted) throw const KdError(KdErrorCode.castRejected);
      final receiver = peer;
      if (receiver == null || code == null || code != receiver.code) {
        end(KdErrorCode.castCodeWrong);
        throw const KdError(KdErrorCode.castCodeWrong);
      }
      receiver._receive(
        fromName: words.laptopName,
        sourceName: options.source.name,
        sessionId: id,
      );
      cast.receiverScreen = receiver.screen;
      cast.update(CastSendingPhase.live);
      _sending.add(currentSending);
      return cast;
    }

    return ClientAttempt(connect(), cast.stop);
  }

  @override
  ClientAttempt<CastSending> startCastFromQr(String payload, CastOptions options) =>
      ClientAttempt(Future.error(const KdError(KdErrorCode.castUnsupported)), () async {});

  @override
  Future<void> stopSending() async {
    for (final cast in List.of(_active.values)) {
      await cast.stop();
    }
  }

  /// Takes the cast that was asked for with the right code: it is the one now, the code is
  /// used up and another takes its place.
  void _receive({required String fromName, required String sourceName, required String sessionId}) {
    final session = incomingSession = CastDemoSession(
      options: options,
      words: words,
      sessionId: sessionId,
      peerName: fromName,
    );
    code = '${math.max(100000, (int.parse(code ?? '100000') * 7 + 91183) % 999999)}';
    final incoming = IncomingCast(
      sessionId: sessionId,
      fromId: 'w23456789',
      fromName: fromName,
      sourceName: sourceName,
      controlAllowed: false,
      session: session,
    );
    _receiver = CastReceiverState(
      receiving: true,
      code: code,
      qrPayload: qrPayload,
      current: incoming,
    );
    _receivers.add(_receiver);
    onIncoming?.call(incoming);
  }

  Future<void> _stopIncoming() async {
    final session = incomingSession;
    incomingSession = null;
    if (session == null) return;
    _receiver = CastReceiverState(receiving: true, code: code, qrPayload: qrPayload);
    _receivers.add(_receiver);
    await session.close();
  }

  Future<void> dispose() async {
    await stopSending();
    await _stopIncoming();
    await Future.wait([_sending.close(), _receivers.close()]);
  }
}

/// The demo client with the cast of the scene in place of the shared mock's.
class CastDemoClient extends MockKubeDeskClient {
  CastDemoClient({required super.options, required this.demoCast});

  final DemoCast demoCast;

  @override
  CastApi get cast => demoCast;

  @override
  Future<void> dispose() async {
    await demoCast.dispose();
    await super.dispose();
  }
}

/// The devices the laptop sees: the big screen is receiving, the tablet is not, and a Mac of
/// the same person is reached through the server and is offline.
List<CastTarget> demoTargets(CastWords words) => [
  CastTarget(
    id: 'meeting-room',
    name: words.screenName,
    platform: 'macos',
    reach: CastReach.lan,
    acceptsCasts: true,
    trusted: false,
    online: true,
  ),
  CastTarget(
    id: 'living-room',
    name: words.tabletName,
    platform: 'android',
    reach: CastReach.lan,
    acceptsCasts: false,
    trusted: false,
    online: true,
  ),
  CastTarget(
    id: 'study',
    name: words.macName,
    platform: 'macos',
    reach: CastReach.server,
    acceptsCasts: false,
    trusted: true,
    online: false,
  ),
];

/// What the laptop can show: its screen, and two windows.
List<CastSource> demoSources(CastWords words) => [
  CastSource(
    kind: CastSourceKind.display,
    id: '1',
    name: words.displaySource,
    width: 2880,
    height: 1800,
  ),
  CastSource(
    kind: CastSourceKind.window,
    id: 'slides',
    name: words.slidesWindow,
    width: 1536,
    height: 864,
  ),
  CastSource(
    kind: CastSourceKind.window,
    id: 'notes',
    name: words.notesWindow,
    width: 1180,
    height: 1260,
  ),
];

/// The code the big screen shows, and the one that is typed.
const kCastCode = '507316';
