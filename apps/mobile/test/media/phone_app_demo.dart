import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

import '../../../desktop/test/media/remote_app_demo.dart';

// What the pretend Mac of the phone scenes shows: the notes app of the demonstration, laid out
// for the screen the phone asks for, and the session that sends its pictures. The desktop and
// the small notes window are those of the desktop scenes.

const _ink = Color(0xFF2B2A26);
const _soft = Color(0xFF8D897E);
const _line = Color(0xFFE6E1D4);
const _amber = Color(0xFFF2A91E);

/// The menu bar and the title bar of the notes app, in points.
const _menuBar = 32.0;
const _titleBar = 54.0;

/// From this width on, the app shows its list and puts the two parts of the note side by side.
const _wide = 800.0;

/// The words of the note that the desktop scenes do not have.
class NoteWords {
  NoteWords(this.demo);

  final DemoWords demo;

  String get listTitle => demo.zh ? '会场清单' : 'Venue checklist';
  List<(String, bool)> get checks => demo.zh
      ? const [('投影仪和转接头', true), ('签到名单', true), ('茶歇 20 人份', false), ('指示牌', false)]
      : const [
          ('Projector and adapters', true),
          ('Guest list', true),
          ('Coffee break for 20', false),
          ('Direction signs', false),
        ];
}

/// The note as it is being written: the last line of the list, once somebody is in it.
class NoteState {
  const NoteState({this.typed = '', this.editing = false, this.caret = false});

  final String typed;
  final bool editing;
  final bool caret;

  @override
  bool operator ==(Object other) =>
      other is NoteState &&
      other.typed == typed &&
      other.editing == editing &&
      other.caret == caret;

  @override
  int get hashCode => Object.hash(typed, editing, caret);
}

final _texts = <(String, double, Color, FontWeight, double), TextPainter>{};

TextPainter _painter(
  String text,
  double size, {
  Color color = _ink,
  FontWeight weight = FontWeight.w400,
  double maxWidth = double.infinity,
}) => _texts.putIfAbsent(
  (text, size, color, weight, maxWidth),
  () => TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontFamily: kDemoFont,
        fontSize: size,
        color: color,
        fontWeight: weight,
        height: 1.15,
      ),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
    ellipsis: '…',
  )..layout(maxWidth: maxWidth),
);

/// Draws [text] centred vertically on [at], which is its left edge, or its middle with [center].
void _text(
  Canvas canvas,
  String text,
  Offset at,
  double size, {
  Color color = _ink,
  FontWeight weight = FontWeight.w400,
  double maxWidth = double.infinity,
  bool center = false,
}) {
  final painter = _painter(text, size, color: color, weight: weight, maxWidth: maxWidth);
  painter.paint(
    canvas,
    Offset(center ? at.dx - painter.width / 2 : at.dx, at.dy - painter.height / 2),
  );
}

/// The screen the Mac builds for the phone, in points: its menu bar, and the notes window that
/// fills the rest. Returns where the caret is.
Rect paintNotesScreen(Canvas canvas, Size size, NoteWords words, NoteState state) {
  final screen = Offset.zero & size;
  canvas
    ..drawRect(
      screen,
      Paint()
        ..shader = ui.Gradient.linear(screen.topLeft, screen.bottomRight, const [
          Color(0xFFFFC9A8),
          Color(0xFFB795DC),
        ]),
    )
    ..drawRect(
      Rect.fromLTWH(0, 0, size.width, _menuBar),
      Paint()..color = const Color(0x8CFFFFFF),
    )
    ..drawCircle(const Offset(22, _menuBar / 2), 6, Paint()..color = const Color(0xFF2A2230));
  final w = words.demo;
  var x = 42.0;
  for (final (i, item) in [w.notesApp, w.menuFile, w.menuEdit, w.menuView, w.menuWindow].indexed) {
    final weight = i == 0 ? FontWeight.w700 : FontWeight.w400;
    _text(canvas, item, Offset(x, _menuBar / 2), 15, weight: weight);
    x += _painter(item, 15, weight: weight).width + 18;
  }
  final clock = _painter(w.clock, 15);
  // A phone held sideways has a round corner there.
  final right = size.width >= _wide ? 48.0 : 16.0;
  clock.paint(canvas, Offset(size.width - right - clock.width, (_menuBar - clock.height) / 2));
  canvas
    ..save()
    ..translate(0, _menuBar);
  final caret = paintNotesWindow(
    canvas,
    Size(size.width, size.height - _menuBar),
    words,
    state,
  );
  canvas.restore();
  return caret.translate(0, _menuBar);
}

/// The notes window at [size], which it lays itself out for. Returns where the caret is.
Rect paintNotesWindow(Canvas canvas, Size size, NoteWords words, NoteState state) {
  final wide = size.width >= _wide;
  final side = wide ? 290.0 : 0.0;
  final w = words.demo;
  canvas
    ..save()
    ..clipRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(kDemoCorner)))
    ..drawRect(Offset.zero & size, Paint()..color = Colors.white)
    ..drawRect(
      Rect.fromLTWH(0, 0, size.width, _titleBar),
      Paint()..color = const Color(0xFFF4F1EA),
    )
    ..drawRect(Rect.fromLTWH(0, _titleBar - 1, size.width, 1), Paint()..color = _line);
  const lights = [Color(0xFFFF5F57), Color(0xFFFEBC2E), Color(0xFF28C840)];
  for (final (i, color) in lights.indexed) {
    canvas.drawCircle(Offset(24 + i * 23, _titleBar / 2), 7, Paint()..color = color);
  }
  final stroke = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.9
    ..strokeCap = StrokeCap.round
    ..color = _soft;
  // The button of the list, and the one for a new note.
  final list = Rect.fromCenter(center: const Offset(112, _titleBar / 2), width: 23, height: 18);
  final compose = Rect.fromCenter(
    center: Offset(size.width - (wide ? 76 : 34), _titleBar / 2),
    width: 21,
    height: 21,
  );
  canvas
    ..drawRRect(RRect.fromRectAndRadius(list, const Radius.circular(4)), stroke)
    ..drawLine(list.topLeft.translate(8, 0), list.bottomLeft.translate(8, 0), stroke)
    ..drawRRect(RRect.fromRectAndRadius(compose, const Radius.circular(5)), stroke)
    ..drawLine(
      compose.bottomLeft + const Offset(6, -6),
      compose.topRight + const Offset(-3, 3),
      Paint()
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round
        ..color = _amber,
    );
  _text(
    canvas,
    w.notesTitle,
    Offset(side + (size.width - side) / 2, _titleBar / 2),
    17,
    weight: FontWeight.w600,
    center: true,
  );
  if (wide) _noteList(canvas, side, size.height, w);

  // The note: its two parts one below the other, or side by side.
  final left = side + 40;
  final column = wide ? (size.width - side - 40) / 2 : size.width;
  final room = (wide ? column : size.width - left) - 40;
  _text(canvas, w.notesDate, Offset(left, _titleBar + 36), 16, color: _soft);
  _text(
    canvas,
    w.noteNames.first,
    Offset(left, _titleBar + 80),
    36,
    weight: FontWeight.w700,
    maxWidth: room,
  );
  for (final (i, line) in w.notesLines.indexed) {
    final y = _titleBar + 144 + i * 46.0;
    canvas.drawCircle(Offset(left + 5, y), 4, Paint()..color = _amber);
    _text(canvas, line, Offset(left + 26, y), 22, maxWidth: room - 26);
  }
  final checksLeft = wide ? left + column : left;
  final checksTop = wide ? _titleBar + 84 : _titleBar + 308;
  _text(
    canvas,
    words.listTitle,
    Offset(checksLeft, checksTop),
    26,
    weight: FontWeight.w700,
    maxWidth: room,
  );
  final rows = [
    ...words.checks,
    if (state.editing || state.typed.isNotEmpty) (state.typed, false),
  ];
  var caret = Rect.zero;
  for (final (i, (text, done)) in rows.indexed) {
    final y = checksTop + 54 + i * 48;
    _check(canvas, Offset(checksLeft + 12, y), done);
    _text(
      canvas,
      text,
      Offset(checksLeft + 40, y),
      22,
      color: done ? _soft : _ink,
      maxWidth: room - 40,
    );
    if (i == words.checks.length) {
      final end = text.isEmpty ? 0.0 : _painter(text, 22, maxWidth: room - 40).width;
      caret = Rect.fromLTWH(checksLeft + 42 + end, y - 15, 2.6, 30);
      if (state.editing && state.caret) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(caret, const Radius.circular(1.3)),
          Paint()..color = _amber,
        );
      }
    }
  }
  canvas.restore();
  return caret;
}

/// The list of notes in a wide window.
void _noteList(Canvas canvas, double width, double height, DemoWords w) {
  canvas
    ..drawRect(
      Rect.fromLTWH(0, _titleBar, width, height - _titleBar),
      Paint()..color = const Color(0xFFF8F6F0),
    )
    ..drawRect(
      Rect.fromLTWH(width - 1, _titleBar, 1, height - _titleBar),
      Paint()..color = _line,
    );
  _text(
    canvas,
    w.notesAll,
    const Offset(26, _titleBar + 30),
    16,
    color: _soft,
    weight: FontWeight.w600,
  );
  for (final (i, name) in w.noteNames.indexed) {
    final top = _titleBar + 54 + i * 76.0;
    if (i == 0) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(12, top, width - 24, 68),
          const Radius.circular(11),
        ),
        Paint()..color = const Color(0x33F2A91E),
      );
    }
    _text(
      canvas,
      name,
      Offset(28, top + 23),
      20,
      weight: FontWeight.w600,
      maxWidth: width - 52,
    );
    _text(canvas, w.noteDates[i], Offset(28, top + 48), 15.5, color: _soft);
  }
}

void _check(Canvas canvas, Offset center, bool done) {
  final box = RRect.fromRectAndRadius(
    Rect.fromCenter(center: center, width: 23, height: 23),
    const Radius.circular(6.5),
  );
  if (!done) {
    canvas.drawRRect(
      box.deflate(1),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = const Color(0xFFC9C3B2),
    );
    return;
  }
  canvas
    ..drawRRect(box, Paint()..color = _amber)
    ..drawPath(
      Path()
        ..moveTo(center.dx - 5.5, center.dy + 0.5)
        ..lineTo(center.dx - 1.5, center.dy + 4.5)
        ..lineTo(center.dx + 6, center.dy - 4),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = Colors.white,
    );
}

/// The people on the Mac. Whoever is disconnected leaves when the script says so.
class PhoneAppRoom extends MockSessionCollaboration {
  PhoneAppRoom({required super.viewerName}) : super(platform: CollaborationPlatform.android);

  /// The participant the phone asked the Mac to disconnect.
  int? leaving;

  @override
  Future<void> disconnectParticipant(int participantId) async => leaving = participantId;

  /// That one is gone, and with them the application they had.
  Future<void> leave() async {
    final id = leaving!;
    leaving = null;
    await super.disconnectParticipant(id);
  }
}

/// A Mac that shows its desktop to the phone, or the notes app on a screen of the phone's
/// shape. Opening the app and changing its size take as long as the script lets them.
class PhoneAppMac extends MockRemoteSession implements AppViewInputAccess {
  PhoneAppMac({
    required super.options,
    required super.peerId,
    required super.peerName,
    required super.viewerName,
    required this.desktop,
    required this.words,
  }) : super(
         sessionId: 'phone-app-demo',
         peerPlatform: DevicePlatform.macos,
         collaboration: PhoneAppRoom(viewerName: viewerName),
       ) {
    simulateUnknownCursorShape(true);
  }

  final DemoMacScene desktop;
  final NoteWords words;

  PhoneAppRoom get room => mockCollaboration as PhoneAppRoom;

  /// What is in the note, and whether somebody is in it.
  String typed = '';
  bool editing = false;

  NoteState get note => NoteState(typed: typed, editing: editing, caret: desktop.caret);

  /// Holds the application, and later its new size, until it is completed. Its first picture is
  /// there by then.
  final opening = Completer<void>();
  final resizing = Completer<void>();

  @override
  Future<AppViewDisplay> startAppView(
    int appId,
    MatchWindowSize size, {
    bool seamless = false,
  }) async {
    asked = size;
    await opening.future;
    final shown = await super.startAppView(appId, size, seamless: seamless);
    refresh();
    return shown;
  }

  @override
  Future<AppViewDisplay> resizeAppView(MatchWindowSize size, {int? appViewId}) async {
    asked = size;
    await resizing.future;
    final shown = await super.resizeAppView(size, appViewId: appViewId);
    refresh();
    return shown;
  }

  /// The size of the screen the phone asked for last.
  MatchWindowSize? asked;

  @override
  void sendText(String text) {
    super.sendText(text);
    if (editing) typed += text;
  }

  // The caret, which the phone keeps in sight --------------------------------

  final _caret = ValueNotifier<AppViewCaret?>(null);

  @override
  AppViewInputDetails get appViewInput => _InputDetails(_caret);

  // Pictures ------------------------------------------------------------------

  final _frames = StreamController<ui.Image>.broadcast();
  final _shown = <ui.Image>[];
  Object? _key;

  RemoteDisplay get _display =>
      currentDisplays.singleWhere((display) => display.id == subscribedDisplayIds.first);

  @override
  Stream<ui.Image>? get frames => _frames.stream;

  @override
  ui.Image? get latestFrame {
    if (_shown.isEmpty) refresh();
    return _shown.last;
  }

  /// Draws the picture again if it changed.
  void refresh() {
    final display = _display;
    final app = display.kind == RemoteDisplayKind.appView;
    final key = app ? (display.width, display.height, note) : 'desktop';
    if (key == _key) return;
    _key = key;
    final ui.Image image;
    if (app) {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)..scale(display.scale);
      final size = Size(display.width / display.scale, display.height / display.scale);
      final caret = paintNotesScreen(canvas, size, words, note);
      final picture = recorder.endRecording();
      image = picture.toImageSync(display.width, display.height);
      picture.dispose();
      if (editing) {
        _caret.value = (
          displayId: display.id,
          windowId: 0,
          rect: Rect.fromLTRB(
            caret.left * display.scale,
            caret.top * display.scale,
            caret.right * display.scale,
            caret.bottom * display.scale,
          ),
        );
      }
    } else {
      image = desktop.screenPicture();
    }
    // An image is let go only after two newer ones were shown.
    _shown.add(image);
    if (_shown.length > 3) _shown.removeAt(0).dispose();
    _frames.add(image);
  }

  void releaseImages() {
    for (final image in _shown) {
      image.dispose();
    }
    _shown.clear();
    unawaited(_frames.close());
  }
}

class _InputDetails implements AppViewInputDetails {
  _InputDetails(this.caret);

  @override
  final ValueListenable<AppViewCaret?> caret;

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
