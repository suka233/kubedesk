import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/annotation/ink.dart';

// 1001 by 501 pixels: a fraction of 0.5 is the pixel 500 by 250, exactly.
const _display = RemoteDisplay(id: 1, name: 'Display 1', width: 1001, height: 501);
const _other = RemoteDisplay(id: 2, name: 'Display 2', width: 1001, height: 501);

AnnotationStyle _style(
  AnnotationTool tool, {
  double width = 6,
  Duration fade = Duration.zero,
}) => AnnotationStyle(tool: tool, rgba: 0xff3b30ff, widthPx: width, fadeAfter: fade);

/// Draws a whole stroke of [tool] through [points] and ends it.
void _stroke(
  InkBoard board,
  AnnotationTool tool,
  List<Offset> points, {
  RemoteDisplay display = _display,
  double width = 6,
  Duration fade = Duration.zero,
}) {
  board.begin(display, _style(tool, width: width, fade: fade), points.first);
  for (final p in points.skip(1)) {
    board.extend(p);
  }
  board.end();
}

void main() {
  group('a stroke', () {
    test('keeps every sample of a pen, and its fractions are of the display', () {
      final board = InkBoard();
      _stroke(board, AnnotationTool.pen, const [Offset(0.1, 0.2), Offset(0.5, 0.5), Offset(1, 1)]);
      final stroke = board.settled.single;
      expect(stroke.points, const [Offset(0.1, 0.2), Offset(0.5, 0.5), Offset(1, 1)]);
      expect(stroke.lines().single, const [Offset(100, 100), Offset(500, 250), Offset(1000, 500)]);
    });

    test('a rectangle and an arrow keep where they started and where they are', () {
      final board = InkBoard();
      for (final tool in [AnnotationTool.rectangle, AnnotationTool.arrow]) {
        board.begin(_display, _style(tool), const Offset(0.1, 0.1));
        for (var i = 1; i <= 5; i++) {
          board.extend(Offset(0.1 + i * 0.1, 0.1 + i * 0.05));
        }
        board.end();
      }
      for (final stroke in board.settled) {
        expect(stroke.points, const [Offset(0.1, 0.1), Offset(0.1 + 5 * 0.1, 0.1 + 5 * 0.05)]);
      }
    });

    test('a rectangle is four sides, an arrow a shaft and two wings', () {
      final board = InkBoard();
      _stroke(board, AnnotationTool.rectangle, const [Offset(0.2, 0.2), Offset(0.6, 0.8)]);
      final box = board.settled.single.lines().single;
      expect(box, const [
        Offset(200, 100),
        Offset(600, 100),
        Offset(600, 400),
        Offset(200, 400),
        Offset(200, 100),
      ]);
      _stroke(board, AnnotationTool.arrow, const [Offset(0.2, 0.5), Offset(0.6, 0.5)]);
      final arrow = board.settled.last.lines();
      expect(arrow, hasLength(2));
      expect(arrow[0], const [Offset(200, 250), Offset(600, 250)]);
      // The head sits on the tip, and is as long as four widths (24 pixels).
      expect(arrow[1][1], const Offset(600, 250));
      expect((arrow[1][0] - arrow[1][1]).distance, closeTo(24, 1e-6));
      expect((arrow[1][2] - arrow[1][1]).distance, closeTo(24, 1e-6));
    });

    test('the head of a short arrow does not outgrow it', () {
      final board = InkBoard();
      _stroke(board, AnnotationTool.arrow, const [Offset(0.5, 0.5), Offset(0.52, 0.5)]);
      final arrow = board.settled.single.lines();
      final length = (arrow[0][1] - arrow[0][0]).distance;
      expect((arrow[1][0] - arrow[1][1]).distance, closeTo(length * 0.55, 1e-6));
    });

    test('a tap is a dot', () {
      final board = InkBoard();
      _stroke(board, AnnotationTool.pen, const [Offset(0.3, 0.3)]);
      expect(board.settled.single.lines().single, hasLength(1));
    });

    test('a stroke holds at most 4096 samples, and says when it dropped one', () {
      final board = InkBoard();
      board.begin(_display, _style(AnnotationTool.pen), const Offset(0, 0));
      var accepted = 0;
      for (var i = 0; i < kMaxInkPoints + 10; i++) {
        if (board.extend(Offset(i / 5000, 0.5))) accepted++;
      }
      board.end();
      expect(accepted, kMaxInkPoints - 1);
      expect(board.settled.single.points, hasLength(kMaxInkPoints));
    });

    test('the board keeps the newest 512 strokes', () {
      final board = InkBoard();
      for (var i = 0; i < kMaxInkStrokes + 3; i++) {
        _stroke(board, AnnotationTool.pen, [Offset(i / 1000, 0.5)]);
      }
      expect(board.settled, hasLength(kMaxInkStrokes));
      expect(board.settled.first.points.first, const Offset(3 / 1000, 0.5));
    });

    test('a gesture that is not over is live, and is on the board', () {
      final board = InkBoard();
      board.begin(_display, _style(AnnotationTool.pen), const Offset(0.1, 0.1));
      expect(board.drawing, isTrue);
      expect(board.live, isNotNull);
      expect(board.settled, isEmpty);
      expect(board.hasInk, isTrue);
      board.end();
      expect(board.drawing, isFalse);
      expect(board.live, isNull);
      expect(board.settled, hasLength(1));
    });
  });

  group('the eraser', () {
    InkBoard threeStrokes() {
      final board = InkBoard();
      // A line across the middle, a box in the corner, an arrow low down.
      _stroke(board, AnnotationTool.pen, const [Offset(0.1, 0.5), Offset(0.9, 0.5)]);
      _stroke(board, AnnotationTool.rectangle, const [Offset(0.05, 0.05), Offset(0.2, 0.2)]);
      _stroke(board, AnnotationTool.arrow, const [Offset(0.3, 0.9), Offset(0.7, 0.9)]);
      return board;
    }

    test('takes a whole stroke that it touches, and leaves the others', () {
      final board = threeStrokes();
      board.begin(_display, _style(AnnotationTool.eraser, width: 20), const Offset(0.5, 0.3));
      board.extend(const Offset(0.5, 0.7));
      board.end();
      expect(board.settled.map((s) => s.style.tool), [
        AnnotationTool.rectangle,
        AnnotationTool.arrow,
      ]);
    });

    test('touches an outline, not the inside of a box', () {
      final board = threeStrokes();
      // Inside the box, away from its sides.
      board.begin(_display, _style(AnnotationTool.eraser, width: 10), const Offset(0.12, 0.12));
      board.extend(const Offset(0.14, 0.14));
      board.end();
      expect(board.settled, hasLength(3));
      // Across a side of it.
      board.begin(_display, _style(AnnotationTool.eraser, width: 10), const Offset(0.1, 0.0));
      board.extend(const Offset(0.1, 0.1));
      board.end();
      expect(board.settled.map((s) => s.style.tool), isNot(contains(AnnotationTool.rectangle)));
    });

    test('takes an arrow by its head', () {
      final board = threeStrokes();
      board.begin(_display, _style(AnnotationTool.eraser, width: 10), const Offset(0.69, 0.88));
      board.end();
      expect(board.settled.map((s) => s.style.tool), isNot(contains(AnnotationTool.arrow)));
    });

    test('a tap of the eraser is a pass over one spot', () {
      final board = threeStrokes();
      board.begin(_display, _style(AnnotationTool.eraser, width: 20), const Offset(0.5, 0.5));
      board.end();
      expect(board.settled, hasLength(2));
    });

    test('keeps no ink of its own', () {
      final board = InkBoard();
      board.begin(_display, _style(AnnotationTool.eraser, width: 20), const Offset(0.5, 0.5));
      expect(board.live, isNull);
      expect(board.drawing, isTrue);
      board.end();
      expect(board.hasInk, isFalse);
    });

    test('leaves the strokes of another display alone', () {
      final board = InkBoard();
      _stroke(board, AnnotationTool.pen, const [
        Offset(0.1, 0.5),
        Offset(0.9, 0.5),
      ], display: _other);
      board.begin(_display, _style(AnnotationTool.eraser, width: 40), const Offset(0.5, 0.3));
      board.extend(const Offset(0.5, 0.7));
      board.end();
      expect(board.settled, hasLength(1));
    });

    test('tells the board when it took something', () {
      final board = threeStrokes();
      var changes = 0;
      board.settledChanges.addListener(() => changes++);
      board.begin(_display, _style(AnnotationTool.eraser, width: 20), const Offset(0.5, 0.3));
      board.extend(const Offset(0.5, 0.7));
      expect(changes, 1);
      board.extend(const Offset(0.5, 0.8));
      expect(changes, 1);
    });
  });

  group('fading', () {
    late Duration now;
    late InkBoard board;

    setUp(() {
      now = Duration.zero;
      board = InkBoard(clock: () => now);
    });

    test('a mark stays whole until its delay is over, then goes in 400 ms', () {
      _stroke(
        board,
        AnnotationTool.pen,
        const [Offset(0.1, 0.5), Offset(0.9, 0.5)],
        fade: const Duration(seconds: 2),
      );
      final stroke = board.settled.single;
      expect(board.fading, isTrue);
      now = const Duration(milliseconds: 2000);
      expect(board.opacityOf(stroke), 1);
      now = const Duration(milliseconds: 2200);
      expect(board.opacityOf(stroke), closeTo(0.5, 1e-9));
      expect(board.advance(), isFalse);
      now = const Duration(milliseconds: 2400);
      expect(board.opacityOf(stroke), 0);
      expect(board.advance(), isTrue);
      expect(board.hasInk, isFalse);
      expect(board.fading, isFalse);
    });

    test('the delay counts from the end of the stroke, not its start', () {
      board.begin(
        _display,
        _style(AnnotationTool.pen, fade: const Duration(seconds: 1)),
        const Offset(0.1, 0.1),
      );
      now = const Duration(seconds: 10);
      board.extend(const Offset(0.2, 0.2));
      expect(board.opacityOf(board.live!), 1);
      board.end();
      now = const Duration(milliseconds: 10900);
      expect(board.opacityOf(board.settled.single), 1);
    });

    test('a mark without a delay stays', () {
      _stroke(board, AnnotationTool.pen, const [Offset(0.1, 0.5), Offset(0.9, 0.5)]);
      now = const Duration(hours: 1);
      expect(board.opacityOf(board.settled.single), 1);
      expect(board.fading, isFalse);
      expect(board.advance(), isFalse);
    });
  });

  group('the board', () {
    test('is emptied by clear, and a gesture under way with it', () {
      final board = InkBoard();
      _stroke(board, AnnotationTool.pen, const [Offset(0.1, 0.5), Offset(0.9, 0.5)]);
      board.begin(_display, _style(AnnotationTool.pen), const Offset(0.3, 0.3));
      board.clear();
      expect(board.hasInk, isFalse);
      expect(board.drawing, isFalse);
      expect(board.extend(const Offset(0.4, 0.4)), isFalse);
    });

    test('forgets the strokes of a display that went, or changed size', () {
      final board = InkBoard();
      _stroke(board, AnnotationTool.pen, const [Offset(0.1, 0.5)]);
      _stroke(board, AnnotationTool.pen, const [Offset(0.1, 0.5)], display: _other);
      board.retainDisplays(const [_display, _other]);
      expect(board.settled, hasLength(2));
      // The second one is gone; the first changed size.
      board.retainDisplays(const [
        RemoteDisplay(id: 1, name: 'Display 1', width: 2002, height: 501),
      ]);
      expect(board.settled, isEmpty);
    });

    test('tells the live layer apart from the finished one', () {
      final board = InkBoard();
      var live = 0;
      var settled = 0;
      board.liveChanges.addListener(() => live++);
      board.settledChanges.addListener(() => settled++);
      board.begin(_display, _style(AnnotationTool.pen), const Offset(0.1, 0.1));
      board.extend(const Offset(0.2, 0.2));
      board.extend(const Offset(0.3, 0.3));
      expect(settled, 0);
      expect(live, 3);
      board.end();
      expect(settled, 1);
    });
  });
}
